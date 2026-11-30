-- bemtvi-git.blame — a file as a revision has it, with each run of lines from one commit
-- headed by its hash, author and date in the gutter. Ported from the SourceGit code
-- view's blame; the history comes from `btv.git.blame` here.
--
-- It is the file's real text in a view with the file's filetype, so the editor colours
-- it by itself. Moving onto a line lights up the rest of its commit and says the
-- commit's summary; `<CR>` shows what that commit changed in the file, and `gb` blames
-- the file as it was just before that commit.

local model = require("bemtvi-git.diff.model")

local M = {}

-- How wide an author's name gets, so one long name doesn't take the width of the text.
M.max_author_cells = 20

local PREFIX = "bemtvi-git: "

local ns = btv.ns.create("bemtvi-git-blame")

local state = {
  view = nil,
  -- What's shown: { file, rev, root, lines = { { sha, file, first } }, commits }.
  shown = nil,
  generation = 0,
  -- The newest `open` asked for: an older one answering later is dropped.
  request = 0,
  active = nil,
  moved = nil,
  ready = false,
}

local function fail(msg)
  error(PREFIX .. msg, 0)
end

-- A rejection's text: `btv.git` and `btv.wait_for` reject with a `{ message }` table.
local function said(e)
  return type(e) == "table" and (e.message or e.code) or tostring(e)
end

-- A control character in a name has no width to measure.
local function clean(author)
  return (author:gsub("%c", " "))
end

-- `name` in exactly `cells` screen cells: cut with an ellipsis, or padded. Measured in
-- cells, so a wide name still lines up the dates after it.
local function fit(name, cells)
  local width = btv.str.displaywidth(name)
  if width <= cells then
    return name .. string.rep(" ", cells - width)
  end
  local out, used = {}, 0
  for _, char in utf8.codes(name) do
    local text = utf8.char(char)
    local w = btv.str.displaywidth(text)
    if used + w > cells - 1 then
      break
    end
    out[#out + 1] = text
    used = used + w
  end
  return table.concat(out) .. "…" .. string.rep(" ", cells - 1 - used)
end

local function date(time)
  return os.date("%Y-%m-%d", time)
end

-- The heading on the first line of each run of a commit's lines.
local function gutter_marks(shown)
  local cells = 1
  for _, line in ipairs(shown.lines) do
    if line.first then
      cells = math.max(cells, btv.str.displaywidth(clean(shown.commits[line.sha].author)))
    end
  end
  cells = math.min(cells, M.max_author_cells)
  local out = {}
  for i, line in ipairs(shown.lines) do
    if line.first then
      local c = shown.commits[line.sha]
      out[#out + 1] = {
        line = i - 1,
        col = 0,
        gutter_text = {
          { line.sha:sub(1, 8) .. " ", "GitBlameHash" },
          { fit(clean(c.author), cells) .. " ", "GitBlameAuthor" },
          { date(c.time) .. " ", "GitBlameDate" },
        },
      }
    end
  end
  return out
end

local function ours(win)
  return state.view ~= nil and state.view:winid() == win
end

local function line_at(row)
  return state.shown and state.shown.lines[row]
end

-- Lights up the commit under the cursor and says its summary, only as it changes. The
-- lines are lit by the provider below, on screen only: a commit can have every line of
-- a big file.
local function follow_cursor()
  local win = btv.win.current()
  if not ours(win) or not state.ready then
    return
  end
  local line = line_at(btv.win.call(win, btv.win.saveview).lnum)
  if not line or line.sha == state.active then
    return
  end
  state.active = line.sha
  btv.decor.invalidate({ buf = state.view:bufnr() })
  local c = state.shown.commits[line.sha]
  btv.echo(("%s %s, %s: %s"):format(line.sha:sub(1, 8), clean(c.author), date(c.time), c.summary))
end

-- Lights up the visible lines of the active commit in the blame's buffer `buf`.
local function light(buf)
  btv.decor.provider({
    name = "bemtvi-git.blame",
    bufs = { buf = buf },
    on_range = function(ctx, publish)
      local marks = {}
      local shown, active = state.shown, state.active
      if shown and active and state.view and state.view:bufnr() == ctx.buf then
        for row = ctx.top, ctx.bot do
          local line = shown.lines[row + 1]
          if line and line.sha == active then
            marks[#marks + 1] = { row, 0, line_hl_group = "GitBlameActive", priority = 50 }
          end
        end
      end
      publish(marks)
    end,
  })
end

-- The line under the cursor, or nil (and says so) outside the view.
local function here()
  local win = btv.win.current()
  if not ours(win) then
    fail("not in a blame view")
  end
  return line_at(btv.win.call(win, btv.win.saveview).lnum)
end

-- An absolute path for `rel`, the repo-relative path a commit had the file at.
local function path_of(rel)
  return btv.utils.joinpath(state.shown.root, rel)
end

-- `show_commit()`: the diff of what the commit under the cursor changed in the file,
-- from its first parent (a root commit's from nothing).
function M.show_commit()
  local line = here()
  if not line then
    return
  end
  local c = state.shown.commits[line.sha]
  local spec = { file = path_of(line.file), new_rev = line.sha }
  if #c.parents == 0 then
    spec.rev = false
  else
    spec.rev = c.parents[1]
  end
  return require("bemtvi-git.diff").open(spec):catch(function(e)
    btv.notify(said(e), btv.log.levels.ERROR)
  end)
end

-- `blame_parent()`: blame the file as it was just before the commit under the cursor
-- (at its first parent, under the path it had there). A commit that created the file,
-- or the first commit, has nothing before it, and that is said.
function M.blame_parent()
  local line = here()
  if not line then
    return
  end
  local c = state.shown.commits[line.sha]
  if #c.parents == 0 then
    btv.echo(line.sha:sub(1, 8) .. " is the first commit: there is nothing before it")
    return
  end
  local file = path_of(line.file)
  local parent = c.parents[1]
  return btv
    .async(function()
      -- A commit that created the file has no version of it before.
      local ok, err = pcall(btv.await, btv.git.show(file, parent))
      if not ok then
        if type(err) == "table" and err.code == "ENOENT" then
          btv.echo(
            ("%s was created in %s: there is nothing before it"):format(
              line.file,
              line.sha:sub(1, 8)
            )
          )
          return
        end
        fail(type(err) == "table" and (err.message or err.code) or tostring(err))
      end
      btv.await(M.open({ file = file, rev = parent }))
    end)()
    :catch(function(e)
      btv.notify(said(e), btv.log.levels.ERROR)
    end)
end

local function forget()
  if state.moved then
    btv.autocmd.del(state.moved)
    state.moved = nil
  end
  state.view, state.shown, state.active, state.ready = nil, nil, nil, false
end

-- `close()`: take the blame off the screen.
function M.close()
  state.generation = state.generation + 1
  local view = state.view
  forget()
  if view then
    -- Mounted yet or not: one closed before its window came would stay open.
    view:on_close(function() end)
    view:close()
  end
end

local KEYS = {
  { "<CR>", "show what this line's commit changed", M.show_commit },
  { "gb", "blame the file before this line's commit", M.blame_parent },
  { "q", "close the blame", M.close },
}

-- `open(spec)` -> promise: blame `spec.file` (an absolute path) at `spec.rev` (default
-- `HEAD`) in a new tab, replacing a blame already open.
function M.open(spec)
  if type(spec) ~= "table" or type(spec.file) ~= "string" or spec.file == "" then
    error(PREFIX .. "blame.open needs { file = <path> }", 2)
  end
  local file = btv.utils.normalize(spec.file)
  local rev = spec.rev or "HEAD"
  state.request = state.request + 1
  local request = state.request
  return btv.async(function()
    local ok, blame = pcall(btv.await, btv.git.blame(file, { rev = rev }))
    if request ~= state.request then
      return
    end
    if not ok then
      fail(type(blame) == "table" and (blame.message or blame.code) or tostring(blame))
    end
    local found, repo = pcall(btv.await, btv.git.discover(file))
    if not found then
      fail(type(repo) == "table" and (repo.message or repo.code) or tostring(repo))
    end
    local root = repo.root
    if request ~= state.request then
      return
    end
    local text = model.lines_of(blame.text)
    local lines = {}
    for _, e in ipairs(blame.entries) do
      for i = 0, e.count - 1 do
        lines[e.start + i] = { sha = e.sha, file = e.file, first = i == 0 }
      end
    end
    M.close()
    state.generation = state.generation + 1
    local generation = state.generation
    state.shown = {
      file = file,
      rev = rev,
      root = root,
      lines = lines,
      commits = blame.commits,
    }
    local view = btv.view.create({ name = btv.utils.basename(file) .. " (blame @ " .. rev .. ")" })
    view:on_close(forget)
    state.view = view
    view:set_lines(text)
    view:mount({ tab = true })
    if not state.moved then
      -- A modeless session rests in Insert, which has an event of its own.
      state.moved = btv.autocmd.create(
        { "CursorMoved", "CursorMovedI" },
        { callback = follow_cursor }
      )
    end
    btv.await(btv.wait_for(function()
      -- Closed, or replaced, before it showed: nothing to wait for.
      return generation ~= state.generation or (view:bufnr() and view:winid())
    end, { tries = 400, interval = 5, message = PREFIX .. "the blame never mounted" }))
    if generation ~= state.generation then
      return
    end
    local win, buf = view:winid(), view:bufnr()
    btv.bo[buf].filetype = btv.filetype.match(file) or ""
    btv.wo[win].wrap = false
    btv.wo[win].number = true
    btv.wo[win].relativenumber = false
    view:set_decor(ns, gutter_marks(state.shown))
    light(buf)
    for _, mode in ipairs({ "n", "helix", "modeless" }) do
      for _, k in ipairs(KEYS) do
        btv.keymap.set(mode, k[1], k[3], { buffer = buf, desc = "git blame: " .. k[2] })
      end
    end
    btv.win.set_cursor(win, 1, 0)
    state.ready = true
    follow_cursor()
  end)()
end

-- What the blame shows, for the specs: `{ file, rev, lines, view }`, or nil.
function M.state()
  if not state.shown or not state.ready then
    return nil
  end
  return {
    file = state.shown.file,
    rev = state.shown.rev,
    lines = state.shown.lines,
    commits = state.shown.commits,
    view = state.view,
  }
end

return M
