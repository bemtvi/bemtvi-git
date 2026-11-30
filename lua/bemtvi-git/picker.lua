-- bemtvi-git.picker — the `git_changed` picker source.
--
-- One row per changed file: the porcelain `XY` letters as the row's tag, the
-- repo-relative path as its text, coloured by the kind of change. Untracked files are
-- pushed as `low` rows, which the picker keeps below every tracked change even while
-- you filter, in the newest-first order `status.list` gives them.

local status = require("bemtvi-git.status")
local highlights = require("bemtvi-git.highlights")

local M = {}

local PREFIX = "bemtvi-git: "

-- Report a failed listing. Outside a repository is a plain warning; anything else (a
-- base revision that does not resolve) is an error naming it.
local function report(err)
  if type(err) == "table" and err.code == "ENOREPO" then
    btv.notify(PREFIX .. "not inside a git repository", btv.log.levels.WARN)
    return
  end
  local msg = type(err) == "table" and (err.message or err.code) or tostring(err)
  btv.notify(PREFIX .. msg, btv.log.levels.ERROR)
end

-- The row for one file.
function M.row(f)
  local text = f.rel
  if f.dir then
    text = text .. "/" -- git's own spelling of a nested repository
  end
  if f.orig ~= "" then
    text = text .. " ← " .. f.orig
  end
  return {
    tag = f.index .. f.worktree,
    text = text,
    hl = highlights.row(f.kind),
    low = f.kind == "untracked" or nil,
    path = f.path,
    rel = f.rel,
    kind = f.kind,
    dir = f.dir,
  }
end

local function items(ctx)
  return btv.async(function()
    local ok, res = pcall(btv.await, status.list(ctx.cwd))
    if not ok then
      report(res)
      return
    end
    for _, f in ipairs(res.files) do
      ctx.push(M.row(f))
    end
  end)()
end

local function confirm(item, mode, layer)
  if not item.path then
    btv.notify(PREFIX .. item.rel .. " is deleted; there is nothing to open", btv.log.levels.WARN)
    return
  end
  btv.picker.edit(item, mode, layer)
end

-- A rejection's text: `btv.git` and `btv.wait_for` reject with a `{ message }` table.
local function said(e)
  return type(e) == "table" and (e.message or e.code) or tostring(e)
end

-- Whether a buffer holds `path` already.
local function loaded(path)
  for _, b in ipairs(btv.buf.list()) do
    local name = btv.buf.name(b)
    if name and name ~= "" and btv.utils.normalize(name) == path then
      return true
    end
  end
  return false
end

-- A conflicted file opens, then its conflict view. A file not open yet is read after
-- its buffer is named (over a daemon, when the bytes land), so the view waits for the
-- read: the buffer's `BufReadPost`.
local function resolve(item, layer)
  local path = btv.utils.normalize(item.path)
  local read = loaded(path)
  local sub = not read
    and btv.on("BufReadPost", {}, function(a)
      if a.buf and btv.utils.normalize(btv.buf.name(a.buf) or "") == path then
        read = true
      end
    end)
  btv.picker.edit(item, "current", layer)
  btv
    .wait_for(function()
      local name = btv.buf.name(btv.buf.current())
      return read and name and btv.utils.normalize(name) == path
    end, {
      tries = 1000,
      interval = 10,
      message = PREFIX .. "the file never opened: " .. item.rel,
    })
    :next(function()
      return require("bemtvi-git.conflict").open(btv.buf.current())
    end)
    :catch(function(e)
      btv.notify(said(e), btv.log.levels.ERROR)
    end)
    :finally(function()
      if sub then
        btv.off(sub)
      end
    end)
end

-- `<C-o>`: the file's diff against the diff base, instead of the file; for a conflicted
-- file, its conflict view.
local function alt(item, layer)
  if not item.path then
    btv.notify(PREFIX .. item.rel .. " is deleted; there is no file to diff", btv.log.levels.WARN)
    return
  end
  if item.dir then
    btv.notify(
      PREFIX .. item.rel .. " is a repository of its own; it has no diff here",
      btv.log.levels.WARN
    )
    return
  end
  if item.kind == "conflict" then
    resolve(item, layer)
    return
  end
  require("bemtvi-git.diff").open({ file = item.path }):catch(function(e)
    btv.notify(said(e), btv.log.levels.ERROR)
  end)
end

function M.register()
  btv.picker.source({
    name = "git_changed",
    title = "Git Changes",
    preview = "file",
    layer = "main",
    items = items,
    confirm = confirm,
    alt = alt,
    alt_desc = "Open the file's diff (a conflicted file's conflict view)",
  })
end

-- Open the picker, titled with the base it compares against.
function M.open(opts)
  opts = opts or {}
  if opts.title == nil then
    opts.title = "Git Changes (vs " .. status.describe(status.base()) .. ")"
  end
  return btv.picker.open("git_changed", opts)
end

return M
