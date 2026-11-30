-- bemtvi-git.diffall — every changed file's diff in one view, as `git diff` prints it in
-- a terminal: a heading per file, then its hunks with their context lines. It opens in the
-- right dock by default (`git.diff_all_place`), and `<CR>` opens the file at the line
-- under the cursor in the main editing area, leaving the view where it is.
--
-- The files and the base are the picker's (`git.base`, `git.merge_base`, untracked files
-- unless `git.untracked_changes` is off), and a file's text is its buffer's when one is
-- loaded, unsaved edits included, as the change marks compare it. The view follows: a
-- write, the editor getting the focus back or a base change reads everything again, and
-- an edit to a buffer re-reads that one file.

local status = require("bemtvi-git.status")
local model = require("bemtvi-git.diff.model")
local highlights = require("bemtvi-git.highlights")

local M = {}

local PREFIX = "bemtvi-git: "
local PROVIDER = "bemtvi-git.diffall"

-- Rows of diff shown per file; past it, a note says how many more there are (`d` shows
-- the file's whole diff in its own tab). A reindent of a big file would otherwise make a
-- view of tens of thousands of rows.
M.MAX_FILE_ROWS = 2000
-- Rows in the whole view; past it, a file's heading stands for its diff (`d` shows it).
M.MAX_ROWS = 20000
-- Files read in full; past it, the rest are listed by name only (`:GitChanges` has them).
M.MAX_FILES = 300
-- Files read at once.
M.CONCURRENCY = 8
-- Quiet time after an edit before the edited file is read again.
M.REFRESH_MS = 300

-- Where the view opens: a dock side, or a tab of its own.
M.PLACES = { right = true, left = true, top = true, bottom = true, tab = true }

local LETTER = {
  added = "A",
  modified = "M",
  deleted = "D",
  renamed = "R",
  conflict = "U",
  untracked = "?",
}

local state = {
  view = nil,
  root = nil,
  base = nil,
  -- One block per file, by repo-relative path, and their order.
  blocks = {},
  order = {},
  -- The rendered rows: `{ text, kind, path, line, rel, file_kind }`.
  rows = {},
  -- Newest full read asked for; an older one landing later is dropped.
  asked = 0,
  -- Per-buffer debounced re-reads, and the autocmds.
  pending = {},
  handlers = {},
  -- Files listed by name only, past `MAX_FILES`.
  more = 0,
}

local function fail(msg)
  error(PREFIX .. msg, 0)
end

local function message(e)
  return type(e) == "table" and (e.message or e.code) or tostring(e)
end

-- The buffer showing `path`, if one is loaded.
local function buffer_of(path)
  local want = btv.utils.normalize(path)
  for _, buf in ipairs(btv.buf.list()) do
    local name = btv.buf.name(buf)
    if name and name ~= "" and btv.bo[buf].buftype == "" and btv.utils.normalize(name) == want then
      return buf
    end
  end
  return nil
end

-- `hunk`'s first old and new line (git's U0 numbers name the line *before* an empty
-- side).
local function firsts(h)
  local o1 = h.old_count > 0 and h.old_start or h.old_start + 1
  local n1 = h.new_count > 0 and h.new_start or h.new_start + 1
  return o1, n1
end

-- `@@ -a,b +c,d @@` for a hunk of `b` old lines from `a` and `d` new lines from `c`.
local function hunk_header(a, b, c, d)
  -- An empty side is numbered by the line before it, as git does.
  local function side(start, count)
    if count == 0 then
      return (start - 1) .. ",0"
    elseif count == 1 then
      return tostring(start)
    end
    return start .. "," .. count
  end
  return "@@ -" .. side(a, b) .. " +" .. side(c, d) .. " @@"
end

-- The unified diff rows of one file: hunks of `old` against `new` (lists of lines) with
-- `context` lines around each change, hunks closer than twice that merged, as `git diff
-- -U<context>` groups them. Each row is `{ text, kind, line }`, `line` being the file's
-- line to open it at (for a removed line, the line now in its place).
function M.unified(old, new, hunks, context)
  local rows = {}
  local n_new = #new
  local function at(n)
    return math.max(1, math.min(n, math.max(n_new, 1)))
  end
  local i = 1
  while i <= #hunks do
    -- The hunks of this group: each next one starts within 2×context of the last's end.
    local j = i
    while j < #hunks do
      local a_o1 = firsts(hunks[j])
      local b_o1 = firsts(hunks[j + 1])
      if b_o1 - (a_o1 + hunks[j].old_count) > 2 * context then
        break
      end
      j = j + 1
    end
    local first_o, first_n = firsts(hunks[i])
    local lead = math.min(context, first_o - 1, first_n - 1)
    local group, old_count, new_count = {}, 0, 0
    -- Context lines are the same on both sides: they are read from the new version.
    for k = first_n - lead, first_n - 1 do
      group[#group + 1] = { text = " " .. (new[k] or ""), kind = "ctx", line = k }
    end
    old_count, new_count = lead, lead
    for k = i, j do
      local h = hunks[k]
      local o1, n1 = firsts(h)
      for l = o1, o1 + h.old_count - 1 do
        group[#group + 1] = { text = "-" .. (old[l] or ""), kind = "del", line = at(n1) }
      end
      for l = n1, n1 + h.new_count - 1 do
        group[#group + 1] = { text = "+" .. (new[l] or ""), kind = "add", line = l }
      end
      old_count, new_count = old_count + h.old_count, new_count + h.new_count
      -- The unchanged lines up to the next hunk of the group, or the trailing context.
      local from = n1 + h.new_count
      local to
      if k < j then
        local _, next_n1 = firsts(hunks[k + 1])
        to = next_n1 - 1
      else
        to = math.min(n_new, from + context - 1)
      end
      for l = from, to do
        group[#group + 1] = { text = " " .. (new[l] or ""), kind = "ctx", line = l }
      end
      local gap = math.max(0, to - from + 1)
      old_count, new_count = old_count + gap, new_count + gap
    end
    rows[#rows + 1] = {
      text = hunk_header(first_o - lead, old_count, first_n - lead, new_count),
      kind = "hunk",
      line = at(first_n),
    }
    for _, r in ipairs(group) do
      rows[#rows + 1] = r
    end
    i = j + 1
  end
  return rows
end

-- Read one file's diff -> promise of a block `{ file, rows, added, removed }`, or nil
-- when it has no changes to show.
local read_file = btv.async(function(root, base, f)
  local path = f.path or btv.utils.joinpath(root, f.rel)
  local old_path = (f.orig ~= nil and f.orig ~= "") and btv.utils.joinpath(root, f.orig) or path
  local block = { file = f, path = path, rows = {}, added = 0, removed = 0 }
  local function note(text)
    block.rows[#block.rows + 1] = { text = text, kind = "note", line = 1 }
    return block
  end
  if f.dir then
    return note("  a repository of its own (git lists it as one entry)")
  end

  local buf = f.path and buffer_of(f.path)
  if buf and btv.bo[buf].fileformat == "mac" then
    return note("  its line endings are mac (CR), which git doesn't split")
  end
  local new, opts
  if buf then
    new = btv.buf.lines(buf, 0, -1, false)
    opts = { rev = base.rev, merge_base = base.merge_base, buf = buf }
  elseif f.path then
    local ok, text = pcall(btv.await, btv.fs.read_text(f.path))
    if not ok then
      return note("  can't read it: " .. message(text))
    end
    new = model.lines_of(text)
    opts = { rev = base.rev, merge_base = base.merge_base, text = text }
  else
    new = {}
    opts = { rev = base.rev, merge_base = base.merge_base, text = "" }
  end
  local ok, diff = pcall(btv.await, btv.git.diff_file(root, old_path, opts))
  if not ok then
    return note("  " .. message(diff))
  end
  if diff.ignored then
    return nil
  end
  -- A file the listing didn't know (it became changed through an edit) may be untracked;
  -- a listed file's kind is the listing's (a `git rm`'d file is in neither the index nor
  -- untracked).
  if f.unlisted and diff.untracked then
    if btv.o["git.untracked_changes"] == false then
      return nil
    end
    block.untracked = true
  end
  if diff.binary then
    return note("  binary files differ")
  end
  if #diff.hunks == 0 then
    -- An empty new file is still a change; anything else with no hunks has none.
    if f.kind == "untracked" or f.kind == "added" then
      return note("  an empty file")
    end
    return nil
  end
  -- The old version is read only when some line was removed: context comes from the new.
  local old = {}
  for _, h in ipairs(diff.hunks) do
    if h.old_count > 0 then
      local shown_ok, text =
        pcall(btv.await, btv.git.show(old_path, base.rev, { merge_base = base.merge_base }))
      if shown_ok then
        old = model.lines_of(text)
      elseif not (type(text) == "table" and text.code == "ENOENT") then
        return note("  " .. message(text))
      end
      break
    end
  end
  block.added, block.removed = 0, 0
  for _, h in ipairs(diff.hunks) do
    block.added = block.added + h.new_count
    block.removed = block.removed + h.old_count
  end
  local rows = M.unified(old, new, diff.hunks, btv.o["git.diff_context"] or 3)
  if #rows > M.MAX_FILE_ROWS then
    local more = #rows - M.MAX_FILE_ROWS
    for k = #rows, M.MAX_FILE_ROWS + 1, -1 do
      rows[k] = nil
    end
    rows[#rows + 1] = {
      text = string.format("  ⋯ %d more lines (d shows the whole diff)", more),
      kind = "note",
      line = rows[#rows].line,
    }
  end
  block.rows = rows
  return block
end)

-- `fn(item)` -> promise over every item, at most `n` at once; fulfils with the results in
-- order (a rejection is a result too: `{ err = e }`).
local function map_limit(items, n, fn)
  return btv.promise.new(function(resolve)
    local out, next_i, running, done = {}, 1, 0, 0
    if #items == 0 then
      return resolve(out)
    end
    local function launch()
      while running < n and next_i <= #items do
        local i = next_i
        next_i = next_i + 1
        running = running + 1
        fn(items[i]):next(function(v)
          out[i] = v or false
        end, function(e)
          out[i] = { err = e }
        end):finally(function()
          running, done = running - 1, done + 1
          if done == #items then
            resolve(out)
          else
            launch()
          end
        end)
      end
    end
    launch()
  end)
end

-- What the rows' heading says the base is.
local function base_name(base)
  return (base.merge_base and "the merge base of " or "") .. base.rev
end

-- The view's rows from the blocks, in order.
local function build_rows()
  local rows = {}
  local files, added, removed = 0, 0, 0
  for _, rel in ipairs(state.order) do
    local b = state.blocks[rel]
    files, added, removed = files + 1, added + b.added, removed + b.removed
  end
  local head
  if files == 0 and state.more == 0 then
    head = "No changes against " .. base_name(state.base)
  else
    head = string.format(
      "%d changed file%s against %s   +%d -%d",
      files + state.more,
      files + state.more == 1 and "" or "s",
      base_name(state.base),
      added,
      removed
    )
  end
  rows[1] = { text = head, kind = "title" }
  for _, rel in ipairs(state.order) do
    local b = state.blocks[rel]
    local f = b.file
    local name = (f.orig ~= nil and f.orig ~= "") and (f.orig .. " → " .. f.rel) or f.rel
    local first = 1
    for _, r in ipairs(b.rows) do
      if r.kind ~= "note" then
        first = r.line
        break
      end
    end
    rows[#rows + 1] = { text = "", kind = "blank" }
    rows[#rows + 1] = {
      text = string.format("%s %s   +%d -%d", LETTER[f.kind] or "M", name, b.added, b.removed),
      kind = "file",
      file_kind = f.kind,
      path = b.path,
      line = first,
      rel = rel,
      gone = f.path == nil,
    }
    if #rows + #b.rows > M.MAX_ROWS then
      rows[#rows + 1] = {
        text = string.format("  ⋯ %d lines of diff left out (d shows them)", #b.rows),
        kind = "note",
        path = b.path,
        line = first,
        rel = rel,
        gone = f.path == nil,
      }
    else
      for _, r in ipairs(b.rows) do
        rows[#rows + 1] = {
          text = r.text,
          kind = r.kind,
          path = b.path,
          line = r.line,
          rel = rel,
          gone = f.path == nil,
        }
      end
    end
  end
  if state.more > 0 then
    rows[#rows + 1] = { text = "", kind = "blank" }
    rows[#rows + 1] = {
      text = string.format("⋯ %d more changed files: :GitChanges lists them all", state.more),
      kind = "note",
    }
  end
  return rows
end

-- The marks of rows `top`..`bot` (0-based) on screen.
local function paint(ctx, publish)
  local out = {}
  if not state.view or state.view:bufnr() ~= ctx.buf then
    return publish(out)
  end
  for r = ctx.top + 1, math.min(ctx.bot + 1, #state.rows) do
    local row = state.rows[r]
    local line = r - 1
    local kind = row.kind
    if kind == "title" then
      out[#out + 1] = { line, 0, end_col = #row.text, hl_group = "GitDiffAllTitle" }
    elseif kind == "file" then
      out[#out + 1] = { line, 0, end_col = #row.text, hl_group = "GitDiffAllFile" }
      out[#out + 1] =
        { line, 0, end_col = 1, hl_group = highlights.row(row.file_kind) or "GitDiffAllFile" }
    elseif kind == "hunk" then
      out[#out + 1] = { line, 0, end_col = #row.text, hl_group = "GitDiffAllHunk" }
    elseif kind == "add" then
      out[#out + 1] = { line, 0, line_hl_group = "GitDiffAdd" }
      out[#out + 1] = { line, 0, end_col = 1, hl_group = "GitChangesAddSign" }
    elseif kind == "del" then
      out[#out + 1] = { line, 0, line_hl_group = "GitDiffDelete" }
      out[#out + 1] = { line, 0, end_col = 1, hl_group = "GitChangesDeleteSign" }
    elseif kind == "note" then
      out[#out + 1] = { line, 0, end_col = #row.text, hl_group = "GitDiffAllNote" }
    end
  end
  publish(out)
end

local function provide()
  local buf = state.view and state.view:bufnr()
  btv.decor.provider({ name = PROVIDER, bufs = { buf = buf and { buf } or {} }, on_range = paint })
end

-- The row the cursor is on in the view (1-based), or nil when the view isn't showing.
local function cursor_row()
  local win = state.view and state.view:winid()
  if not win then
    return nil
  end
  return btv.cursor.get(win)[1]
end

-- Show the blocks, keeping the cursor on the same file's same line when it is still there.
local function render()
  local view = state.view
  if not view then
    return
  end
  local at = cursor_row()
  local was = at and state.rows[at]
  state.rows = build_rows()
  local lines, data = {}, {}
  for i, r in ipairs(state.rows) do
    lines[i] = r.text
    data[i] = r.path and { path = r.path, line = r.line, gone = r.gone } or false
  end
  view:set_lines(lines)
  view:set_userdata(data)
  if view:bufnr() then
    btv.decor.invalidate({ buf = view:bufnr() })
  end
  local win = view:winid()
  if win and was then
    local target
    for i, r in ipairs(state.rows) do
      if r.rel == was.rel and r.kind == was.kind and r.line == was.line then
        target = i
        break
      end
    end
    if not target then
      for i, r in ipairs(state.rows) do
        if r.rel == was.rel and r.kind == "file" then
          target = i
          break
        end
      end
    end
    target = math.min(target or at, #state.rows)
    btv.win.set_cursor(win, target, 0)
  end
end

-- Read every changed file again.
M.refresh = btv.async(function()
  if not state.view then
    return false
  end
  state.asked = state.asked + 1
  local asked = state.asked
  local base = status.base()
  local listed = btv.await(status.list(state.root, base))
  local hide_untracked = btv.o["git.untracked_changes"] == false
  local files, seen = {}, {}
  for _, f in ipairs(listed.files) do
    seen[f.rel] = true
    if not (hide_untracked and f.kind == "untracked") then
      files[#files + 1] = f
    end
  end
  -- A buffer with unsaved edits to a file that is clean on disk: the listing reads the
  -- disk and misses it, but its diff is what the view shows. It goes among the tracked
  -- files, in path order (an untracked one says so when read).
  local prefix = btv.utils.normalize(listed.root) .. "/"
  local edited = {}
  for _, buf in ipairs(btv.buf.list()) do
    local name = btv.buf.name(buf)
    if name and name ~= "" and btv.bo[buf].buftype == "" and btv.bo[buf].modified then
      local path = btv.utils.normalize(name)
      local rel = path:sub(1, #prefix) == prefix and path:sub(#prefix + 1) or nil
      if rel and not seen[rel] then
        seen[rel] = true
        edited[#edited + 1] = {
          rel = rel,
          path = path,
          kind = "modified",
          orig = "",
          index = " ",
          worktree = "M",
          unlisted = true,
        }
      end
    end
  end
  for _, f in ipairs(edited) do
    local at = #files + 1
    for i, other in ipairs(files) do
      if other.kind == "untracked" or other.rel > f.rel then
        at = i
        break
      end
    end
    table.insert(files, at, f)
  end
  local more = math.max(0, #files - M.MAX_FILES)
  for k = #files, M.MAX_FILES + 1, -1 do
    files[k] = nil
  end
  local root = listed.root
  local results = btv.await(map_limit(files, M.CONCURRENCY, function(f)
    return read_file(root, base, f)
  end))
  if asked ~= state.asked or not state.view then
    return false -- overtaken by a newer read, or closed meanwhile
  end
  state.root, state.base, state.more = root, base, more
  state.blocks, state.order = {}, {}
  for i, f in ipairs(files) do
    local r = results[i]
    if type(r) == "table" and r.err then
      r = {
        file = f,
        path = f.path,
        added = 0,
        removed = 0,
        rows = {
          { text = "  " .. message(r.err), kind = "note", line = 1 },
        },
      }
    end
    if r then
      if f.unlisted and r.untracked then
        f.kind, f.index, f.worktree = "untracked", "?", "?"
      end
      state.blocks[f.rel] = r
      state.order[#state.order + 1] = f.rel
    end
  end
  render()
  return true
end)

-- Read one buffer's file again (it was edited), adding it to the view when it has just
-- become changed and dropping it when it no longer is.
local refresh_buffer = btv.async(function(buf)
  if not state.view or not btv.buf.is_valid(buf) then
    return
  end
  local name = btv.buf.name(buf)
  if not name or name == "" then
    return
  end
  local path = btv.utils.normalize(name)
  local root = btv.utils.normalize(state.root) .. "/"
  if path:sub(1, #root) ~= root then
    return
  end
  local rel = path:sub(#root + 1)
  local known = state.blocks[rel]
  local f = known and known.file
    or {
      rel = rel,
      path = path,
      kind = "modified",
      orig = "",
      index = " ",
      worktree = "M",
      unlisted = true,
    }
  local asked = state.asked
  local ok, block = pcall(btv.await, read_file(state.root, state.base, f))
  if asked ~= state.asked or not state.view then
    return
  end
  if not ok then
    error(block, 0)
  end
  if block then
    if not known and block.untracked then
      f.kind, f.index, f.worktree = "untracked", "?", "?"
    end
    if not known then
      -- A newly changed file goes among the tracked ones, in path order.
      local at = #state.order + 1
      for i, r in ipairs(state.order) do
        local other = state.blocks[r].file
        if other.kind == "untracked" or r > rel then
          at = i
          break
        end
      end
      table.insert(state.order, at, rel)
    end
    state.blocks[rel] = block
  elseif known then
    state.blocks[rel] = nil
    for i, r in ipairs(state.order) do
      if r == rel then
        table.remove(state.order, i)
        break
      end
    end
  else
    return
  end
  render()
end)

local function stop_following()
  for _, id in ipairs(state.handlers) do
    btv.off(id)
  end
  state.handlers = {}
  for _, d in pairs(state.pending) do
    d:cancel()
  end
  state.pending = {}
end

local function forget()
  stop_following()
  state.view = nil
  state.rows, state.blocks, state.order = {}, {}, {}
  state.asked = state.asked + 1
  provide()
end

local function said(e)
  local msg = message(e)
  if msg:sub(1, #PREFIX) == PREFIX then
    msg = msg:sub(#PREFIX + 1)
  end
  btv.notify(PREFIX .. msg, btv.log.levels.ERROR)
end

local function refresh_said()
  M.refresh():catch(said)
end

local function follow()
  stop_following()
  local full = btv.utils.debounce(refresh_said, M.REFRESH_MS)
  state.handlers[#state.handlers + 1] = btv.on({ "BufWritePost", "FocusGained" }, function()
    full()
  end)
  state.handlers[#state.handlers + 1] = btv.on({ "TextChanged", "TextChangedI" }, function(a)
    if btv.bo[a.buf].buftype ~= "" then
      return
    end
    local d = state.pending[a.buf]
    if not d then
      d = btv.utils.debounce(function()
        refresh_buffer(a.buf):catch(said)
      end, M.REFRESH_MS)
      state.pending[a.buf] = d
    end
    d()
  end)
  state.handlers[#state.handlers + 1] = btv.on("BufDelete", function(a)
    local d = state.pending[a.buf]
    if d then
      d:cancel()
      state.pending[a.buf] = nil
    end
  end)
end

-- The row under the cursor of the view.
local function here()
  local at = cursor_row()
  return at and state.rows[at]
end

-- Open the file of the row under the cursor (or `data`) at its line, in the main area.
local function open_at(data)
  if not data or not data.path then
    return
  end
  if data.gone then
    btv.echo(btv.utils.basename(data.path) .. " is deleted: there is no file to open")
    return
  end
  btv.picker.edit({ path = data.path, row = data.line or 1 }, nil, "main")
end

-- Move to the next / previous row of `kind` ("hunk" or "file").
local function go(kind, step)
  local win = state.view and state.view:winid()
  if not win then
    return
  end
  local at = btv.cursor.get(win)[1]
  local i = at + step
  while i >= 1 and i <= #state.rows do
    if state.rows[i].kind == kind then
      btv.win.set_cursor(win, i, 0)
      return
    end
    i = i + step
  end
  btv.echo((step > 0 and "no next " or "no previous ") .. (kind == "hunk" and "change" or "file"))
end

local KEYS = {
  {
    "]c",
    "next change",
    function()
      go("hunk", 1)
    end,
  },
  {
    "[c",
    "previous change",
    function()
      go("hunk", -1)
    end,
  },
  {
    "]f",
    "next file",
    function()
      go("file", 1)
    end,
  },
  {
    "[f",
    "previous file",
    function()
      go("file", -1)
    end,
  },
  {
    "d",
    "this file's diff in its own tab",
    function()
      local row = here()
      if row and row.path and not row.gone then
        require("bemtvi-git.diff").open({ file = row.path }):catch(said)
      end
    end,
  },
  {
    "R",
    "read the changes again",
    refresh_said,
  },
  {
    "q",
    "close",
    function()
      M.close()
    end,
  },
}

-- How big the view is in a dock: about half the screen across, or 40% of it high.
local function dock_size(place)
  if place == "left" or place == "right" then
    return math.max(40, math.floor((btv.o.columns or 160) * 0.45))
  end
  return math.max(10, math.floor((btv.o.lines or 40) * 0.4))
end

-- `open(opts)` -> promise: show every changed file's diff, in the place `git.diff_all_place`
-- names (`opts.place` overrides it): a dock side (`"right"`, the default, `"left"`,
-- `"top"`, `"bottom"`) or `"tab"`. Already open, it reads the changes again and focuses
-- the view. `opts.dir` is a directory in the repository (default: the current file's,
-- else the working directory). Fulfils with the view once it shows.
M.open = btv.async(function(opts)
  opts = opts or {}
  local place = opts.place or btv.o["git.diff_all_place"] or "right"
  if not M.PLACES[place] then
    fail("git.diff_all_place must be right, left, top, bottom or tab, got " .. tostring(place))
  end
  -- Asked again from the view itself: read the same repository again.
  if state.view and btv.buf.current() == state.view:bufnr() and not opts.dir then
    btv.await(M.refresh())
    state.view:focus()
    return state.view
  end
  local dir = opts.dir
  if not dir then
    local name = btv.buf.name(btv.buf.current())
    dir = (name and name ~= "" and btv.bo[0].buftype == "") and btv.utils.dirname(name) or btv.cwd()
  end
  local ok, disc = pcall(btv.await, btv.git.discover(dir))
  if not ok then
    if type(disc) == "table" and disc.code == "ENOREPO" then
      fail("not in a git repository: " .. dir)
    end
    fail(message(disc))
  end
  state.root = disc.root
  -- Already open: show this repository's changes there (it may be another one now).
  if state.view then
    btv.await(M.refresh())
    state.view:focus()
    return state.view
  end
  local view = btv.view.create({ name = "git diff", filetype = "bemtvigitdiff" })
  state.view = view
  view:on_close(function()
    forget()
  end)
  view:on_select(function(_, data)
    open_at(data)
  end)
  for _, k in ipairs(KEYS) do
    btv.keymap.set(
      { "n", "helix", "modeless" },
      k[1],
      k[3],
      { buffer = view, desc = "git diff: " .. k[2] }
    )
  end
  view:set_lines({ "Reading the changes…" })
  local read_ok, err = pcall(btv.await, M.refresh())
  if not read_ok then
    view:close()
    forget()
    error(err, 0)
  end
  if state.view ~= view then
    return nil -- closed while it was read
  end
  if place == "tab" then
    view:mount({ tab = true })
  else
    view:mount({ dock = place, size = dock_size(place) })
  end
  btv.await(btv.wait_for(function()
    return view:bufnr() and view:winid()
  end, { message = PREFIX .. "the diff view never showed" }))
  if state.view ~= view then
    return nil
  end
  local win = view:winid()
  btv.wo[win].wrap = false
  btv.wo[win].number = false
  btv.wo[win].relativenumber = false
  btv.wo[win].cursorline = true
  provide()
  follow()
  return view
end)

-- `close()`: close the view.
function M.close()
  local view = state.view
  if not view then
    return
  end
  forget()
  view:close()
end

-- The base moved: read everything again.
function M.base_changed()
  if state.view then
    refresh_said()
  end
end

-- What the view shows, for the specs: `{ view, rows, root }`, or nil when closed.
function M.state()
  if not state.view then
    return nil
  end
  return { view = state.view, rows = state.rows, root = state.root }
end

return M
