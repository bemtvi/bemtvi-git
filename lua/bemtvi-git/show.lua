-- bemtvi-git.show — a file as a revision has it, read-only, in a tab of its own. Ported
-- from the SourceGit code view's file view. It's the file's real text with the file's
-- filetype, so the editor colours it by itself. Where each revision of a file was left
-- is kept while the editor runs, so showing it again puts you back there.

local model = require("bemtvi-git.diff.model")

local M = {}

local PREFIX = "bemtvi-git: "

local state = {
  view = nil,
  -- The key (`rev:file`) of what's on screen, and where each was left.
  key = nil,
  places = {},
  generation = 0,
  ready = false,
}

local function fail(msg)
  error(PREFIX .. msg, 0)
end

-- Remember where what's on screen was left.
local function leave()
  local view = state.view
  if view and state.key and view:winid() then
    local at = btv.win.call(view:winid(), btv.win.saveview)
    state.places[state.key] = { row = at.lnum, top = at.topline }
  end
end

local function forget()
  state.view, state.key, state.ready = nil, nil, false
end

-- `close()`: take the file off the screen, remembering where it was left.
function M.close()
  state.generation = state.generation + 1
  leave()
  local view = state.view
  forget()
  if view then
    view:on_close(function() end)
    if view:winid() then
      view:close()
    end
  end
end

-- `open(spec)` -> promise: show `spec.file` (an absolute path) as it is at `spec.rev`
-- (any revision: a sha, a branch, `HEAD~2`, or `":0"` for the staged version) in a new
-- tab, replacing a file already shown.
function M.open(spec)
  if type(spec) ~= "table" or type(spec.file) ~= "string" or spec.file == "" then
    error(PREFIX .. "show.open needs { file = <path> }", 2)
  end
  if type(spec.rev) ~= "string" then
    error(PREFIX .. "show.open needs { rev = <revision> }", 2)
  end
  local file = btv.utils.normalize(spec.file)
  local rev = spec.rev
  return btv.async(function()
    local ok, text = pcall(btv.await, btv.git.show(file, rev))
    if not ok then
      fail(type(text) == "table" and (text.message or text.code) or tostring(text))
    end
    M.close()
    state.generation = state.generation + 1
    local generation = state.generation
    local key = rev .. ":" .. file
    local view = btv.view.create({ name = btv.utils.basename(file) .. " @ " .. rev })
    view:on_close(function()
      leave()
      forget()
    end)
    state.view = view
    view:set_lines(model.lines_of(text))
    view:mount({ tab = true })
    btv.await(btv.wait_for(function()
      return view:bufnr() and view:winid()
    end, { tries = 400, interval = 5, message = PREFIX .. "the file never showed" }))
    if generation ~= state.generation then
      return
    end
    local win, buf = view:winid(), view:bufnr()
    btv.bo[buf].filetype = btv.filetype.match(file) or ""
    btv.wo[win].wrap = false
    btv.wo[win].number = true
    for _, mode in ipairs({ "n", "helix", "modeless" }) do
      btv.keymap.set(mode, "q", M.close, { buffer = buf, desc = "git show: close" })
    end
    -- The cursor first, as a cursor out of its view scrolls the view back to it.
    local place = state.places[key]
    btv.win.set_cursor(win, place and place.row or 1, 0)
    btv.win.set_topline(win, place and place.top or 1)
    state.key = key
    state.ready = true
  end)()
end

-- `parse(arg, current)` -> `{ file, rev }` for `:GitShow`'s argument: `rev:path` (the
-- path repo-relative, as git spells it, or `./`-relative to the working directory), a
-- bare `rev` (the current file at it), or nothing (the current file at `default_rev`).
-- `root` is the repository's root, `current` the current buffer's file.
function M.parse(arg, current, root, default_rev)
  arg = arg or ""
  if arg == "" then
    if not current or current == "" then
      fail("this buffer has no file to show")
    end
    return { file = current, rev = default_rev }
  end
  -- `rev:path`, but not a leading `:` alone: `:0:path` and `:path` name the index.
  local rev, path = arg:match("^(.-):([^:]+)$")
  if rev and path ~= "" then
    if path:sub(1, 2) == "./" or path:sub(1, 3) == "../" then
      path = btv.utils.normalize(btv.utils.joinpath(btv.cwd(), path))
    else
      path = btv.utils.joinpath(root, path)
    end
    -- `:path` is the staged version, stage 0.
    return { file = path, rev = rev == "" and ":0" or rev }
  end
  if not current or current == "" then
    fail("this buffer has no file to show at " .. arg)
  end
  return { file = current, rev = arg }
end

-- What's shown, for the specs: `{ view, key }`, or nil.
function M.state()
  if not state.ready then
    return nil
  end
  return { view = state.view, key = state.key }
end

return M
