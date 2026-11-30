-- bemtvi-git.diff.model — what a diff is, apart from how it shows.
--
-- `build` turns the two versions of a file and the hunks `btv.git.diff_file` found
-- between them into every line of the file, each with its kind and its numbers in both
-- versions, and pairs each changed line with the line it became. Which lines show (context around each change) and how they're laid out
-- (unified, or side by side) then need nothing more from git, so changing either is
-- instant.
--
-- A line: `{ kind, text, old, new, pair, spans }`. `kind` is `"normal"`, `"added"` or
-- `"deleted"`; `old` / `new` are its 1-based numbers in each version, 0 on the side it
-- isn't in; `pair` is the line on the other side it lines up with, if any; `spans` are
-- the changed text of a changed line, `{ {from, to}, … }` 0-based end-exclusive bytes.

local inline = require("bemtvi-git.diff.inline")

local M = {}

local CHANGED = { added = true, deleted = true }

-- How alike a removed and an added line must be (`inline.similarity`) to pair by likeness
-- and have their changed text marked. Below it a line was rewritten, not edited: its
-- tint says so, and marks over whatever happens to match would be noise.
M.PAIR_SIMILARITY = 0.4

-- How many removed x added line comparisons a hunk may cost before its lines pair by
-- position instead (each comparison is a token count, not an LCS).
M.PAIR_CELL_LIMIT = 10000

-- And how much that comparing may cost, as the bag entries read: a comparison reads each
-- of one line's tokens and character pairs, so a hunk of long lines costs far more per
-- comparison than one of short lines.
M.PAIR_WORK_LIMIT = 1000000

-- How much changed text (bytes of removed and added lines) one diff pairs by likeness
-- and marks within. Comparing and marking cost Lua time per byte, so a change to every
-- line of a big file (a reindent, a formatter run) would freeze the editor for seconds on
-- each refresh. Hunks are taken in order: from the first that doesn't fit, the rest of
-- the lines pair by position, as `weak` pairs: side by side on shared rows, unmarked.
-- (So the change marks, which read only what they must, know where pairing stops.)
M.DETAIL_BYTES = 64 * 1024

-- And how many LCS cells marking those pairs may cost in all. The bytes alone don't bound
-- it: a pair of 500-character words (a hash, a minified line) is two tables of 250k
-- cells, so 64 of them, inside the byte budget, would cost seconds. Half a million cells is
-- a tenth of a second or so, and a thousand pairs of typical lines. Past it, the pairs
-- left are marked coarsely (`inline.inline`'s `room`).
M.DETAIL_CELLS = 500000

-- The bytes of `lines`' text.
local function size_of(lines)
  local n = 0
  for _, l in ipairs(lines) do
    n = n + #l.text
  end
  return n
end

-- Pair a hunk's removed lines with its added ones. Lines pair by likeness, keeping their
-- order (the most total similarity, an order-keeping match over pairs at least
-- `PAIR_SIMILARITY` alike), so an inserted line doesn't shift every pair after it onto
-- the wrong partner. The lines left between two matched pairs then pair by position, so
-- a side-by-side layout still puts them on shared rows, but as `weak` pairs, which get no
-- marks. Past `PAIR_CELL_LIMIT`, every line pairs by position, marked when alike. With
-- `positional`, every line pairs by position, weakly, without reading the text.
local function pair_lines(deleted, added, positional)
  local nd, na = #deleted, #added
  if nd == 0 or na == 0 then
    return
  end
  if positional then
    for i = 1, math.min(nd, na) do
      deleted[i].pair, added[i].pair = added[i], deleted[i]
      deleted[i].weak, added[i].weak = true, true
    end
    return
  end
  local toks_d, toks_a = {}, {}
  for i, l in ipairs(deleted) do
    toks_d[i] = inline.profile(l.text)
  end
  for j, l in ipairs(added) do
    toks_a[j] = inline.profile(l.text)
  end
  local function link(d, a, weak)
    d.pair, a.pair = a, d
    d.weak, a.weak = weak or nil, weak or nil
  end
  local work = 0
  for i = 1, nd do
    work = work + (toks_d[i].nwords + toks_d[i].npairs) * na
  end
  if nd * na > M.PAIR_CELL_LIMIT or work > M.PAIR_WORK_LIMIT then
    for i = 1, math.min(nd, na) do
      link(deleted[i], added[i], inline.similarity(toks_d[i], toks_a[i]) < M.PAIR_SIMILARITY)
    end
    return
  end
  -- score[i][j]: the best total similarity pairing deleted[1..i] with added[1..j].
  local w = na + 1
  local score, sim = {}, {}
  for k = 1, (nd + 1) * w do
    score[k] = 0
  end
  for i = 1, nd do
    for j = 1, na do
      local s = inline.similarity(toks_d[i], toks_a[j])
      sim[(i - 1) * na + j] = s
      local best = math.max(score[(i - 1) * w + j + 1], score[i * w + j])
      if s >= M.PAIR_SIMILARITY then
        best = math.max(best, score[(i - 1) * w + j] + s)
      end
      score[i * w + j + 1] = best
    end
  end
  -- Walk back to the matched pairs.
  local matched = {}
  local i, j = nd, na
  while i > 0 and j > 0 do
    local here = score[i * w + j + 1]
    local s = sim[(i - 1) * na + j]
    if s >= M.PAIR_SIMILARITY and here == score[(i - 1) * w + j] + s then
      table.insert(matched, 1, { i, j })
      i, j = i - 1, j - 1
    elseif here == score[(i - 1) * w + j + 1] then
      i = i - 1
    else
      j = j - 1
    end
  end
  -- The matched pairs, and the leftovers between them paired by position, weakly.
  local di, aj = 1, 1
  local function leftovers(to_i, to_j)
    while di < to_i and aj < to_j do
      link(deleted[di], added[aj], true)
      di, aj = di + 1, aj + 1
    end
  end
  for _, m in ipairs(matched) do
    leftovers(m[1], m[2])
    link(deleted[m[1]], added[m[2]], false)
    di, aj = m[1] + 1, m[2] + 1
  end
  leftovers(nd + 1, na + 1)
end

-- `reader(text)` -> `read(first, last)`: lines `first`..`last` (1-based) of `text`, as
-- `lines_of` splits them, fewer past its end. Calls must ask for ranges in order, each
-- past the one before: the text is walked once, and only as far as the last line asked
-- for, so a few lines of a big file don't cost a split of all of it.
function M.reader(text)
  local find, sub, byte = string.find, string.sub, string.byte
  local n = #text
  local pos, line = 1, 1
  return function(first, last)
    assert(first >= line, "bemtvi-git: model.reader: ranges must come in order")
    local out = {}
    while line <= last and pos <= n do
      local nl = find(text, "\n", pos, true)
      if line >= first then
        local stop = nl and nl - 1 or n
        if nl and stop >= pos and byte(text, stop) == 13 then
          stop = stop - 1
        end
        out[#out + 1] = sub(text, pos, stop)
      end
      line = line + 1
      pos = (nl or n) + 1
    end
    return out
  end
end

-- A file's text as lines: CRLF shows no `^M` (a lone CR is text), and an ending newline
-- is no line of its own. The split views split their whole base on every settled edit,
-- and a plain find per line is several times faster than copying the text through two
-- `gsub`s and a lazy `gmatch`.
function M.lines_of(text)
  return M.reader(text)(1, math.huge)
end

-- `pair(old, new)` -> for each of `new` (a hunk's added lines, as text), the index of
-- the line of `old` (its removed lines) it pairs with, or nil for a line that was added
-- outright: the pairing `build` and the side-by-side layouts use, so the change marks in
-- a buffer agree with the views on which lines changed and which were added.
function M.pair(old, new)
  local deleted, added = {}, {}
  for i, text in ipairs(old) do
    deleted[i] = { text = text, i = i }
  end
  for j, text in ipairs(new) do
    added[j] = { text = text }
  end
  pair_lines(deleted, added, size_of(deleted) + size_of(added) > M.DETAIL_BYTES)
  local out = {}
  for j, a in ipairs(added) do
    out[j] = a.pair and a.pair.i or nil
  end
  return out
end

-- `classify(hunks, read_old, read_new)`: which of each hunk's added lines `build` pairs
-- with a removed line, for the change marks, without the whole of either version. Sets
-- `h.kinds[k]` (`"changed"` or `"added"`) for the `k`-th new line of each hunk that pairs
-- otherwise than by position (as many changed lines as it removed, the rest added); a
-- hunk with no `kinds` pairs by position. `read_old(first, last)` and `read_new(first,
-- last)` give lines `first`..`last` (1-based) of each version; `read_old` is asked in
-- order (a `reader`). Each hunk's lines are read up to the changed-text budget, in
-- chunks, so reading stops where `build` stops pairing by likeness.
function M.classify(hunks, read_old, read_new)
  local CHUNK = 256
  -- Up to `count` lines from `first`, until their bytes pass `room`: the lines and
  -- whether all were read.
  local function take(read, first, count, room)
    local out, size = {}, 0
    local at = first
    while at < first + count do
      local got = read(at, math.min(at + CHUNK, first + count) - 1)
      for i = 1, math.min(CHUNK, first + count - at) do
        local text = got[i] or ""
        out[#out + 1] = { text = text, i = #out + 1 }
        size = size + #text
      end
      if size > room then
        return out, size, false
      end
      at = at + CHUNK
    end
    return out, size, true
  end
  local budget = M.DETAIL_BYTES
  for _, h in ipairs(hunks) do
    local deleted, dsize, whole = {}, 0, true
    if h.old_count > 0 then
      deleted, dsize, whole = take(read_old, h.old_start, h.old_count, budget)
    end
    local added, asize = {}, 0
    if whole and h.new_count > 0 then
      added, asize, whole = take(read_new, h.new_start, h.new_count, budget - dsize)
    end
    if not whole or dsize + asize > budget then
      return -- the rest pair by position
    end
    budget = budget - dsize - asize
    if #deleted > 0 and #added > 0 and #deleted * #added > 1 then
      pair_lines(deleted, added, false)
      h.kinds = {}
      for k, a in ipairs(added) do
        h.kinds[k] = a.pair and "changed" or "added"
      end
    end
  end
end

-- Every line of the file, from `old` and `new` (line arrays) and the hunks between them
-- (`{ old_start, old_count, new_start, new_count }`, in `git diff -U0` terms: a side with
-- no lines starts at the line before the hunk). In a hunk that both removes and adds, the
-- removed and added lines pair up in order, and each pair gets its changed characters.
function M.build(old, new, hunks)
  local out = {}
  local o, n = 1, 1
  local budget = M.DETAIL_BYTES
  local cells = M.DETAIL_CELLS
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
    local cost = size_of(deleted) + size_of(added)
    local detailed = budget >= 0 and cost <= budget
    budget = detailed and budget - cost or -1
    pair_lines(deleted, added, not detailed)
    for _, d in ipairs(deleted) do
      if d.pair and not d.weak then
        local spans = inline.inline(d.text, d.pair.text, cells)
        cells = cells - spans.cost
        d.spans = spans.a
        d.pair.spans = spans.b
      end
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
-- deleted line beside the added line it pairs with, with `{ filler = true }` opposite a
-- line with no partner. Pairs keep their order, so the run is walked once.
function M.side_by_side(visible)
  local left, right = {}, {}
  local deleted, added = {}, {}
  local function flush()
    local i, j = 1, 1
    while i <= #deleted or j <= #added do
      local d, a = deleted[i], added[j]
      if d and a and d.pair == a then
        left[#left + 1], right[#right + 1] = d, a
        i, j = i + 1, j + 1
      elseif a and (not d or (d.pair and not a.pair)) then
        left[#left + 1], right[#right + 1] = { filler = true }, a
        j = j + 1
      else
        -- A deleted line with no partner, or none left opposite it. (Both having
        -- partners, not each other, can't happen: pairs keep their order, and a run holds
        -- every line of its hunk. Were it to, one side at a time keeps the walk moving.)
        left[#left + 1], right[#right + 1] = d, { filler = true }
        i = i + 1
      end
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
