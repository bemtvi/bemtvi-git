-- bemtvi-git.diff — a file's diff against the diff base (or between two revisions), in
-- its own tab: one pane (unified) or two (side by side) of the same lines. Ported from
-- the SourceGit code view's diff, with git's data coming from `btv.git` here instead of
-- an app.
--
-- git finds the changed lines (`btv.git.diff_file`), and `model.lua` turns them and the
-- two versions into every line of the file. Fewer or more lines of context, or the other
-- layout, only rebuild the panes from those lines: no call to git.
--
-- The hunks of a file aren't code a grammar can read, so the colours come from each
-- version whole, parsed off-buffer (`btv.treesitter.highlight`), and are copied onto the
-- rows that show its lines.

local model = require("bemtvi-git.diff.model")
local status = require("bemtvi-git.status")
local sync = require("bemtvi-git.sync")

local M = {}

-- How much of a version gets parsed for colours; above it a diff shows plain.
M.max_colored_bytes = 1024 * 1024

-- What fills a row with no line opposite it.
M.filler = "╌"

-- How long a burst of edits in the diffed buffer settles before the diff follows it.
M.REFRESH_MS = 300

local PREFIX = "bemtvi-git: "

local KINDS = {
  normal = {},
  added = {
    line = "GitDiffAdd",
    current = "GitDiffAddCurrent",
    text = "GitDiffAddText",
    sign = "+",
    sign_group = "GitChangesAddSign",
  },
  deleted = {
    line = "GitDiffDelete",
    current = "GitDiffDeleteCurrent",
    text = "GitDiffDeleteText",
    sign = "-",
    sign_group = "GitChangesDeleteSign",
  },
}

local LAYOUTS = { unified = true, side_by_side = true }

-- The layers' priorities. A line tint above the syntax colours wins their own
-- backgrounds (markdown's inline code) and keeps their colours; the change the cursor
-- is in tints over the rest; the changed characters paint over everything.
local PRIORITY = { syntax = 150, tint = 160, current = 170, changed_text = 200 }

local state = {
  -- How it shows: { context, all, side_by_side, wrap }.
  layout = nil,
  -- What's diffed: the spec `open` got, and what was read for it.
  spec = nil,
  lines = nil,
  old_text = nil,
  new_text = nil,
  syntax = nil,
  language = nil,
  title = nil,
  -- What's on screen: a view per pane, and each pane's rows.
  views = {},
  panes = {},
  hunks = {},
  -- Which open or refresh this is, so what's late for an earlier one goes.
  generation = 0,
  -- The first row of the change marked as current, false for none.
  current = false,
  -- Subscriptions that follow the diffed buffer, and the debounced refresh they call.
  follow = {},
  refresh = nil,
  moved = nil,
  -- The last version parsed for colours, per side: `{ language, text, spans }`.
  parsed = {},
}

-- Raises with the plugin's prefix, as the user sees it.
local function fail(msg)
  error(PREFIX .. msg, 0)
end

local function layout_default()
  local layout = btv.o["git.diff_layout"]
  if not LAYOUTS[layout] then
    fail("git.diff_layout must be 'unified' or 'side_by_side', got " .. tostring(layout))
  end
  local context = btv.o["git.diff_context"]
  if type(context) ~= "number" or context < 0 or context % 1 ~= 0 then
    fail("git.diff_context must be a whole number of lines, got " .. tostring(context))
  end
  return { context = context, all = false, side_by_side = layout == "side_by_side", wrap = false }
end

local function pad(n, width)
  return string.format("%" .. width .. "s", n > 0 and n or "")
end

local function digits(lines)
  local width = 1
  for _, line in ipairs(lines) do
    width = math.max(width, #tostring(line.old), #tostring(line.new))
  end
  return width
end

-- The gutter's numbers: both in a pane that has both versions, else its own side's.
local function numbers(row, pane_index, side_by_side, width)
  if not side_by_side then
    return pad(row.old, width) .. " " .. pad(row.new, width) .. " "
  end
  return pad(pane_index == 1 and row.old or row.new, width) .. " "
end

local function pane_text(pane)
  local out = {}
  for i, row in ipairs(pane) do
    if row.gap then
      out[i] = string.format("⋯ %d unchanged line%s", row.gap, row.gap == 1 and "" or "s")
    else
      out[i] = row.text or ""
    end
  end
  return out
end

-- The marks of one row of pane `pane_index` (`line` 0-based): the numbers beside it, its
-- tint and sign, and the changed characters over that.
local function row_marks(out, row, line, pane_index)
  if row.gap then
    out[#out + 1] = { line, 0, line_hl_group = "Folded", priority = 100 }
    return
  elseif row.filler then
    out[#out + 1] =
      { line, 0, line_fill = { text = M.filler, hl_group = "NonText" }, priority = 100 }
    return
  end
  local kind = KINDS[row.kind]
  out[#out + 1] = {
    line,
    0,
    gutter_text = { { numbers(row, pane_index, state.side_by_side, state.width), "LineNr" } },
  }
  if kind.line then
    out[#out + 1] = { line, 0, line_hl_group = kind.line, priority = PRIORITY.tint }
    out[#out + 1] =
      { line, 0, sign_text = kind.sign, sign_hl_group = kind.sign_group, priority = 100 }
    for _, span in ipairs(row.spans or {}) do
      out[#out + 1] = {
        line,
        span[1],
        end_row = line,
        end_col = span[2],
        hl_group = kind.text,
        priority = PRIORITY.changed_text,
      }
    end
  end
end

-- The stronger tint of the change the cursor is in, on a row of it.
local function current_row_marks(out, row, line)
  local rows = state.current_rows
  if not rows or line + 1 < rows[1] or line + 1 > rows[2] then
    return
  end
  local group = row.filler and "GitDiffFillerCurrent" or (KINDS[row.kind] or {}).current
  if group then
    out[#out + 1] = { line, 0, line_hl_group = group, priority = PRIORITY.current }
  end
end

-- The version's colours on a row showing it. A deleted line takes the old version's,
-- the rest the new one's; an unchanged line reads the same in both. They paint below
-- the line tint's priority, so a group's own background (markdown's inline code) gives
-- way to the tint on a changed row and the colours stay (bemtvi's line-background rule).
local function syntax_row_marks(out, row, line)
  local syntax = state.syntax
  if not syntax then
    return
  end
  local spans, block
  if row.kind == "deleted" then
    spans, block = syntax.old[row.old], syntax.old_bg[row.old]
  elseif row.kind then
    spans, block = syntax.new[row.new], syntax.new_bg[row.new]
  end
  -- A fence's background is a line background, as a buffer paints it; under the
  -- diff tint, which outranks it on a changed row.
  if block then
    out[#out + 1] = { line, 0, line_hl_group = "@markup.raw.block", priority = PRIORITY.syntax }
  end
  for _, span in ipairs(spans or {}) do
    out[#out + 1] = {
      line,
      span[1],
      end_row = line,
      end_col = span[2],
      hl_group = "@" .. span[3],
      priority = PRIORITY.syntax,
    }
  end
end

-- The rows `top`..`bot` (0-based) of the pane a provider run is for. A diff of every
-- line of a big file (a reindent, `a` for all lines) has a row per line, and marks set
-- on every row cost seconds on each open or refresh; the rows on screen cost a screenful.
local function paint(ctx, publish)
  local out = {}
  for i, view in ipairs(state.views) do
    local pane = state.panes[i]
    if pane and view:bufnr() == ctx.buf then
      for r = ctx.top + 1, math.min(ctx.bot + 1, #pane) do
        row_marks(out, pane[r], r - 1, i)
        syntax_row_marks(out, pane[r], r - 1)
        current_row_marks(out, pane[r], r - 1)
      end
      break
    end
  end
  publish(out)
end

-- Paint the panes' buffers, or none.
local function provide()
  local bufs = {}
  for _, view in ipairs(state.views) do
    if view:bufnr() then
      bufs[#bufs + 1] = view:bufnr()
    end
  end
  btv.decor.provider({ name = "bemtvi-git.diff", bufs = { buf = bufs }, on_range = paint })
end

-- Repaint the panes' rows on screen.
local function repaint()
  for _, view in ipairs(state.views) do
    if view:bufnr() then
      btv.decor.invalidate({ buf = view:bufnr() })
    end
  end
end

-- A window's cursor line, 1-based.
local function cursor_row(win)
  return btv.win.call(win, btv.win.saveview).lnum
end

-- Whether `win` shows one of the panes.
local function ours(win)
  for _, view in ipairs(state.views) do
    if view:winid() == win then
      return true
    end
  end
  return false
end

-- The pane index of `win`, or nil.
local function pane_of(win)
  for i, view in ipairs(state.views) do
    if view:winid() == win then
      return i
    end
  end
  return nil
end

-- Keeps the side-by-side panes' views and cursors together, by the row.
local pane_sync = sync.new(function()
  return state.views
end, function(msg)
  btv.notify(PREFIX .. msg, btv.log.levels.ERROR)
end)

local function stop_sync()
  pane_sync:stop()
end

local function start_sync()
  pane_sync:start()
end

-- Which change the cursor is at or past, 0 before the first.
local function change_at(row)
  local at = 0
  for i, start in ipairs(state.hunks) do
    if start > row then
      break
    end
    at = i
  end
  return at
end

-- Marks the change in rows `first..last` in every pane; no `first` for none. A change
-- can be every row of a big file, so it is painted with the rest, on the rows on screen.
local function paint_current(first, last)
  state.current_rows = first and { first, last } or nil
  repaint()
end

-- The change the cursor is in stands out across the panes. `row` is where it's on its
-- way to: a move is queued, and reading it now would say where it was.
local function follow_cursor(row)
  local win = btv.win.current()
  if not ours(win) then
    return
  end
  row = row or cursor_row(win)
  local first, last = model.run(state.panes, row)
  if (first or false) ~= state.current then
    state.current = first or false
    paint_current(first, last)
  end
end

-- `go(where)`: move to a change, `"first"`, `"prev"`, `"next"` or `"last"`, and say which
-- it is (`change 2/5`). Past either end it stays, and says so.
function M.go(where)
  local win = btv.win.current()
  if not ours(win) then
    fail("not in a diff")
  end
  local at = cursor_row(win)
  local target
  if where == "first" then
    target = state.hunks[1]
  elseif where == "last" then
    target = state.hunks[#state.hunks]
  elseif where == "next" then
    for _, start in ipairs(state.hunks) do
      if start > at then
        target = start
        break
      end
    end
  elseif where == "prev" then
    for i = #state.hunks, 1, -1 do
      if state.hunks[i] < at then
        target = state.hunks[i]
        break
      end
    end
  else
    fail("can't go to: " .. tostring(where))
  end
  if not target then
    btv.echo(
      #state.hunks == 0 and "no changes"
        or (where == "next" and "no next change" or "no previous change")
    )
    return
  end
  -- At the top of the pane, as `zt`, with as much of the change as fits below. The
  -- cursor first, as a cursor out of its view scrolls the view back to it.
  btv.win.set_cursor(win, target, 0)
  btv.win.set_topline(win, target)
  follow_cursor(target)
  btv.echo(string.format("change %d/%d", change_at(target), #state.hunks))
end

-- The file's line the cursor is on: the new version's, or for a deleted line the new
-- line that took its place (the next one that's in the new version).
local function file_line_here()
  local win = btv.win.current()
  local index = pane_of(win)
  if not index then
    return nil
  end
  local pane = state.panes[index]
  local row = cursor_row(win)
  for r = row, #pane do
    local cell = pane[r]
    if cell.new and cell.new > 0 then
      return cell.new
    end
  end
  for r = row - 1, 1, -1 do
    local cell = pane[r]
    if cell.new and cell.new > 0 then
      return cell.new
    end
  end
  return 1
end

-- `jump()`: open the diffed file at the line under the cursor, in the window the diff
-- was opened from. Only a diff of the working copy has a file to jump to.
function M.jump()
  local spec = state.spec
  if not spec then
    fail("no diff open")
  end
  if spec.new_rev then
    btv.echo("this diff is of " .. spec.new_rev .. ", not of the file on disk")
    return
  end
  local line = file_line_here() or 1
  local file = spec.file
  M.close()
  -- A located open: a file not loaded yet is read off the editor tick, and its cursor
  -- placed once its text is in (its name shows before that, so waiting for the name
  -- and setting the cursor then lands it on line 1).
  btv.picker.edit({ path = file, row = line })
end

-- The file's place the cursor is at, to find again in the next layout.
local function cursor_place()
  local win = state.views[1] and state.views[1]:winid()
  if not win then
    return nil
  end
  local row = cursor_row(win)
  for _, pane in ipairs(state.panes) do
    local cell = pane[row]
    if cell and (cell.old or cell.new) then
      return cell
    end
  end
  return nil
end

local function stop_following()
  for _, id in ipairs(state.follow) do
    btv.off(id)
  end
  state.follow = {}
  if state.refresh then
    state.refresh:cancel()
    state.refresh = nil
  end
end

local function forget()
  stop_sync()
  stop_following()
  if state.moved then
    btv.autocmd.del(state.moved)
    state.moved = nil
  end
  state.views, state.panes, state.hunks = {}, {}, {}
  state.spec, state.lines, state.syntax, state.language = nil, nil, nil, nil
  state.current = false
  state.current_rows = nil
  state.parsed = {}
  provide()
end

-- A diff in panes is one thing: closing one closes them all.
local function closed()
  if #state.views == 0 then
    return
  end
  local views = state.views
  state.generation = state.generation + 1
  forget()
  for _, view in ipairs(views) do
    view:on_close(function() end)
    if view:winid() then
      view:close()
    end
  end
end

local function make_view(name)
  local view = btv.view.create({ name = name })
  view:on_close(closed)
  return view
end

local parse -- defined below, before `colour`
local keys_for -- defined below; installs the pane keys on a buffer

-- The panes the layout wants, keeping what's there. The first takes a new tab, so `q`
-- (or closing the tab) puts everything back as it was.
local function ensure_views(count)
  if #state.views == 0 then
    state.views[1] = make_view(state.title)
    state.views[1]:mount({ tab = true })
  end
  if count == 2 and not state.views[2] then
    -- A vertical split opens to the left, so the view that was here shows the new
    -- version, and the new window the old one.
    local old = make_view(state.title .. " (old)")
    old:mount({ split = "vsplit" })
    state.views = { old, state.views[1] }
    old:focus()
    start_sync()
  elseif count == 1 and state.views[2] then
    stop_sync()
    local old = state.views[1]
    state.views = { state.views[2] }
    old:on_close(function() end)
    old:close()
  end
end

local function render(keep_cursor)
  local place = keep_cursor and cursor_place() or nil
  local was_row = keep_cursor
      and state.views[1]
      and state.views[1]:winid()
      and cursor_row(state.views[1]:winid())
    or nil
  local generation = state.generation
  state.shown = false
  local context = not state.layout.all and state.layout.context or nil
  local visible = model.visible(state.lines, context)
  local side_by_side = state.layout.side_by_side
  local panes = side_by_side and model.side_by_side(visible) or model.unified(visible)
  state.panes = panes
  state.hunks = model.hunks(panes)
  ensure_views(#panes)
  local width = digits(state.lines)
  local views = { table.unpack(state.views) }
  for i, view in ipairs(views) do
    view:set_lines(pane_text(panes[i]))
  end
  return btv
    .wait_for(function()
      for _, view in ipairs(views) do
        if not view:bufnr() or not view:winid() then
          return false
        end
      end
      return true
    end, { tries = 400, interval = 5, message = PREFIX .. "the diff view never mounted" })
    :next(function()
      if generation ~= state.generation or state.panes ~= panes then
        return
      end
      state.width, state.side_by_side = width, side_by_side
      provide()
      repaint()
      for _, view in ipairs(views) do
        local win, buf = view:winid(), view:bufnr()
        -- Panes line up row for row, which a wrapped line in one would undo.
        btv.wo[win].wrap = state.layout.wrap and not side_by_side
        btv.wo[win].number = false
        btv.wo[win].relativenumber = false
        btv.wo[win].signcolumn = "yes"
        -- Set by hand in `start_sync`: smooth scrolling would have the panes apart.
        btv.wo[win].scrollanim = not side_by_side
        keys_for(buf)
        btv.contextmenu.set(
          buf,
          { "bemtvi-git-diff", table.unpack(btv.contextmenu.default_readonly) }
        )
      end
      local row = place and model.row_of(panes[1], place.old, place.new) or nil
      if not row and side_by_side and place then
        row = model.row_of(panes[2], place.old, place.new)
      end
      -- Its line may be gone (edited away, say): stay about there, as the next change
      -- is close.
      row = row or (was_row and math.min(was_row, #panes[1])) or state.hunks[1] or 1
      for _, view in ipairs(views) do
        btv.win.set_cursor(view:winid(), row, 0)
      end
      state.current = nil
      follow_cursor(row)
      state.shown = true
    end)
end

-- `parse(side, language, text)` -> promise of the highlight spans of a version. A
-- version parsed last time for that side (the old one, as the diffed buffer is edited)
-- isn't parsed again: the parse runs on the editor tick, and costs a big file a hitch.
parse = function(side, language, text)
  local last = state.parsed[side]
  if last and last.language == language and last.text == text then
    return last.spans
  end
  local spans = btv.treesitter.highlight(language, text)
  state.parsed[side] = { language = language, text = text, spans = spans }
  return spans
end

-- Colours for the diff showing, once both versions are parsed.
local function colour()
  local generation = state.generation
  local language = state.language
  if not language then
    return
  end
  local old, new = state.old_text, state.new_text
  if #old > M.max_colored_bytes or #new > M.max_colored_bytes then
    return
  end
  -- The version lines (1-based) a full-line background covers (a markdown fence).
  local function line_set(lines)
    local out = {}
    for _, l in ipairs(lines or {}) do
      out[l + 1] = true
    end
    return out
  end
  local function by_line(spans)
    local out = {}
    for _, span in ipairs(spans) do
      if span.col_end > span.col_start then
        local line = span.line + 1
        out[line] = out[line] or {}
        table.insert(out[line], { span.col_start, span.col_end, span.group })
      end
    end
    return out
  end
  btv
    .async(function()
      local old_spans = btv.await(parse("old", language, old))
      local new_spans = btv.await(parse("new", language, new))
      if generation ~= state.generation then
        return
      end
      state.syntax = {
        old = by_line(old_spans),
        new = by_line(new_spans),
        old_bg = line_set(old_spans.line_bg),
        new_bg = line_set(new_spans.line_bg),
      }
      repaint()
    end)()
    :catch(function(e)
      btv.notify(PREFIX .. "colouring the diff: " .. tostring(e), btv.log.levels.WARN)
    end)
end

-- The buffer showing `file`, if one is loaded.
local function buffer_of(file)
  local want = btv.utils.normalize(file)
  for _, buf in ipairs(btv.buf.list()) do
    local name = btv.buf.name(buf)
    if name and name ~= "" and btv.utils.normalize(name) == want then
      return buf
    end
  end
  return nil
end

-- Reads both versions and the hunks between them for `spec`. Returns `{ lines, old_text,
-- new_text }`.
local gather = btv.async(function(spec)
  local file = spec.file
  local old_file = file
  local old_rev, merge_base, new_lines, hunks_promise
  if spec.new_rev then
    -- Two revisions: the file at `new_rev` against `rev` (default its first parent).
    old_rev = spec.rev
    if old_rev == nil then
      old_rev = spec.new_rev .. "^"
    end
    merge_base = false
    local ok, text = pcall(btv.await, btv.git.show(file, spec.new_rev))
    if not ok then
      fail(type(text) == "table" and (text.message or text.code) or tostring(text))
    end
    new_lines = model.lines_of(text)
    if old_rev == false then
      -- No old side (a root commit's change): every line is added.
      local hunks = #new_lines > 0
          and { { old_start = 0, old_count = 0, new_start = 1, new_count = #new_lines } }
        or {}
      return {
        lines = model.build({}, new_lines, hunks),
        old_text = "",
        new_text = table.concat(new_lines, "\n"),
        old_rev = "nothing",
        merge_base = false,
      }
    end
    -- A commit that renamed the file compares with the old path's blob.
    old_file = spec.old_file or file
    hunks_promise = btv.git.diff_file(file, old_file, { rev = old_rev, text = text })
  else
    old_rev = spec.rev
    merge_base = spec.merge_base
    if old_rev == nil then
      local base = status.base()
      old_rev, merge_base = base.rev, base.merge_base
    end
    local buf = spec.buf
    if buf then
      if btv.bo[buf].fileformat == "mac" then
        fail("can't diff " .. file .. ": its line endings are mac (CR), which git doesn't split")
      end
      -- Read in the same tick the diff is asked for, so both see the same text.
      new_lines = btv.buf.lines(buf, 0, -1, false)
      hunks_promise =
        btv.git.diff_file(file, file, { rev = old_rev, merge_base = merge_base, buf = buf })
    else
      local ok, text = pcall(btv.await, btv.fs.read_text(file))
      if not ok then
        fail(
          "can't read " .. file .. ": " .. tostring(type(text) == "table" and text.message or text)
        )
      end
      new_lines = model.lines_of(text)
      hunks_promise =
        btv.git.diff_file(file, file, { rev = old_rev, merge_base = merge_base, text = text })
    end
  end
  local ok, diff = pcall(btv.await, hunks_promise)
  if not ok then
    fail(type(diff) == "table" and (diff.message or diff.code) or tostring(diff))
  end
  local old_ok, old_text =
    pcall(btv.await, btv.git.show(old_file, old_rev, { merge_base = merge_base }))
  if not old_ok then
    -- A file with no version at the base is all added lines.
    if not (type(old_text) == "table" and old_text.code == "ENOENT") then
      fail(type(old_text) == "table" and (old_text.message or old_text.code) or tostring(old_text))
    end
    old_text = ""
  end
  local old_lines = model.lines_of(old_text)
  return {
    lines = model.build(old_lines, new_lines, diff.hunks),
    old_text = table.concat(old_lines, "\n"),
    new_text = table.concat(new_lines, "\n"),
    old_rev = old_rev,
    merge_base = merge_base,
  }
end)

-- What the tab is called: the file, and what it's compared with.
local function title_of(spec, got)
  local name = btv.utils.basename(spec.file)
  local old = (got.merge_base and "merge base of " or "") .. got.old_rev
  local new = spec.new_rev or (spec.buf and "buffer" or "working tree")
  return string.format("%s (%s → %s)", name, old, new)
end

-- Follows the diffed buffer: edits and writes refresh the diff, debounced.
local function follow(buf)
  stop_following()
  state.refresh = btv.utils.debounce(function()
    M.refresh()
  end, M.REFRESH_MS)
  state.follow[1] = btv.on(
    { "TextChanged", "TextChangedI", "BufWritePost" },
    { buffer = buf },
    function()
      if state.refresh then
        state.refresh()
      end
    end
  )
end

-- `open(spec)` -> promise: show the diff of `spec.file`, in a new tab, replacing a diff
-- already open. It fulfils with `true` once shown, `false` when a newer open overtook it.
--
-- ```
-- spec.file        the file (an absolute path)
-- spec.buf         diff this buffer's text, unsaved edits included (default: the
--                  file's buffer when one is loaded, else the file on disk)
-- spec.rev         the old side's revision (default: the diff base, git.base)
-- spec.merge_base  compare against the merge base of rev and HEAD
-- spec.new_rev     diff the file at this revision instead of the working copy; the
--                  old side then defaults to its first parent (`new_rev^`), and
--                  `rev = false` makes it empty (a root commit's change)
-- spec.old_file    with new_rev: the file's path on the old side, when the commit
--                  renamed it (an absolute path; default spec.file)
-- ```
--
-- A diff of a buffer follows its edits.
function M.open(spec)
  if type(spec) ~= "table" or type(spec.file) ~= "string" or spec.file == "" then
    error(PREFIX .. "diff.open needs { file = <path> }", 2)
  end
  spec = btv.tbl.extend("force", {}, spec)
  spec.file = btv.utils.normalize(spec.file)
  if spec.old_file ~= nil then
    if type(spec.old_file) ~= "string" or spec.old_file == "" or not spec.new_rev then
      error(PREFIX .. "diff.open: old_file must be a path, and goes with new_rev", 2)
    end
    spec.old_file = btv.utils.normalize(spec.old_file)
  end
  if not spec.new_rev and spec.buf == nil then
    spec.buf = buffer_of(spec.file)
  end
  -- Only the newest open shows, whichever reads its versions first. Until it lands it
  -- is `requested`: what a base change reopens, not the diff it is about to replace.
  state.opening = (state.opening or 0) + 1
  local opening = state.opening
  state.requested = spec
  return btv.async(function()
    local ok, got = pcall(btv.await, gather(spec))
    if opening ~= state.opening then
      return false
    end
    state.requested = nil
    if not ok then
      error(got, 0)
    end
    closed()
    state.generation = state.generation + 1
    state.spec = spec
    state.layout = layout_default()
    state.lines = got.lines
    state.old_text, state.new_text = got.old_text, got.new_text
    state.syntax = nil
    state.language = btv.filetype.match(spec.file)
    state.title = title_of(spec, got)
    if not state.moved then
      -- A modeless session rests in Insert, which has an event of its own.
      state.moved = btv.autocmd.create({ "CursorMoved", "CursorMovedI" }, {
        callback = function()
          follow_cursor()
        end,
      })
    end
    if spec.buf and not spec.new_rev then
      follow(spec.buf)
    end
    btv.await(render(false))
    colour()
    return true
  end)()
end

-- `refresh()` -> promise: read the diff again (`R`), keeping the cursor's place.
function M.refresh()
  local spec = state.spec
  if not spec then
    return btv.promise.resolve()
  end
  local generation = state.generation
  -- Only the newest refresh shows: an older one that resolves first would show text the
  -- buffer no longer has, and bump the generation the newer one checks.
  state.asked = (state.asked or 0) + 1
  local asked = state.asked
  return btv
    .async(function()
      if spec.buf and not btv.buf.is_valid(spec.buf) then
        spec.buf = nil
      end
      local got = btv.await(gather(spec))
      if generation ~= state.generation or state.spec ~= spec or asked ~= state.asked then
        return
      end
      state.generation = state.generation + 1
      state.lines = got.lines
      state.old_text, state.new_text = got.old_text, got.new_text
      state.syntax = nil
      btv.await(render(true))
      colour()
    end)()
    :catch(function(e)
      btv.notify(tostring(e), btv.log.levels.ERROR)
    end)
end

-- `layout(changes)`: change how the diff shows, at once and keeping the cursor's place,
-- with what's already read: `{ side_by_side, all, context, wrap }`, each optional.
function M.layout(changes)
  if not state.spec then
    fail("no diff open")
  end
  if changes.context ~= nil then
    if type(changes.context) ~= "number" or changes.context < 0 or changes.context % 1 ~= 0 then
      fail("context must be a whole number of lines, got " .. tostring(changes.context))
    end
    state.layout.context = changes.context
  end
  for _, name in ipairs({ "side_by_side", "all", "wrap" }) do
    if changes[name] ~= nil then
      if type(changes[name]) ~= "boolean" then
        fail(name .. " must be a boolean, got " .. tostring(changes[name]))
      end
      state.layout[name] = changes[name]
    end
  end
  return render(true)
end

-- The file the open diff is of, when the current window is one of its panes: what
-- `:GitDiff` with no argument diffs from there.
function M.file_here()
  if state.spec and ours(btv.win.current()) then
    return state.spec.file
  end
  return nil
end

-- The diff base options changed: an open diff that compares against the base opens
-- again against the new one (its panes are named after the base), in the layout it had.
--
-- An open still reading is what shows next, so that is what opens again (it may have
-- read the old base), in its own layout; the diff it replaces is left alone.
function M.base_changed()
  local pending = state.requested
  local spec = pending or state.spec
  if not (spec and spec.rev == nil and not spec.new_rev) then
    return
  end
  local layout = not pending and state.layout or nil
  -- The diffed buffer may be gone since: the file on disk then, as `refresh` does.
  if spec.buf and not btv.buf.is_valid(spec.buf) then
    spec.buf = nil
  end
  M.open(spec)
    :next(function(shown)
      if shown and layout then
        return M.layout(layout)
      end
    end)
    :catch(function(e)
      btv.notify(tostring(e), btv.log.levels.ERROR)
    end)
end

-- The layout showing, a copy (for the specs and the menu).
function M.current_layout()
  return state.layout and btv.tbl.extend("force", {}, state.layout) or nil
end

-- What the open diff shows, for the specs: `{ panes = { { row = text, … }, … }, hunks,
-- title }`, or nil.
function M.state()
  if not state.spec then
    return nil
  end
  local panes = {}
  for i, pane in ipairs(state.panes) do
    panes[i] = pane_text(pane)
  end
  return {
    panes = panes,
    hunks = state.hunks,
    title = state.title,
    lines = state.lines,
    shown = state.shown == true,
  }
end

-- The diff's views, for the specs.
function M._views()
  return state.views
end

-- `close()`: take the diff off the screen.
function M.close()
  closed()
end

-- The keys every pane has.
local KEYS = {
  {
    "]c",
    "next change",
    function()
      M.go("next")
    end,
  },
  {
    "[c",
    "previous change",
    function()
      M.go("prev")
    end,
  },
  {
    "[C",
    "first change",
    function()
      M.go("first")
    end,
  },
  {
    "]C",
    "last change",
    function()
      M.go("last")
    end,
  },
  {
    "s",
    "toggle side by side",
    function()
      M.layout({ side_by_side = not state.layout.side_by_side })
    end,
  },
  {
    "a",
    "toggle all lines",
    function()
      M.layout({ all = not state.layout.all })
    end,
  },
  {
    "+",
    "more context",
    function()
      M.layout({ context = state.layout.context + 1, all = false })
    end,
  },
  {
    "-",
    "less context",
    function()
      M.layout({ context = math.max(0, state.layout.context - 1), all = false })
    end,
  },
  {
    "w",
    "toggle wrap (unified)",
    function()
      M.layout({ wrap = not state.layout.wrap })
    end,
  },
  {
    "R",
    "read the diff again",
    function()
      M.refresh()
    end,
  },
  {
    "<CR>",
    "open the file at this line",
    function()
      M.jump()
    end,
  },
  {
    "q",
    "close the diff",
    function()
      M.close()
    end,
  },
}

keys_for = function(buf)
  for _, mode in ipairs({ "n", "helix", "modeless" }) do
    for _, k in ipairs(KEYS) do
      btv.keymap.set(mode, k[1], k[3], { buffer = buf, desc = "git diff: " .. k[2] })
    end
  end
end

-- The diff's rows in the right-click menu.
btv.contextmenu.groups["bemtvi-git-diff"] = {
  when = function()
    return state.spec ~= nil and ours(btv.win.current())
  end,
  items = function()
    local layout = state.layout
    return {
      {
        label = layout.side_by_side and "Unified" or "Side by side",
        detail = "s",
        action = function()
          M.layout({ side_by_side = not layout.side_by_side })
        end,
      },
      {
        label = layout.all and "Only changes and context" or "All lines",
        detail = "a",
        action = function()
          M.layout({ all = not layout.all })
        end,
      },
      {
        label = "Open the file at this line",
        detail = "<CR>",
        enabled = function()
          return state.spec ~= nil and not state.spec.new_rev
        end,
        action = M.jump,
      },
    }
  end,
}

return M
