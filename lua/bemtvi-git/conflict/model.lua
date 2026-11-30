-- bemtvi-git.conflict.model — a conflicted file as segments, and the three panes the
-- conflict view lays out from them. Pure: no editor calls.
--
-- A file with git's conflict markers is a run of segments: common lines, and conflicts.
-- A conflict holds its two sides (and, in diff3 style, the base), the marker lines as
-- they were (`raw`), and the labels git wrote after `<<<<<<<` and `>>>>>>>`. What the user
-- chose for each conflict (`choices[i]`) decides the result: the chosen lines, or, while
-- unresolved, the raw block.

local M = {}

-- The choices, as the result lines they make from a conflict.
local CHOICES = {
  ours = function(c)
    return c.ours
  end,
  theirs = function(c)
    return c.theirs
  end,
  both = function(c)
    return btv.list.extend(btv.list.extend({}, c.ours), c.theirs)
  end,
  both_theirs_first = function(c)
    return btv.list.extend(btv.list.extend({}, c.theirs), c.ours)
  end,
}
M.CHOICES = CHOICES

-- A marker line: `size` marker characters alone, or followed by a space and a label.
-- git ends the markers with the CRLF of the lines around them, which a file of mixed
-- line endings keeps in the buffer.
local function marker(line, char, size)
  if line:sub(-1) == "\r" then
    line = line:sub(1, -2)
  end
  local chars = char:rep(size)
  if line == chars then
    return ""
  end
  if line:sub(1, size + 1) == chars .. " " then
    return line:sub(size + 2)
  end
  return nil
end

-- The size of the conflict a line could open: a run of 7 or more `<`, alone or before a
-- space. nil for a line that opens none.
local function opening(line)
  local run = line:match("^(<<<<<<<+)") or ""
  local size = #run
  if size > 0 and marker(line, "<", size) then
    return size
  end
  return nil
end

-- The file's conflicts read with markers of exactly `size` characters; lines with
-- markers of any other size are text. Raises as `M.parse` does.
local function parse_sized(lines, size)
  local out = {}
  local common = {}
  local c, mode
  for i, line in ipairs(lines) do
    if not c then
      local label = marker(line, "<", size)
      if label then
        if #common > 0 then
          out[#out + 1] = { common = common }
          common = {}
        end
        c = {
          ours = {},
          theirs = {},
          raw = { line },
          ours_label = label,
          first = i,
        }
        mode = "ours"
      else
        common[#common + 1] = line
      end
    else
      local start, base, sep, stop =
        marker(line, "<", size),
        marker(line, "|", size),
        marker(line, "=", size),
        marker(line, ">", size)
      c.raw[#c.raw + 1] = line
      if start then
        error(
          ("bemtvi-git: conflict at line %d: a %s inside another conflict"):format(
            i,
            ("<"):rep(size)
          ),
          0
        )
      elseif mode == "ours" and base then
        c.base = {}
        mode = "base"
      elseif (mode == "ours" or mode == "base") and sep == "" then
        mode = "theirs"
      elseif mode == "theirs" and stop then
        c.theirs_label = stop
        out[#out + 1] = { conflict = c }
        c, mode = nil, nil
      elseif stop then
        error(
          ("bemtvi-git: conflict at line %d: %s before %s"):format(
            i,
            (">"):rep(size),
            ("="):rep(size)
          ),
          0
        )
      elseif mode == "ours" then
        c.ours[#c.ours + 1] = line
      elseif mode == "base" then
        c.base[#c.base + 1] = line
      else
        c.theirs[#c.theirs + 1] = line
      end
    end
  end
  if c then
    error(
      ("bemtvi-git: the conflict at line %d never ends (no %s)"):format(c.first, (">"):rep(size)),
      0
    )
  end
  if #common > 0 then
    out[#out + 1] = { common = common }
  end
  return out
end

-- `parse(lines)` -> segments: `{ common = { lines } }` and `{ conflict = { ours, base?,
-- theirs, raw, ours_label, theirs_label } }`, in order. Raises on a conflict that is
-- nested, unterminated or out of order: resolving one would write wrong lines back.
-- A `=======` outside a conflict (a setext heading) is plain text.
--
-- git writes every conflict of a file with one marker size: 7, or the file's
-- `conflict-marker-size`; a recursive merge's base nests markers 2 longer. So the
-- markers are read at one size, the smallest the file's opening lines have that reads
-- as whole conflicts, and marker-like lines of any other size are text: a stray
-- `<<<<<<<<<<` (a rule in a document, a test fixture) leaves the real conflicts be.
function M.parse(lines)
  local sizes, seen = {}, {}
  for _, line in ipairs(lines) do
    local size = line:byte(1) == 60 and opening(line)
    if size and not seen[size] then
      seen[size] = true
      sizes[#sizes + 1] = size
    end
  end
  if #sizes == 0 then
    return #lines > 0 and { { common = btv.list.extend({}, lines) } } or {}
  end
  table.sort(sizes)
  local first_err
  for _, size in ipairs(sizes) do
    local ok, segments = pcall(parse_sized, lines, size)
    if ok then
      return segments
    end
    first_err = first_err or segments
  end
  error(first_err, 0)
end

-- The conflicts of `segments`, in order.
function M.conflicts(segments)
  local out = {}
  for _, s in ipairs(segments) do
    if s.conflict then
      out[#out + 1] = s.conflict
    end
  end
  return out
end

-- The lines a segment has in the file now: common lines, a conflict's chosen lines, or
-- its raw block while unresolved. `index` is the conflict's number among the conflicts.
local function current(seg, choices, index)
  if seg.common then
    return seg.common
  end
  local choice = choices[index]
  if choice then
    return CHOICES[choice](seg.conflict)
  end
  return seg.conflict.raw
end

-- The whole file, as the choices make it.
function M.result(segments, choices)
  local out, index = {}, 0
  for _, seg in ipairs(segments) do
    if seg.conflict then
      index = index + 1
    end
    btv.list.extend(out, current(seg, choices, index))
  end
  return out
end

-- Where conflict `n` is in the file now: its first line (1-based) and how many lines it
-- has, as `M.result` lays it out.
function M.span(segments, choices, n)
  local line, index = 1, 0
  for _, seg in ipairs(segments) do
    if seg.conflict then
      index = index + 1
    end
    local lines = current(seg, choices, index)
    if seg.conflict and index == n then
      return line, #lines
    end
    line = line + #lines
  end
  error("bemtvi-git: no conflict " .. tostring(n))
end

-- The kind of each chosen line: which side it came from.
local function chosen_rows(c, choice)
  local rows = {}
  local function add(lines, kind)
    for _, l in ipairs(lines) do
      rows[#rows + 1] = { kind = kind, text = l }
    end
  end
  if choice == "ours" then
    add(c.ours, "ours")
  elseif choice == "theirs" then
    add(c.theirs, "theirs")
  elseif choice == "both" then
    add(c.ours, "ours")
    add(c.theirs, "theirs")
  else
    add(c.theirs, "theirs")
    add(c.ours, "ours")
  end
  return rows
end

-- `panes(segments, choices)` -> `{ ours, theirs, result, regions }`: three panes of the
-- same length, row for row. Common lines are in all three. A conflict takes as many rows
-- as its longest pane, with `{ kind = "none" }` filling the others: ours and theirs show
-- their side, the result the chosen lines, or, unresolved, one `marker` row saying so.
-- Each row has `kind` (`common`, `ours`, `theirs`, `marker`, `none`), `text`, and
-- `number`, the line's number in its pane's version (the result's is the file's, so it
-- skips an open conflict's marker block).
-- `regions[i]` is conflict `i`'s rows: `{ first, last, resolved }`.
function M.panes(segments, choices)
  local ours, theirs, result, regions = {}, {}, {}, {}
  local n_ours, n_theirs, n_result = 0, 0, 0
  local index = 0
  for _, seg in ipairs(segments) do
    if seg.common then
      for _, l in ipairs(seg.common) do
        n_ours, n_theirs, n_result = n_ours + 1, n_theirs + 1, n_result + 1
        ours[#ours + 1] = { kind = "common", text = l, number = n_ours }
        theirs[#theirs + 1] = { kind = "common", text = l, number = n_theirs }
        result[#result + 1] = { kind = "common", text = l, number = n_result }
      end
    else
      index = index + 1
      local c = seg.conflict
      local choice = choices[index]
      local res
      if choice then
        res = chosen_rows(c, choice)
      else
        res = {
          {
            kind = "marker",
            text = ("conflict %d: co ours, ct theirs, cb both"):format(index),
          },
        }
      end
      local height = math.max(#c.ours, #c.theirs, #res, 1)
      local first = #result + 1
      for i = 1, height do
        if c.ours[i] then
          n_ours = n_ours + 1
          ours[#ours + 1] = { kind = "ours", text = c.ours[i], number = n_ours }
        else
          ours[#ours + 1] = { kind = "none", text = "" }
        end
        if c.theirs[i] then
          n_theirs = n_theirs + 1
          theirs[#theirs + 1] = { kind = "theirs", text = c.theirs[i], number = n_theirs }
        else
          theirs[#theirs + 1] = { kind = "none", text = "" }
        end
        local r = res[i]
        if r and r.kind ~= "marker" then
          n_result = n_result + 1
          result[#result + 1] = { kind = r.kind, text = r.text, number = n_result }
        elseif r then
          result[#result + 1] = r
        else
          result[#result + 1] = { kind = "none", text = "" }
        end
      end
      -- An open conflict's marker block is still in the file: the result's numbers,
      -- which are the file's, go past it.
      if not choice then
        n_result = n_result + #c.raw
      end
      regions[index] = { first = first, last = #result, resolved = choice ~= nil }
    end
  end
  return { ours = ours, theirs = theirs, result = result, regions = regions }
end

return M
