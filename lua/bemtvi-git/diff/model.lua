-- bemtvi-git.diff.model — what a diff is, apart from how it shows.
--
-- `build` turns the two versions of a file and the hunks `btv.git.diff_file` found
-- between them into every line of the file, each with its kind and its numbers in both
-- versions. Which lines show (context around each change) and how they're laid out
-- (unified, or side by side) then need nothing more from git, so changing either is
-- instant.
--
-- A line: `{ kind, text, old, new, spans }`. `kind` is `"normal"`, `"added"` or
-- `"deleted"`; `old` / `new` are its 1-based numbers in each version, 0 on the side it
-- isn't in; `spans` are the changed characters of a changed line, `{ {from, to}, … }`
-- 0-based end-exclusive bytes.

local inline = require("bemtvi-git.diff.inline")

local M = {}

local CHANGED = { added = true, deleted = true }

-- A file's text as lines: CRLF shows no `^M`, and an ending newline is no line of its own.
function M.lines_of(text)
  local out = {}
  if text == "" then
    return out
  end
  for line in (text:gsub("\r\n", "\n"):gsub("\n$", "") .. "\n"):gmatch("(.-)\n") do
    out[#out + 1] = line
  end
  return out
end

-- Every line of the file, from `old` and `new` (line arrays) and the hunks between them
-- (`{ old_start, old_count, new_start, new_count }`, in `git diff -U0` terms: a side with
-- no lines starts at the line before the hunk). In a hunk that both removes and adds, the
-- removed and added lines pair up in order, and each pair gets its changed characters.
function M.build(old, new, hunks)
  local out = {}
  local o, n = 1, 1
  local function normal_until(old_stop)
    while o < old_stop do
      out[#out + 1] = { kind = "normal", text = new[n] or old[o], old = o, new = n }
      o, n = o + 1, n + 1
    end
  end
  for _, h in ipairs(hunks) do
    local o0 = h.old_count > 0 and h.old_start or h.old_start + 1
    local n0 = h.new_count > 0 and h.new_start or h.new_start + 1
    normal_until(o0)
    -- The two sides stay in step outside the hunks: a mismatch is a diff of other text.
    assert(n == n0, "bemtvi-git: the diff doesn't match the file's text")
    local deleted, added = {}, {}
    for i = 0, h.old_count - 1 do
      local line = { kind = "deleted", text = old[o0 + i] or "", old = o0 + i, new = 0 }
      deleted[#deleted + 1] = line
      out[#out + 1] = line
    end
    for i = 0, h.new_count - 1 do
      local line = { kind = "added", text = new[n0 + i] or "", old = 0, new = n0 + i }
      added[#added + 1] = line
      out[#out + 1] = line
    end
    for i = 1, math.min(#deleted, #added) do
      local spans = inline.inline(deleted[i].text, added[i].text)
      deleted[i].spans = spans.a
      added[i].spans = spans.b
    end
    o, n = o0 + h.old_count, n0 + h.new_count
  end
  normal_until(#old + 1)
  return out
end

-- The lines that show, `context` lines around each change, with `{ gap = n }` for the
-- `n` lines between them that don't. No `context`: all of them.
function M.visible(lines, context)
  if not context then
    return lines
  end
  local keep = {}
  for i, line in ipairs(lines) do
    if CHANGED[line.kind] then
      for j = math.max(1, i - context), math.min(#lines, i + context) do
        keep[j] = true
      end
    end
  end
  local out = {}
  local gap = 0
  for i, line in ipairs(lines) do
    if keep[i] then
      if gap > 0 then
        out[#out + 1] = { gap = gap }
        gap = 0
      end
      out[#out + 1] = line
    else
      gap = gap + 1
    end
  end
  if gap > 0 then
    out[#out + 1] = { gap = gap }
  end
  return out
end

-- One pane's rows, one per line, in the diff's order.
function M.unified(visible)
  return { visible }
end

-- Two panes of the same length: unchanged lines side by side, and in a run of changes each
-- deleted line beside an added one, with `{ filler = true }` where one side has fewer.
function M.side_by_side(visible)
  local left, right = {}, {}
  local deleted, added = {}, {}
  local function flush()
    for i = 1, math.max(#deleted, #added) do
      left[#left + 1] = deleted[i] or { filler = true }
      right[#right + 1] = added[i] or { filler = true }
    end
    deleted, added = {}, {}
  end
  for _, row in ipairs(visible) do
    if row.kind == "deleted" then
      deleted[#deleted + 1] = row
    elseif row.kind == "added" then
      added[#added + 1] = row
    else
      flush()
      left[#left + 1] = row
      right[#right + 1] = row
    end
  end
  flush()
  return { left, right }
end

-- Whether any pane has a change on `row`.
local function row_changed(panes, row)
  for _, pane in ipairs(panes) do
    local cell = pane[row]
    if cell and (CHANGED[cell.kind] or cell.filler) then
      return true
    end
  end
  return false
end

-- The rows where a run of changes starts. Rows line up across panes, so a run starts
-- where any pane has a change after a row where none had.
function M.hunks(panes)
  local out = {}
  local inside = false
  for row = 1, #panes[1] do
    local changed = row_changed(panes, row)
    if changed and not inside then
      out[#out + 1] = row
    end
    inside = changed
  end
  return out
end

-- The rows of the run of changes `row` is in, or nil outside one.
function M.run(panes, row)
  if not row_changed(panes, row) then
    return nil
  end
  local first, last = row, row
  while first > 1 and row_changed(panes, first - 1) do
    first = first - 1
  end
  while last < #panes[1] and row_changed(panes, last + 1) do
    last = last + 1
  end
  return first, last
end

-- The row showing the file's line `old` (in the old version) or `new` (in the new one),
-- or nil.
function M.row_of(pane, old, new)
  for row, cell in ipairs(pane) do
    if (old and old > 0 and cell.old == old) or (new and new > 0 and cell.new == new) then
      return row
    end
  end
  return nil
end

return M
