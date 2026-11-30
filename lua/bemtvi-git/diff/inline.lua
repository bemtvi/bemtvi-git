-- bemtvi-git.diff.inline — what changed within a pair of lines, and how alike two lines
-- are. git diffs the lines; this marks the words (and, within a word, the characters)
-- that changed between a removed line and the added line it pairs with.
--
-- `inline` diffs TOKENS, not characters: words, whitespace runs and single punctuation
-- characters. A character LCS maximises matched characters whatever they belong to, so
-- `return count` -> `result total` kept a stray `r`, `e`, `t` and marked confetti; with
-- tokens, a changed word is marked whole. Then:
--
--   - a word replaced by one word much like it (`count` -> `counts`) is refined to the
--     characters that differ, with the character LCS (`char_inline`);
--   - two marks with only a space or one punctuation character between them become one.
--
-- `similarity` says how alike two lines are (their shared tokens), so the model pairs a
-- removed line with the added line it resembles, and marks nothing on a rewritten one.
-- Every LCS is bounded by `INLINE_CELL_LIMIT`, so a minified or generated line can't
-- freeze the editor: past it, the whole differing middle is one change.

local M = {}

-- LCS backtrace → an ordered op list of { op="same"/"del"/"add", a=, b= }.
--
-- The DP table is ONE FLAT ARRAY, not a table-of-tables: `dp[i * w + j + 1]` is the LCS
-- length of a[i+1..n] vs b[j+1..m] (0-indexed origins, `w = m + 1`). A nested table
-- allocates n+1 separate tables (each with its own header and growth rehashes) for the
-- same cells; one densely pre-filled array is a fraction of the memory and of the GC
-- churn, which is what makes the cell caps below a workable ceiling rather than a cliff.
local function lcs_ops(a, b)
  local n, m = #a, #b
  local w = m + 1
  -- Pre-fill densely (ascending, from 1) so the whole table lands in Lua's array part
  -- instead of degrading into the hash part on sparse descending writes. This also
  -- seeds the i==n / j==m boundary rows, which are all zero by definition.
  local dp = {}
  for k = 1, (n + 1) * w do
    dp[k] = 0
  end
  for i = n - 1, 0, -1 do
    local row, below = i * w, (i + 1) * w
    local ai = a[i + 1]
    for j = m - 1, 0, -1 do
      if ai == b[j + 1] then
        dp[row + j + 1] = dp[below + j + 2] + 1
      else
        local d, r = dp[below + j + 1], dp[row + j + 2]
        dp[row + j + 1] = (d > r) and d or r
      end
    end
  end

  local ops = {}
  local i, j = 0, 0
  while i < n and j < m do
    if a[i + 1] == b[j + 1] then
      ops[#ops + 1] = { op = "same", a = i + 1, b = j + 1 }
      i, j = i + 1, j + 1
    elseif dp[(i + 1) * w + j + 1] >= dp[i * w + j + 2] then
      ops[#ops + 1] = { op = "del", a = i + 1 }
      i = i + 1
    else
      ops[#ops + 1] = { op = "add", b = j + 1 }
      j = j + 1
    end
  end
  while i < n do
    ops[#ops + 1] = { op = "del", a = i + 1 }
    i = i + 1
  end
  while j < m do
    ops[#ops + 1] = { op = "add", b = j + 1 }
    j = j + 1
  end
  return ops
end

-- Count of shared leading characters of `a` and `b`.
local function common_prefix(a, b)
  local i, lim = 0, math.min(#a, #b)
  while i < lim and a[i + 1] == b[i + 1] do
    i = i + 1
  end
  return i
end

-- Count of shared trailing characters of `a` / `b` that don't overlap the `prefix` already
-- claimed (so a fully-identical file isn't counted twice).
local function common_suffix(a, b, prefix)
  local n, m = #a, #b
  local s, lim = 0, math.min(n, m) - prefix
  while s < lim and a[n - s] == b[m - s] do
    s = s + 1
  end
  return s
end

-- Split `s` into its UTF-8 characters, returning each char's 0-based byte start (and the
-- line's total byte length). Falls back to one entry per byte for invalid UTF-8 so a
-- binary / mojibake line still diffs (byte-wise) instead of erroring inside `utf8.codes`.
local function char_starts(s)
  local starts = {}
  local ok = pcall(function()
    for p in utf8.codes(s) do
      starts[#starts + 1] = p - 1 -- utf8.codes yields 1-based byte positions
    end
  end)
  if not ok then
    starts = {}
    for p = 0, #s - 1 do
      starts[#starts + 1] = p
    end
  end
  return starts, #s
end

-- The substring of each character (byte end = the next char's start, or the line length),
-- so the LCS compares whole characters rather than bytes (no split multibyte sequences).
local function chars_of(s, starts, total)
  local out = {}
  for i = 1, #starts do
    out[i] = s:sub(starts[i] + 1, (starts[i + 1] or total))
  end
  return out
end

-- Coalesce the set of changed character indices into half-open, 0-based BYTE ranges
-- `{ {from, to}, … }` — adjacent changed characters merge into one span (so a run of
-- edited characters is one highlight, not one per character).
local function coalesce(changed, starts, total)
  local ranges, i, n = {}, 1, #starts
  while i <= n do
    if changed[i] then
      local from, j = starts[i], i
      while j <= n and changed[j] do
        j = j + 1
      end
      ranges[#ranges + 1] = { from, starts[j] or total }
      i = j
    else
      i = i + 1
    end
  end
  return ranges
end

-- The character-LCS ceiling for ONE pair of lines.
-- "Lines are short" is not a safe assumption — a minified bundle, a base64 blob or a
-- generated data file is a single line tens of thousands of characters wide, and an
-- uncapped O(len_a · len_b) table over two of those is tens of billions of cells: the
-- editor would freeze on a diff it should have rendered instantly. Past the cap the row
-- still gets spans, just coarse ones (the whole differing middle as one span per side).
-- It runs once per changed pair of lines. (Exposed on M so a test can lower it.)
M.INLINE_CELL_LIMIT = 250000

-- char_inline(a_line, b_line) → the changed character spans between two strings, as
-- { a = {{from,to}...}, b = {{from,to}...} } half-open 0-based BYTE ranges, ready to drop
-- into highlight extmarks (col / end_col). A character-level LCS of the two lines: the
-- characters NOT on the common subsequence are the edits — deletions land on the `a`
-- side, insertions on the `b` side.
--
-- Bounded: the shared leading/trailing characters are trimmed first (an edit inside a long line shrinks to a tiny middle, and
-- the trim can't change the answer — trimmed characters are equal, so the LCS would have
-- matched them anyway), and a middle still over `INLINE_CELL_LIMIT` cells, or over the
-- `room` left, degrades to "the whole middle changed" instead of allocating the table.
-- Also returns the cells it spent.
local function char_inline(a_line, b_line, room)
  a_line, b_line = a_line or "", b_line or ""
  if a_line == b_line then
    return { a = {}, b = {} }, 0 -- nothing to split into characters
  end
  local changed_a, changed_b = {}, {}
  local sa, la = char_starts(a_line)
  local sb, lb = char_starts(b_line)
  local ca, cb = chars_of(a_line, sa, la), chars_of(b_line, sb, lb)
  local na, nb = #ca, #cb
  local p = common_prefix(ca, cb)
  local s = common_suffix(ca, cb, p)

  local cells = (na - s - p) * (nb - s - p)
  if cells > M.INLINE_CELL_LIMIT or cells > room then
    cells = 0
    for i = p + 1, na - s do
      changed_a[i] = true
    end
    for j = p + 1, nb - s do
      changed_b[j] = true
    end
  else
    local mid_a, mid_b = {}, {}
    for i = p + 1, na - s do
      mid_a[#mid_a + 1] = ca[i]
    end
    for j = p + 1, nb - s do
      mid_b[#mid_b + 1] = cb[j]
    end
    for _, op in ipairs(lcs_ops(mid_a, mid_b)) do
      if op.op == "del" then
        changed_a[op.a + p] = true -- rebase past the trimmed prefix
      elseif op.op == "add" then
        changed_b[op.b + p] = true
      end
    end
  end
  return { a = coalesce(changed_a, sa, la), b = coalesce(changed_b, sb, lb) }, cells
end

-- The share of characters two strings have in common, by the character LCS: `2 * lcs /
-- (#a + #b)`, 1 for equal strings. Measured in characters, not bytes. 0 when the table
-- would be over `INLINE_CELL_LIMIT` or the `room` left. Also returns the cells it spent.
local function char_similarity(a, b, room)
  local ca = chars_of(a, char_starts(a))
  local cb = chars_of(b, char_starts(b))
  if #ca + #cb == 0 then
    return 1, 0
  end
  local cells = #ca * #cb
  if cells > M.INLINE_CELL_LIMIT or cells > room then
    return 0, 0
  end
  local same = 0
  for _, op in ipairs(lcs_ops(ca, cb)) do
    if op.op == "same" then
      same = same + 1
    end
  end
  return 2 * same / (#ca + #cb), cells
end

-- How alike two words must be, by `char_similarity`, for a replaced word to be marked
-- character by character rather than whole. `count` -> `counts` is 0.91; `return` ->
-- `result` (0.5) and `count` -> `total` (0.4) are different words, marked whole.
M.REFINE_SIMILARITY = 0.6

-- `tokens(line)` -> the line's tokens in order, each `{ text, s, e, kind }`: `s`/`e` its
-- 0-based, end-exclusive byte range, `kind` one of `"word"` (letters, digits, `_`, and
-- any non-ASCII character, so accented and CJK text stays in words), `"space"` (a run of
-- whitespace) or `"punct"` (one other character).
function M.tokens(line)
  local out = {}
  local i, n = 1, #line
  local find = string.find
  while i <= n do
    -- A run is found by one anchored pattern, not a character at a time: this runs on
    -- every changed line of a diff, and a whole-file change is every line of the file.
    local kind, j = "space", nil
    local _, e = find(line, "^[ \t\r\n\f\v]+", i)
    if not e then
      kind = "word"
      _, e = find(line, "^[%w_\128-\255]+", i)
      if not e then
        kind, e = "punct", i
      end
    end
    j = e + 1
    out[#out + 1] = { text = line:sub(i, e), s = i - 1, e = e, kind = kind }
    i = j
  end
  return out
end

-- `profile(line)` -> what `similarity` compares a line by, computed once per line: its
-- non-space tokens and its character pairs (bigrams), each as a bag with its size.
function M.profile(line)
  local words, nwords = {}, 0
  for _, t in ipairs(M.tokens(line)) do
    if t.kind ~= "space" then
      words[t.text] = (words[t.text] or 0) + 1
      nwords = nwords + 1
    end
  end
  local pairs_, npairs = {}, 0
  if not line:find("[\128-\255]") then
    -- ASCII: a character is a byte, and a pair is two of them.
    local sub = string.sub
    for k = 1, #line - 1 do
      local bigram = sub(line, k, k + 1)
      pairs_[bigram] = (pairs_[bigram] or 0) + 1
    end
    npairs = math.max(#line - 1, 0)
  else
    local chars = chars_of(line, char_starts(line))
    for k = 1, #chars - 1 do
      local bigram = chars[k] .. chars[k + 1]
      pairs_[bigram] = (pairs_[bigram] or 0) + 1
      npairs = npairs + 1
    end
  end
  return { words = words, nwords = nwords, pairs = pairs_, npairs = npairs }
end

-- The Dice coefficient of two bags: `2 * shared / (na + nb)`, shared counted with repeats.
local function dice(a, na, b, nb)
  if na + nb == 0 then
    return nil
  end
  local shared = 0
  for k, n in pairs(a) do
    local m = b[k]
    if m then
      shared = shared + math.min(n, m)
    end
  end
  return 2 * shared / (na + nb)
end

-- `similarity(a, b)` -> how alike two lines are, from 0 to 1: the higher of the share of
-- their non-space tokens they have in common and the share of their character pairs. The
-- tokens tell two edits of a long line apart; the character pairs catch an edit within a
-- word, which shares no whole word with its old self (`one` -> `ne`), while two different
-- words share none (`hello` and `one`). Two blank lines are alike (1). Cheap: counts, no
-- LCS, so a hunk can compare every removed line with every added one. `a` and `b` are
-- lines, or their `profile`.
function M.similarity(a, b)
  local pa = type(a) == "string" and M.profile(a) or a
  local pb = type(b) == "string" and M.profile(b) or b
  local w = dice(pa.words, pa.nwords, pb.words, pb.nwords)
  local c = dice(pa.pairs, pa.npairs, pb.pairs, pb.npairs)
  if w == nil and c == nil then
    return 1
  end
  return math.max(w or 0, c or 0)
end

-- Join spans with only a space or one punctuation character between them, so a phrase
-- that changed reads as one mark rather than a word at a time.
local function merge_gaps(spans, line)
  local out = {}
  for _, sp in ipairs(spans) do
    local last = out[#out]
    if last then
      local gap = line:sub(last[2] + 1, sp[1])
      if gap == "" or (#gap == 1 and gap:match("[%s%p]")) then
        last[2] = sp[2]
      else
        out[#out + 1] = { sp[1], sp[2] }
      end
    else
      out[#out + 1] = { sp[1], sp[2] }
    end
  end
  return out
end

-- inline(a_line, b_line) → the changed spans within a pair of lines, as `{ a = {{from,
-- to}...}, b = {{from,to}...} }` half-open 0-based byte ranges for highlight extmarks:
-- removed text on the `a` side, added text on the `b` side. A token LCS of the two
-- lines (see the header): changed words whole, a word replaced by a near twin refined to
-- its characters, and marks a space or one punctuation character apart joined. The
-- shared leading/trailing tokens are trimmed first, and a middle over
-- `INLINE_CELL_LIMIT` cells is one change.
--
-- `room` (optional) caps the LCS cells the call may spend in all, so a caller marking
-- many pairs can bound their total: past it, what is left is marked coarsely (a
-- differing middle as one change, a replaced word whole). The result's `cost` is the
-- cells spent.
function M.inline(a_line, b_line, room)
  a_line, b_line = a_line or "", b_line or ""
  room = room or math.huge
  local spent = 0
  local function spend(cells)
    room, spent = room - cells, spent + cells
  end
  if a_line == b_line then
    return { a = {}, b = {}, cost = 0 }
  end
  local ta, tb = M.tokens(a_line), M.tokens(b_line)
  local xa, xb = {}, {}
  for i, t in ipairs(ta) do
    xa[i] = t.text
  end
  for j, t in ipairs(tb) do
    xb[j] = t.text
  end
  local p = common_prefix(xa, xb)
  local sfx = common_suffix(xa, xb, p)
  local na, nb = #xa - sfx, #xb - sfx
  local sa, sb = {}, {}
  -- The whole token `t`, or its character spans from a refinement.
  local function whole(spans, t)
    spans[#spans + 1] = { t.s, t.e }
  end
  -- One run of removed tokens beside one of added ones.
  local function change(dels, adds)
    local a1, b1 = ta[dels[1]], tb[adds[1]]
    local alike = false
    if #dels == 1 and #adds == 1 and a1.kind == "word" and b1.kind == "word" then
      local sim, cells = char_similarity(a1.text, b1.text, room)
      spend(cells)
      alike = sim > M.REFINE_SIMILARITY
    end
    if alike then
      local inner, cells = char_inline(a1.text, b1.text, room)
      spend(cells)
      for _, sp in ipairs(inner.a) do
        sa[#sa + 1] = { a1.s + sp[1], a1.s + sp[2] }
      end
      for _, sp in ipairs(inner.b) do
        sb[#sb + 1] = { b1.s + sp[1], b1.s + sp[2] }
      end
      return
    end
    for _, i in ipairs(dels) do
      whole(sa, ta[i])
    end
    for _, j in ipairs(adds) do
      whole(sb, tb[j])
    end
  end
  local cells = (na - p) * (nb - p)
  if cells > M.INLINE_CELL_LIMIT or cells > room then
    if na > p then
      sa[1] = { ta[p + 1].s, ta[na].e }
    end
    if nb > p then
      sb[1] = { tb[p + 1].s, tb[nb].e }
    end
  else
    spend(cells)
    local mid_a, mid_b = {}, {}
    for i = p + 1, na do
      mid_a[#mid_a + 1] = xa[i]
    end
    for j = p + 1, nb do
      mid_b[#mid_b + 1] = xb[j]
    end
    local dels, adds = {}, {}
    local function flush()
      if #dels > 0 or #adds > 0 then
        change(dels, adds)
        dels, adds = {}, {}
      end
    end
    for _, op in ipairs(lcs_ops(mid_a, mid_b)) do
      if op.op == "same" then
        flush()
      elseif op.op == "del" then
        dels[#dels + 1] = op.a + p
      else
        adds[#adds + 1] = op.b + p
      end
    end
    flush()
  end
  table.sort(sa, function(x, y)
    return x[1] < y[1]
  end)
  table.sort(sb, function(x, y)
    return x[1] < y[1]
  end)
  return { a = merge_gaps(sa, a_line), b = merge_gaps(sb, b_line), cost = spent }
end

return M
