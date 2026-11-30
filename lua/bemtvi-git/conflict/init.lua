-- bemtvi-git.conflict — a conflicted file's two sides over the result, in three panes of
-- its own tab that line up row for row. Ported from the SourceGit code view's merge
-- editor; here the result is the file's own buffer.
--
-- The conflicts come from git's markers in the buffer. Choosing a side for one replaces
-- its marker block in the buffer with the chosen lines, as typing them would; `u` puts
-- the block back. Nothing is saved or staged: `:w` and `git add` stay the user's. The
-- panes show what the buffer holds, and if the buffer is edited some other way, the
-- conflicts are read from it again.

local model = require("bemtvi-git.conflict.model")
local sync = require("bemtvi-git.sync")

local M = {}

-- How much of a pane gets parsed for colours.
M.max_colored_bytes = 1024 * 1024

M.filler = "╌"

-- How long the buffer's edits settle before its conflicts are read again: reading them
-- copies, compares and parses the whole file.
M.REREAD_MS = 150

local PREFIX = "bemtvi-git: "

local ns = btv.ns.create("bemtvi-git-conflict")
local ns_syntax = btv.ns.create("bemtvi-git-conflict-syntax")
local ns_active = btv.ns.create("bemtvi-git-conflict-active")

local KINDS = {
  common = {},
  ours = { line = "GitConflictOurs", sign = "-", sign_group = "GitChangesDeleteSign" },
  theirs = { line = "GitConflictTheirs", sign = "+", sign_group = "GitChangesAddSign" },
  marker = { line = "GitConflictMarker" },
  none = {},
}

-- The conflict the cursor is in stands out across the panes: its sides' tints
-- stronger, and a very subtle grey on the rest of its rows.
local ACTIVE = {
  none = "GitConflictActive",
  common = "GitConflictActive",
  ours = "GitConflictOursActive",
  theirs = "GitConflictTheirsActive",
  marker = "GitConflictActive",
}

-- What can be chosen, with the keys and menu labels.
local CHOICES = {
  { name = "ours", key = "co", label = "Take ours" },
  { name = "theirs", key = "ct", label = "Take theirs" },
  { name = "both", key = "cb", label = "Take both, ours first" },
  { name = "both_theirs_first", key = "cB", label = "Take both, theirs first" },
  { name = "undo", key = "u", label = "Undo the choice" },
}

local PANE_NAMES = { "ours", "theirs", "result" }

-- The layers' priorities, as the diff view's: a side's tint above the syntax colours
-- wins their own backgrounds and keeps their colours; the active conflict over that.
local PRIORITY = { syntax = 150, tint = 160, current = 170 }

local state = {
  buf = nil,
  file = nil,
  segments = nil,
  choices = {},
  -- The conflicts resolved, in the order they were: what `u` undoes off the conflicts.
  order = {},
  -- The buffer's lines as the conflict view last wrote or read them, to tell an edit
  -- made some other way.
  expected = nil,
  panes = nil,
  views = {},
  generation = 0,
  syntax = nil,
  language = nil,
  active = false,
  follow = nil,
  -- The debounced read of an edited buffer, and the changedtick it last compared.
  reread = nil,
  tick = nil,
  moved = nil,
  gone = nil,
  shown = false,
  -- Whether the panes' windows have their options and keys.
  set_up = false,
}

local function fail(msg)
  error(PREFIX .. msg, 0)
end

local function cursor_row(win)
  return btv.win.call(win, btv.win.saveview).lnum
end

local function ours(win)
  for _, view in ipairs(state.views) do
    if view:winid() == win then
      return true
    end
  end
  return false
end

-- The conflict `row` is in, and its number.
local function region_at(row)
  for i, region in ipairs(state.panes and state.panes.regions or {}) do
    if row >= region.first and row <= region.last then
      return region, i
    end
  end
  return nil
end

local function pane_rows(i)
  return state.panes[PANE_NAMES[i]]
end

-- Marks conflict `region` in every pane; nil for none.
local function paint_active(region)
  for i, view in ipairs(state.views) do
    local marks = {}
    if region then
      local rows = pane_rows(i)
      for row = region.first, region.last do
        marks[#marks + 1] = {
          line = row - 1,
          col = 0,
          line_hl_group = ACTIVE[rows[row].kind],
          priority = PRIORITY.current,
        }
      end
    end
    if view:bufnr() then
      view:set_decor(ns_active, marks)
    end
  end
end

-- The conflict the cursor is in stands out, as the cursor moves. `row` is where it's on
-- its way to: a move is queued, and reading it now would say where it was.
local function follow_cursor(row, force)
  local win = btv.win.current()
  if not state.panes or not ours(win) then
    return
  end
  local region, index = region_at(row or cursor_row(win))
  local at = region and (index .. (region.resolved and "r" or "u")) or false
  if at ~= state.active or force then
    state.active = at
    paint_active(region)
  end
end

local pane_sync = sync.new(function()
  return state.views
end, function(msg)
  btv.notify(PREFIX .. msg, btv.log.levels.ERROR)
end)

local function pane_text(rows)
  local out = {}
  for i, row in ipairs(rows) do
    out[i] = row.text
  end
  return out
end

local function pane_marks(rows, width)
  local out = {}
  for i, row in ipairs(rows) do
    local line = i - 1
    if row.kind == "none" then
      out[#out + 1] = {
        line = line,
        col = 0,
        line_fill = { text = M.filler, hl_group = "NonText" },
        priority = 100,
      }
    else
      local number = string.format("%" .. width .. "s ", row.number or "")
      out[#out + 1] = { line = line, col = 0, gutter_text = { { number, "LineNr" } } }
      local kind = KINDS[row.kind]
      if kind.line then
        out[#out + 1] =
          { line = line, col = 0, line_hl_group = kind.line, priority = PRIORITY.tint }
      end
      if kind.sign then
        out[#out + 1] = {
          line = line,
          col = 0,
          sign_text = kind.sign,
          sign_hl_group = kind.sign_group,
          priority = 100,
        }
      end
    end
  end
  return out
end

-- A pane's lines as a file to parse, and which row each is on. Markers and filler
-- aren't code.
local function version_of(rows)
  local lines, at = {}, {}
  for i, row in ipairs(rows) do
    if row.kind ~= "none" and row.kind ~= "marker" then
      lines[#lines + 1] = row.text
      at[#lines] = i
    end
  end
  return table.concat(lines, "\n") .. "\n", at
end

local function paint_syntax()
  if not state.syntax then
    return
  end
  for i, view in ipairs(state.views) do
    local marks = {}
    for _, span in ipairs(state.syntax[i] or {}) do
      marks[#marks + 1] = {
        line = span[1] - 1,
        col = span[2],
        end_row = span[1] - 1,
        end_col = span[3],
        hl_group = "@" .. span[4],
        priority = PRIORITY.syntax,
      }
    end
    for row in pairs((state.syntax[i] or {}).block or {}) do
      marks[#marks + 1] =
        { line = row - 1, col = 0, line_hl_group = "@markup.raw.block", priority = PRIORITY.syntax }
    end
    if view:bufnr() then
      view:set_decor(ns_syntax, marks)
    end
  end
end

local function colour()
  local generation, language, panes = state.generation, state.language, state.panes
  if not language then
    return
  end
  btv
    .async(function()
      local out = {}
      for i = 1, 3 do
        local text, at = version_of(panes[PANE_NAMES[i]])
        out[i] = { block = {} }
        if #text <= M.max_colored_bytes then
          local spans = btv.await(btv.treesitter.highlight(language, text))
          for _, span in ipairs(spans) do
            local row = at[span.line + 1]
            if row and span.col_end > span.col_start then
              table.insert(out[i], { row, span.col_start, span.col_end, span.group })
            end
          end
          -- A fence's background is a line background, as a buffer paints it.
          for _, l in ipairs(spans.line_bg or {}) do
            local row = at[l + 1]
            if row then
              out[i].block[row] = true
            end
          end
        end
      end
      if generation ~= state.generation then
        return
      end
      state.syntax = out
      paint_syntax()
    end)()
    :catch(function(e)
      local msg = type(e) == "table" and (e.message or e.code) or tostring(e)
      btv.notify(PREFIX .. "colouring the conflict: " .. msg, btv.log.levels.WARN)
    end)
end

local function forget()
  pane_sync:stop()
  if state.follow then
    btv.off(state.follow)
    state.follow = nil
  end
  if state.reread then
    state.reread:cancel()
    state.reread = nil
  end
  state.tick = nil
  if state.moved then
    btv.autocmd.del(state.moved)
    state.moved = nil
  end
  if state.gone then
    btv.autocmd.del(state.gone)
    state.gone = nil
  end
  state.views, state.panes, state.segments = {}, nil, nil
  state.buf, state.file, state.expected, state.syntax = nil, nil, nil, nil
  state.choices, state.active, state.shown, state.order = {}, false, false, {}
  state.set_up = false
end

-- Three panes are one thing: closing one closes them all.
local function closed()
  if #state.views == 0 then
    return
  end
  local views = state.views
  state.generation = state.generation + 1
  forget()
  -- Each view, mounted yet or not: one closed before its window came would be left
  -- open, a tab of panes nothing owns.
  for _, view in ipairs(views) do
    view:on_close(function() end)
    view:close()
  end
end

local function make_view(name)
  local view = btv.view.create({ name = name })
  view:on_close(closed)
  return view
end

local keys_for -- installs the pane keys on a buffer; defined below

-- Ours and theirs side by side over the result, in a new tab. New windows open left of
-- and above the current one, so the result takes the tab's window and the rest split
-- from it.
local function ensure_views(labels)
  if #state.views > 0 then
    return
  end
  local name = btv.utils.basename(state.file)
  local result = make_view(name .. " (result)")
  result:mount({ tab = true })
  local theirs = make_view(name .. " (theirs" .. labels.theirs .. ")")
  theirs:mount({ split = "split" })
  local mine = make_view(name .. " (ours" .. labels.ours .. ")")
  mine:mount({ split = "vsplit" })
  state.views = { mine, theirs, result }
  pane_sync:start()
end

-- " <label>" from the first conflict's markers, or "".
local function labels_of(segments)
  local first = model.conflicts(segments)[1] or {}
  local function label(l)
    return (l and l ~= "") and (": " .. l) or ""
  end
  return { ours = label(first.ours_label), theirs = label(first.theirs_label) }
end

-- Lays the panes out. Until their windows are set up (a tab that has just opened), it
-- waits for the windows; after that only for the buffers, since the panes may be in a
-- tab not on screen (the file edited from its own tab).
local function render(row)
  local generation = state.generation
  state.shown = false
  state.panes = model.panes(state.segments, state.choices)
  local panes = state.panes
  ensure_views(labels_of(state.segments))
  local views = { table.unpack(state.views) }
  for i, view in ipairs(views) do
    view:set_lines(pane_text(panes[PANE_NAMES[i]]))
  end
  local width = #tostring(#panes.result)
  return btv
    .wait_for(function()
      -- Superseded (closed, or opened again): nothing to wait for.
      if generation ~= state.generation or state.panes ~= panes then
        return true
      end
      for _, view in ipairs(views) do
        if not view:bufnr() or (not state.set_up and not view:winid()) then
          return false
        end
      end
      return true
    end, { tries = 400, interval = 5, message = PREFIX .. "the conflict view never mounted" })
    :next(function()
      if generation ~= state.generation or state.panes ~= panes then
        return
      end
      for i, view in ipairs(views) do
        local win, buf = view:winid(), view:bufnr()
        view:set_decor(ns, pane_marks(panes[PANE_NAMES[i]], width))
        if not state.set_up then
          btv.wo[win].wrap = false
          btv.wo[win].number = false
          btv.wo[win].relativenumber = false
          -- Always there, so the panes don't shift as a choice takes the last sign away.
          btv.wo[win].signcolumn = "yes"
          -- Set by hand in the sync: smooth scrolling would have the panes apart.
          btv.wo[win].scrollanim = false
          keys_for(buf)
          btv.contextmenu.set(
            buf,
            { "bemtvi-git-conflict", table.unpack(btv.contextmenu.default_readonly) }
          )
        end
      end
      state.set_up = true
      paint_syntax()
      if row then
        row = math.min(row, #panes.result)
        for _, view in ipairs(views) do
          if view:winid() then
            btv.win.set_cursor(view:winid(), row, 0)
          end
        end
      end
      follow_cursor(row, true)
      state.shown = true
    end)
end

-- The buffer's lines.
local function buffer_lines()
  return btv.buf.lines(state.buf, 0, -1, false)
end

local function same(a, b)
  if #a ~= #b then
    return false
  end
  for i = 1, #a do
    if a[i] ~= b[i] then
      return false
    end
  end
  return true
end

-- Read the conflicts from the buffer again when it holds something other than what
-- this view last wrote (an edit made in the buffer itself). Returns whether it did.
local function reread_if_edited()
  state.tick = btv.buf.changedtick(state.buf)
  local lines = buffer_lines()
  if same(lines, state.expected) then
    return false
  end
  local ok, segments = pcall(model.parse, lines)
  if not ok then
    btv.notify(tostring(segments), btv.log.levels.ERROR)
    return true
  end
  state.segments, state.choices, state.expected = segments, {}, lines
  state.order = {}
  state.generation = state.generation + 1
  state.syntax = nil
  btv.notify(PREFIX .. "the file changed; its conflicts were read again", btv.log.levels.INFO)
  local win = btv.win.current()
  render(ours(win) and cursor_row(win) or nil):catch(function(e)
    btv.notify(type(e) == "table" and (e.message or e.code) or tostring(e), btv.log.levels.ERROR)
  end)
  colour()
  return true
end

-- How many conflicts are still open.
local function open_count()
  local n = 0
  for i = 1, #model.conflicts(state.segments) do
    if not state.choices[i] then
      n = n + 1
    end
  end
  return n
end

-- Drop conflict `index` from the order of choices.
local function forget_choice(index)
  for k = #state.order, 1, -1 do
    if state.order[k] == index then
      table.remove(state.order, k)
    end
  end
end

-- `choose(name)`: resolve the conflict under the cursor with `"ours"`, `"theirs"`,
-- `"both"` or `"both_theirs_first"`, or `"undo"` a choice. The buffer's block is
-- replaced, and the panes follow. A resolved conflict can only be undone, and an open
-- one only chosen. `"undo"` (`u`) undoes the conflict under the cursor when it is
-- resolved, and otherwise the last choice made, moving the cursor to it.
function M.choose(name)
  if not state.segments then
    fail("no conflict view open")
  end
  if reread_if_edited() then
    return
  end
  local win = btv.win.current()
  local row = cursor_row(win)
  local region, index = region_at(row)
  if name == "undo" and not (region and region.resolved) then
    index = state.order[#state.order]
    if not index then
      btv.echo("no choice to undo")
      return
    end
    region = state.panes.regions[index]
  end
  if not region then
    btv.echo("no conflict here")
    return
  end
  if name ~= "undo" and region.resolved then
    btv.echo("this conflict is resolved: u undoes it first")
    return
  end
  if name ~= "undo" and not model.CHOICES[name] then
    fail("unknown choice: " .. tostring(name))
  end
  local first, count = model.span(state.segments, state.choices, index)
  local c = model.conflicts(state.segments)[index]
  local lines = name ~= "undo" and model.CHOICES[name](c) or c.raw
  -- The edit first: a buffer that refuses it (no longer modifiable) raises here, and the
  -- view's state stays the buffer's.
  btv.buf.set_lines(state.buf, first - 1, first - 1 + count, false, lines)
  state.choices[index] = name ~= "undo" and name or nil
  forget_choice(index)
  if name ~= "undo" then
    state.order[#state.order + 1] = index
  end
  state.expected = model.result(state.segments, state.choices)
  state.generation = state.generation + 1
  state.syntax = nil
  render(region.first)
  colour()
  local left = open_count()
  if name == "undo" then
    btv.echo(("conflict %d is open again, %d open"):format(index, left))
  elseif left == 0 then
    btv.echo("all conflicts resolved: :w the file, then git add it")
  else
    btv.echo(("conflict %d resolved, %d open"):format(index, left))
  end
end

-- `go(where)`: the next (`"next"`) or previous (`"prev"`) conflict still open, at the
-- top of the pane. Past either end it stays, and says so.
function M.go(where)
  if where ~= "next" and where ~= "prev" then
    fail("can't go to: " .. tostring(where))
  end
  local win = btv.win.current()
  if not ours(win) then
    fail("not in a conflict view")
  end
  local at = cursor_row(win)
  local target
  for _, region in ipairs(state.panes.regions) do
    if not region.resolved then
      if where == "next" and region.first > at then
        target = target or region.first
      elseif where == "prev" and region.last < at then
        target = region.first
      end
    end
  end
  if not target then
    btv.echo(open_count() == 0 and "no open conflicts" or ("no " .. where .. " open conflict"))
    return
  end
  -- The cursor first, as a cursor out of its view scrolls the view back to it.
  btv.win.set_cursor(win, target, 0)
  btv.win.set_topline(win, target)
  follow_cursor(target)
end

-- `jump()`: close the view and put the cursor in the file on the result's line here.
function M.jump()
  if not state.panes then
    fail("no conflict view open")
  end
  local row = cursor_row(btv.win.current())
  local result = state.panes.result
  local line = 1
  for r = row, 1, -1 do
    if result[r].number then
      line = result[r].number
      break
    end
  end
  local buf = state.buf
  M.close()
  btv.cmd("buffer " .. buf)
  -- The tab closing moves the focus on a later tick: place the cursor once it has.
  return btv
    .wait_for(function()
      return btv.buf.current() == buf
    end, { tries = 400, interval = 5, message = PREFIX .. "the file never showed" })
    :next(function()
      btv.win.set_cursor(btv.win.current(), line, 0)
    end)
end

-- `open(buf)` -> promise: show the conflicts of buffer `buf` (default: the current one),
-- in a new tab, at its first conflict. A buffer with no conflict markers says so.
function M.open(buf)
  if buf == nil or buf == 0 then
    buf = btv.buf.current()
  end
  if not btv.buf.is_valid(buf) then
    error(PREFIX .. "no such buffer: " .. tostring(buf), 2)
  end
  return btv.async(function()
    local lines = btv.buf.lines(buf, 0, -1, false)
    local segments = model.parse(lines)
    if #model.conflicts(segments) == 0 then
      local name = btv.buf.name(buf)
      fail("no conflict markers in " .. (name ~= "" and name or "this buffer"))
    end
    if not btv.bo[buf].modifiable then
      fail("can't resolve conflicts in a buffer that isn't modifiable")
    end
    closed()
    state.generation = state.generation + 1
    state.buf, state.file = buf, btv.buf.name(buf) or ""
    state.segments, state.choices, state.expected = segments, {}, lines
    state.language = btv.filetype.match(state.file)
    state.syntax = nil
    if not state.moved then
      -- A modeless session rests in Insert, which has an event of its own.
      state.moved = btv.autocmd.create({ "CursorMoved", "CursorMovedI" }, {
        callback = function()
          follow_cursor()
        end,
      })
    end
    -- The buffer gone: there is nothing left to resolve. (A global handler, so `forget`
    -- can drop it whether or not the buffer's own autocmds went with it.)
    state.gone = btv.on("BufDelete", {}, function(a)
      if a.buf == buf and state.buf == buf then
        btv.on_next_tick(function()
          if state.buf == buf then
            closed()
            btv.notify(
              PREFIX .. "the conflicted buffer was closed, and the conflict view with it",
              btv.log.levels.WARN
            )
          end
        end)
      end
    end)
    -- An edit made in the buffer itself: read the conflicts again once the edits
    -- settle, and not at all when the buffer is as last compared.
    local reread = btv.utils.debounce(function()
      if state.buf == buf and btv.buf.changedtick(buf) ~= state.tick then
        reread_if_edited()
      end
    end, M.REREAD_MS)
    state.reread = reread
    state.tick = btv.buf.changedtick(buf)
    state.follow = btv.on({ "TextChanged", "TextChangedI" }, { buffer = buf }, function()
      reread()
    end)
    local first = model.panes(segments, {}).regions[1].first
    btv.await(render(first))
    colour()
  end)()
end

-- `close()`: take the conflict view off the screen. The buffer keeps what was chosen.
function M.close()
  closed()
end

-- What the view shows, for the specs: `{ panes = { ours, theirs, result }, regions,
-- choices, shown }` (each pane its rows' text), or nil.
function M.state()
  if not state.panes then
    return nil
  end
  return {
    panes = {
      pane_text(state.panes.ours),
      pane_text(state.panes.theirs),
      pane_text(state.panes.result),
    },
    regions = state.panes.regions,
    choices = btv.tbl.extend("force", {}, state.choices),
    shown = state.shown,
    buf = state.buf,
  }
end

-- The panes' views (ours, theirs, result), for the specs.
function M._views()
  return state.views
end

local KEYS = {
  {
    "]c",
    "next open conflict",
    function()
      M.go("next")
    end,
  },
  {
    "[c",
    "previous open conflict",
    function()
      M.go("prev")
    end,
  },
  { "<CR>", "close and go to this line in the file", M.jump },
  { "q", "close the conflict view", M.close },
}

keys_for = function(buf)
  for _, mode in ipairs({ "n", "helix", "modeless" }) do
    for _, choice in ipairs(CHOICES) do
      btv.keymap.set(mode, choice.key, function()
        M.choose(choice.name)
      end, { buffer = buf, desc = "git conflict: " .. choice.label:lower() })
    end
    for _, k in ipairs(KEYS) do
      btv.keymap.set(mode, k[1], k[3], { buffer = buf, desc = "git conflict: " .. k[2] })
    end
  end
end

-- The choices in the right-click menu, greyed out where they don't apply.
btv.contextmenu.groups["bemtvi-git-conflict"] = {
  when = function()
    return state.panes ~= nil and ours(btv.win.current())
  end,
  items = function()
    local out = {}
    for _, choice in ipairs(CHOICES) do
      out[#out + 1] = {
        label = choice.label,
        detail = choice.key,
        enabled = function()
          local region = region_at(btv.line("."))
          return region ~= nil and (choice.name == "undo") == region.resolved
        end,
        action = function()
          M.choose(choice.name)
        end,
      }
    end
    return out
  end,
}

return M
