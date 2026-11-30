-- bemtvi-git.split — a side-by-side diff while editing: the buffer stays where it is,
-- editable, and the file at the diff base opens on its right, read-only and lined up row
-- for row with it, following the edits as you type.
--
-- The lines are the diff view's (`diff.model`): `btv.git.diff_file` on the buffer and
-- the base's text, laid out side by side with every line shown. Where the buffer has
-- lines the base doesn't, the base gets filler rows; where the base has lines the buffer
-- doesn't, the buffer gets `virt_lines` fillers, as extmarks that never touch its text.
-- The panes stay together by the line: a buffer line maps to the base row showing it,
-- and back.

local model = require("bemtvi-git.diff.model")
local status = require("bemtvi-git.status")

local M = {}

M.filler = "╌"

-- How long a burst of edits settles before the base follows.
M.REFRESH_MS = 150

local PREFIX = "bemtvi-git: "

local ns_buf = btv.ns.create("bemtvi-git-split")

-- The decor provider that paints the base's rows on screen.
local PROVIDER = "bemtvi-git.split"

-- The layers' priorities, as the diff view's.
local PRIORITY = { syntax = 150, tint = 160, changed_text = 200 }

-- How wide a `virt_lines` filler is drawn: past any window's edge, which clips it.
local FILL_CELLS = 400

local state = {
  buf = nil,
  left = nil,
  view = nil,
  -- The rows, as `model.side_by_side` lays them: `old` is the base view's, `new` the
  -- buffer's, row for row.
  old = nil,
  new = nil,
  -- buffer line (1-based) -> its row, and the rows' buffer lines.
  row_of_line = {},
  generation = 0,
  syncing = false,
  echoes = {},
  autocmds = {},
  refresh = nil,
  -- The left window's options before the split, to give back.
  saved = nil,
  ready = false,
  -- The base's line-number column width.
  width = 1,
  -- The base's colours: `{ language, text, by_line = { [old line] = spans }, bg = {
  -- [old line] = true } }`, kept while the base's text stays the same.
  syntax = nil,
}

local function fail(msg)
  error(PREFIX .. msg, 0)
end

local function pad(n, width)
  return string.format("%" .. width .. "s ", n > 0 and n or "")
end

-- The base's text, the buffer's lines and git's hunks between them, as rows.
local gather = btv.async(function(buf)
  local file = btv.buf.name(buf)
  if not file or file == "" then
    fail("this buffer has no file to compare")
  end
  if btv.bo[buf].buftype ~= "" then
    fail("this is not a file buffer")
  end
  if btv.bo[buf].fileformat == "mac" then
    fail("can't compare " .. file .. ": its line endings are mac (CR), which git doesn't split")
  end
  local base = status.base()
  -- Read in the same tick the diff is asked for, so both see the same text.
  local new = btv.buf.lines(buf, 0, -1, false)
  local hunks =
    btv.git.diff_file(file, file, { rev = base.rev, merge_base = base.merge_base, buf = buf })
  local ok, diff = pcall(btv.await, hunks)
  if not ok then
    fail(type(diff) == "table" and (diff.message or diff.code) or tostring(diff))
  end
  local old_ok, old_text =
    pcall(btv.await, btv.git.show(file, base.rev, { merge_base = base.merge_base }))
  if not old_ok then
    if not (type(old_text) == "table" and old_text.code == "ENOENT") then
      fail(type(old_text) == "table" and (old_text.message or old_text.code) or tostring(old_text))
    end
    old_text = ""
  end
  local old = model.lines_of(old_text)
  local panes = model.side_by_side(model.build(old, new, diff.hunks))
  return {
    old = panes[1],
    new = panes[2],
    old_text = table.concat(old, "\n"),
    title = btv.utils.basename(file) .. " @ " .. status.describe(base),
  }
end)

-- The base view's rows: its lines, fillers opposite the buffer's added lines.
local function view_text(rows)
  local out = {}
  for i, row in ipairs(rows) do
    out[i] = row.filler and "" or row.text
  end
  return out
end

-- The width of the base's line numbers.
local function number_width(rows)
  local width = 1
  for _, row in ipairs(rows) do
    width = math.max(width, #tostring(row.old or 0))
  end
  return width
end

-- The marks of a base row (`line` 0-based): its number, a filler's fill, a removed
-- line's tint, sign and changed characters, and its colours.
local function row_marks(out, row, line)
  if row.filler then
    out[#out + 1] = {
      line,
      0,
      line_fill = { text = M.filler, hl_group = "NonText" },
      priority = PRIORITY.tint,
    }
    return
  end
  out[#out + 1] = { line, 0, gutter_text = { { pad(row.old, state.width), "LineNr" } } }
  if row.kind == "deleted" then
    out[#out + 1] = { line, 0, line_hl_group = "GitDiffDelete", priority = PRIORITY.tint }
    out[#out + 1] =
      { line, 0, sign_text = "-", sign_hl_group = "GitChangesDeleteSign", priority = PRIORITY.tint }
    for _, span in ipairs(row.spans or {}) do
      out[#out + 1] = {
        line,
        span[1],
        end_row = line,
        end_col = span[2],
        hl_group = "GitDiffDeleteText",
        priority = PRIORITY.changed_text,
      }
    end
  end
  local syntax = state.syntax
  if syntax and row.old and row.old > 0 then
    -- A fence's background is a line background, as the buffer beside it paints it.
    if syntax.bg[row.old] then
      out[#out + 1] = { line, 0, line_hl_group = "@markup.raw.block", priority = PRIORITY.syntax }
    end
    for _, span in ipairs(syntax.by_line[row.old] or {}) do
      out[#out + 1] = {
        line,
        span[1],
        end_row = line,
        end_col = span[2],
        hl_group = span[3],
        priority = PRIORITY.syntax,
      }
    end
  end
end

-- The base's rows `top`..`bot` (0-based), as the provider publishes them. The base
-- shows every line of the file, so marks set on every row would cost a big file a
-- mark per line on each settled edit; the rows on screen cost a screenful.
local function paint(ctx, publish)
  local rows = state.old
  if not rows or not state.view or ctx.buf ~= state.view:bufnr() then
    publish({})
    return
  end
  local out = {}
  for i = ctx.top + 1, math.min(ctx.bot + 1, #rows) do
    row_marks(out, rows[i], i - 1)
  end
  publish(out)
end

-- Paint buffer `buf` (the base's), or nothing.
local function provide(buf)
  btv.decor.provider({ name = PROVIDER, bufs = { buf = buf and { buf } or {} }, on_range = paint })
end

-- Repaint the base's rows on screen.
local function repaint()
  local buf = state.view and state.view:bufnr()
  if buf then
    btv.decor.invalidate({ buf = buf })
  end
end

-- The buffer's extmarks: fillers where the base has lines it doesn't, and the changed
-- characters of its paired lines. Replaced wholesale on every refresh.
local function paint_buffer(buf, rows)
  btv.buf.clear_namespace(buf, ns_buf, 0, -1)
  local fill = { { { string.rep(M.filler, FILL_CELLS), "NonText" } } }
  local function fillers(n)
    local out = {}
    for i = 1, n do
      out[i] = fill[1]
    end
    return out
  end
  local run, last_line = 0, nil
  for _, row in ipairs(rows) do
    if row.filler then
      run = run + 1
    else
      if run > 0 then
        -- Above the line that follows them.
        btv.buf.set_extmark(buf, ns_buf, row.new - 1, 0, {
          virt_lines = fillers(run),
          virt_lines_above = true,
        })
        run = 0
      end
      last_line = row.new
      for _, span in ipairs(row.spans or {}) do
        btv.buf.set_extmark(buf, ns_buf, row.new - 1, span[1], {
          end_row = row.new - 1,
          end_col = span[2],
          hl_group = "GitDiffAddText",
          priority = PRIORITY.changed_text,
        })
      end
    end
  end
  if run > 0 then
    -- At the end of the file: below its last line (or above the first of an empty one).
    if last_line then
      btv.buf.set_extmark(buf, ns_buf, last_line - 1, 0, { virt_lines = fillers(run) })
    else
      btv.buf.set_extmark(buf, ns_buf, 0, 0, { virt_lines = fillers(run), virt_lines_above = true })
    end
  end
end

-- The base's colours, from its grammar, by its line. Parsed once per text of the base:
-- an edit to the buffer leaves the base as it was, and parsing it again (on the editor
-- tick) on every settled edit would cost a big file a hitch each time.
local function colour(text, language)
  if not language or #text > 1024 * 1024 then
    state.syntax = nil
    return
  end
  local had = state.syntax
  if had and had.language == language and had.text == text then
    return
  end
  local syntax = { language = language, text = text, by_line = {}, bg = {} }
  state.syntax = syntax
  btv.treesitter
    .highlight(language, text)
    :next(function(spans)
      if state.syntax ~= syntax then
        return
      end
      for _, span in ipairs(spans) do
        if span.col_end > span.col_start then
          local line = span.line + 1
          syntax.by_line[line] = syntax.by_line[line] or {}
          table.insert(syntax.by_line[line], { span.col_start, span.col_end, "@" .. span.group })
        end
      end
      for _, l in ipairs(spans.line_bg or {}) do
        syntax.bg[l + 1] = true
      end
      repaint()
    end)
    :catch(function(e)
      btv.notify(PREFIX .. "colouring the base: " .. tostring(e), btv.log.levels.WARN)
    end)
end

-- ----- keeping the panes together ---------------------------------------------------

-- The base row showing buffer line `line`, or the nearest one before it.
local function row_of(line)
  for l = line, 1, -1 do
    local r = state.row_of_line[l]
    if r then
      return r
    end
  end
  return 1
end

-- The buffer line at base row `row`: its own, or the first after it, or the last before.
local function line_of(row)
  local rows = state.new
  for r = row, #rows do
    if rows[r].new and rows[r].new > 0 then
      return rows[r].new
    end
  end
  for r = row - 1, 1, -1 do
    if rows[r].new and rows[r].new > 0 then
      return rows[r].new
    end
  end
  return 1
end

-- The base row that lines up with buffer line `line` at the top of a window: the core
-- draws a line's `virt_lines` fillers above it when it is the top line, so the base starts
-- at the first row of the filler run before the line's own row.
local function top_row_of(line)
  local r = row_of(line)
  while r > 1 and state.new[r - 1].filler do
    r = r - 1
  end
  return r
end

-- Where both panes rest when the base is scrolled to row `row`, coming from `prev`: the
-- buffer's top line and the base's top row. A base row inside a run of fillers has no
-- buffer top line to match (the buffer shows the whole run or none of it), so scrolling
-- down skips past the run and scrolling up lands on its start.
local function rest_for(row, prev)
  local line = line_of(row)
  local start = top_row_of(line)
  if row == start then
    return line, start
  end
  if row > start and row <= row_of(line) and row > (prev or 0) then
    local next_line = math.min(line + 1, btv.buf.line_count(state.buf))
    return next_line, top_row_of(next_line)
  end
  return line, start
end

local function view_win()
  return state.view and state.view:winid()
end

local function guarded(body)
  state.syncing = true
  local ok, err = pcall(body)
  state.syncing = false
  if not ok then
    btv.notify(PREFIX .. tostring(err), btv.log.levels.ERROR)
  end
end

-- Move `win`'s view to `top` (and leftcol), remembering it so its echo is dropped.
local function scroll_to(win, top, leftcol)
  local at = btv.win.call(win, btv.win.saveview)
  if at.topline ~= top or at.leftcol ~= leftcol then
    state.echoes[win] = { topline = top, leftcol = leftcol }
    btv.win.set_topline(win, top)
    btv.win.set_leftcol(win, leftcol)
  end
end

local function on_scrolled(args)
  local win = tonumber(args.match)
  local right = view_win()
  if state.syncing or not state.ready or not right or (win ~= state.left and win ~= right) then
    return
  end
  guarded(function()
    local from = btv.win.call(win, btv.win.saveview)
    local echo = state.echoes[win]
    if echo then
      state.echoes[win] = nil
      if echo.topline == from.topline and echo.leftcol == from.leftcol then
        return
      end
    end
    if win == state.left then
      scroll_to(right, top_row_of(from.topline), from.leftcol)
      state.right_top = top_row_of(from.topline)
    else
      local line, row = rest_for(from.topline, state.right_top)
      scroll_to(state.left, line, from.leftcol)
      if row ~= from.topline then
        scroll_to(right, row, from.leftcol)
      end
      state.right_top = row
    end
  end)
end

local function on_moved()
  local win = btv.win.current()
  local right = view_win()
  if state.syncing or not state.ready or not right or (win ~= state.left and win ~= right) then
    return
  end
  guarded(function()
    local at = btv.win.call(win, btv.win.saveview)
    if win == state.left then
      local row = row_of(at.lnum)
      local there = btv.win.call(right, btv.win.saveview)
      if there.lnum ~= row then
        btv.win.set_cursor(right, row, 0)
      end
    else
      local line = line_of(at.lnum)
      local there = btv.win.call(state.left, btv.win.saveview)
      if there.lnum ~= line then
        btv.win.set_cursor(state.left, line, at.col)
      end
    end
  end)
end

-- ----- lifecycle --------------------------------------------------------------------

local function render(got)
  state.old, state.new = got.old, got.new
  state.row_of_line = {}
  for i, row in ipairs(got.new) do
    if row.new and row.new > 0 then
      state.row_of_line[row.new] = i
    end
  end
  state.view:set_lines(view_text(got.old))
  local generation = state.generation
  return btv
    .wait_for(function()
      return state.view and state.view:bufnr() and state.view:winid()
    end, { tries = 400, interval = 5, message = PREFIX .. "the base never showed" })
    :next(function()
      if generation ~= state.generation then
        return
      end
      state.width = number_width(got.old)
      provide(state.view:bufnr())
      repaint()
      paint_buffer(state.buf, got.new)
      colour(got.old_text, btv.filetype.match(btv.buf.name(state.buf)))
      -- Line the base up with where the buffer is.
      local at = btv.win.call(state.left, btv.win.saveview)
      guarded(function()
        scroll_to(state.view:winid(), top_row_of(at.topline), at.leftcol)
        state.right_top = top_row_of(at.topline)
        btv.win.set_cursor(state.view:winid(), row_of(at.lnum), 0)
      end)
      state.ready = true
    end)
end

local function stop_autocmds()
  for _, id in ipairs(state.autocmds) do
    btv.autocmd.del(id)
  end
  state.autocmds = {}
  if state.refresh then
    state.refresh:cancel()
    state.refresh = nil
  end
end

-- `close()`: take the base away and give the buffer and its window back as they were.
function M.close()
  if not state.buf then
    return
  end
  state.generation = state.generation + 1
  stop_autocmds()
  local buf, left, view, saved = state.buf, state.left, state.view, state.saved
  state.buf, state.left, state.view, state.saved = nil, nil, nil, nil
  state.old, state.new, state.row_of_line, state.ready = nil, nil, {}, false
  state.syntax = nil
  provide(nil)
  if btv.buf.is_valid(buf) then
    btv.buf.clear_namespace(buf, ns_buf, 0, -1)
  end
  if saved and btv.win.is_valid(left) then
    for k, v in pairs(saved) do
      btv.wo[left][k] = v
    end
  end
  if view then
    view:on_close(function() end)
    if view:winid() then
      view:close()
    end
  end
end

-- `refresh()` -> promise: read the base and the buffer again, both sides following.
function M.refresh()
  if not state.buf then
    return btv.promise.resolve()
  end
  local generation = state.generation
  local buf = state.buf
  -- Only the newest refresh shows: an older one that resolves first would show text the
  -- buffer no longer has, and bump the generation the newer one checks.
  state.asked = (state.asked or 0) + 1
  local asked = state.asked
  return btv
    .async(function()
      local got = btv.await(gather(buf))
      if generation ~= state.generation or asked ~= state.asked then
        return
      end
      state.generation = state.generation + 1
      btv.await(render(got))
    end)()
    :catch(function(e)
      btv.notify(tostring(e), btv.log.levels.ERROR)
    end)
end

-- `open(buf)` -> promise: split the window showing buffer `buf` (default: the current
-- one) with the file at the diff base on its right. The buffer keeps the focus.
function M.open(buf)
  if buf == nil or buf == 0 then
    buf = btv.buf.current()
  end
  local left = btv.win.current()
  if btv.win.buf(left) ~= buf then
    error(PREFIX .. "split.open: the buffer must be in the current window", 2)
  end
  -- Only the newest open shows, whichever reads its base first.
  state.opening = (state.opening or 0) + 1
  local opening = state.opening
  return btv.async(function()
    local got = btv.await(gather(buf))
    if opening ~= state.opening then
      return
    end
    -- The window it was asked in, though the focus may have moved while the base was
    -- read: the base opens beside the buffer, not beside whatever has the focus now.
    if not btv.win.is_valid(left) or btv.win.buf(left) ~= buf then
      fail("the buffer's window closed or shows another buffer now")
    end
    M.close()
    state.generation = state.generation + 1
    if btv.win.current() ~= left then
      btv.win.set_current(left)
      local message = PREFIX .. "the buffer's window never took the focus"
      btv.await(btv.wait_for(function()
        return btv.win.current() == left
      end, { tries = 400, interval = 5, message = message }))
    end
    state.buf, state.left = buf, left
    -- Wrapped or sliding lines would undo the alignment; the window gets its own back.
    state.saved = { wrap = btv.wo[left].wrap, scrollanim = btv.wo[left].scrollanim }
    btv.wo[left].wrap = false
    btv.wo[left].scrollanim = false
    local view = btv.view.create({ name = got.title })
    view:on_close(M.close)
    state.view = view
    view:set_lines(view_text(got.old))
    view:mount({ split = "right" })
    btv.await(btv.wait_for(function()
      return view:bufnr() and view:winid()
    end, { tries = 400, interval = 5, message = PREFIX .. "the base never showed" }))
    local right = view:winid()
    btv.wo[right].wrap = false
    btv.wo[right].scrollanim = false
    btv.wo[right].number = false
    btv.wo[right].relativenumber = false
    btv.wo[right].signcolumn = "yes"
    for _, mode in ipairs({ "n", "helix", "modeless" }) do
      btv.keymap.set(mode, "q", M.close, { buffer = view:bufnr(), desc = "git diff split: close" })
    end
    btv.win.set_current(left)
    state.autocmds[#state.autocmds + 1] =
      btv.autocmd.create("WinScrolled", { callback = on_scrolled })
    state.autocmds[#state.autocmds + 1] = btv.autocmd.create(
      { "CursorMoved", "CursorMovedI" },
      { callback = on_moved }
    )
    state.refresh = btv.utils.debounce(function()
      M.refresh()
    end, M.REFRESH_MS)
    state.autocmds[#state.autocmds + 1] = btv.autocmd.create(
      { "TextChanged", "TextChangedI", "BufWritePost" },
      {
        buffer = buf,
        callback = function()
          if state.refresh then
            state.refresh()
          end
        end,
      }
    )
    -- The buffer going (wiped or deleted from another window, the base pane say, where
    -- no `BufEnter` in its window says so) ends the split.
    state.autocmds[#state.autocmds + 1] = btv.autocmd.create({ "BufDelete", "BufWipeout" }, {
      buffer = buf,
      callback = function()
        btv.on_next_tick(function()
          if state.buf == buf then
            M.close()
          end
        end)
      end,
    })
    -- The buffer's window closing, or another buffer in it, ends the split.
    state.autocmds[#state.autocmds + 1] = btv.autocmd.create("WinClosed", {
      callback = function(args)
        if tonumber(args.match) == state.left then
          btv.on_next_tick(M.close)
        end
      end,
    })
    state.autocmds[#state.autocmds + 1] = btv.autocmd.create("BufEnter", {
      callback = function()
        if
          state.left
          and btv.win.current() == state.left
          and btv.win.buf(state.left) ~= state.buf
        then
          btv.on_next_tick(M.close)
        end
      end,
    })
    btv.await(render(got))
  end)()
end

-- `toggle()` -> promise: `:GitDiffSplit` — open the split on the current buffer, or close
-- it when it is open.
function M.toggle()
  if state.buf then
    M.close()
    return btv.promise.resolve()
  end
  return M.open()
end

-- The diff base options changed: an open split follows.
function M.base_changed()
  if state.buf then
    M.refresh()
  end
end

-- What the split shows, for the specs: `{ buf, left, view, base, rows }` (`base` the
-- right pane's rows' text), or nil before it is up.
function M.state()
  if not state.ready then
    return nil
  end
  return {
    buf = state.buf,
    left = state.left,
    view = state.view,
    base = view_text(state.old),
    rows = #state.old,
  }
end

return M
