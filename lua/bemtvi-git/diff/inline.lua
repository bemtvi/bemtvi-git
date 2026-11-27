-- bemtvi-git.diff.inline — which characters of a changed line changed: a character LCS
-- of the old and new line, bounded so a minified or generated line can't freeze the
-- editor. From bemtvi-diff, the one part of it bemtvi-git keeps: git diffs the lines,
-- and this marks the characters within a pair of them.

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

-- inline(a_line, b_line) → the changed character spans within a `change` row, as
-- { a = {{from,to}...}, b = {{from,to}...} } half-open 0-based BYTE ranges, ready to drop
-- into highlight extmarks (col / end_col). A character-level LCS of the two lines: the
-- characters NOT on the common subsequence are the edits — deletions land on the `a`
-- side, insertions on the `b` side.
--
-- Bounded: the shared leading/trailing characters are trimmed first (an edit inside a long line shrinks to a tiny middle, and
-- the trim can't change the answer — trimmed characters are equal, so the LCS would have
-- matched them anyway), and a middle still over `INLINE_CELL_LIMIT` cells degrades to
-- "the whole middle changed" instead of allocating the table.
function M.inline(a_line, b_line)
  a_line, b_line = a_line or "", b_line or ""
  if a_line == b_line then
    return { a = {}, b = {} } -- nothing to split into characters
  end
  local changed_a, changed_b = {}, {}
  local sa, la = char_starts(a_line)
  local sb, lb = char_starts(b_line)
  local ca, cb = chars_of(a_line, sa, la), chars_of(b_line, sb, lb)
  local na, nb = #ca, #cb
  local p = common_prefix(ca, cb)
  local s = common_suffix(ca, cb, p)

  if (na - s - p) * (nb - s - p) > M.INLINE_CELL_LIMIT then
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
  return { a = coalesce(changed_a, sa, la), b = coalesce(changed_b, sb, lb) }
end

return M
