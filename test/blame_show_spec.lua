-- `:GitBlame` and `:GitShow`, on a file with a short history in a real repo.

local here = btv.utils.dirname(debug.getinfo(1, "S").source:sub(2))
local S = dofile(btv.utils.joinpath(here, "support.lua"))
local blame = require("bemtvi-git.blame")
local show = require("bemtvi-git.show")
local diff = require("bemtvi-git.diff")

require("bemtvi-git").setup({})

local expect = btv.test.expect

local CWD = btv.cwd()

-- A repo where `f.txt` was written in three commits, opened in the editor. Returns the
-- repo, the path and the commits' shas, oldest first.
local function history(t)
  local dir = S.repo()
  local path = S.write(dir, "f.txt", "one\ntwo\nthree\n")
  S.git(dir, "add", "f.txt")
  S.git(dir, "commit", "-q", "-m", "first f")
  S.write(dir, "f.txt", "one\nTWO\nthree\n")
  S.git(dir, "commit", "-q", "-am", "second f")
  S.write(dir, "f.txt", "one\nTWO\nthree\nfour\n")
  S.git(dir, "commit", "-q", "-am", "third f")
  local shas = {}
  for i, rev in ipairs({ "HEAD~2", "HEAD~1", "HEAD" }) do
    shas[i] = S.git(dir, "rev-parse", rev):gsub("%s+$", "")
  end
  t:cmd("edit " .. path)
  return dir, path, shas
end

local function row()
  return btv.win.call(btv.win.current(), btv.win.saveview).lnum
end

btv.test.describe(":GitBlame", function()
  btv.test.after_each(function(t)
    blame.close()
    diff.close()
    t:cmd("silent! tabonly!")
    t:cmd("silent! only!")
    t:cmd("enew!")
    t:cmd("cd " .. CWD)
  end)

  btv.test.it("heads each run of a commit's lines in the gutter and follows the cursor", function(t)
    local _, _, shas = history(t)
    t:cmd("GitBlame")
    t:wait_for(blame.state)
    local s = blame.state()
    expect({ s.lines[1].sha, s.lines[2].sha, s.lines[3].sha, s.lines[4].sha }).to_equal({
      shas[1],
      shas[2],
      shas[1],
      shas[3],
    })
    expect(t:lines()).to_equal({ "one", "TWO", "three", "four" })
    -- Every line here starts a run, so every row has a heading: hash, author, date.
    local g = (t:decor(2) or {}).gutter or ""
    expect(g:find(shas[2]:sub(1, 8), 1, true) ~= nil).to_equal(true)
    expect(g:find("bemtvi test", 1, true) ~= nil).to_equal(true)
    expect(g:find("%d%d%d%d%-%d%d%-%d%d") ~= nil).to_equal(true)
    -- Line 1's commit lights up its lines (1 and 3), and its summary is said.
    t:wait_for(function()
      return t:message():find("first f", 1, true) ~= nil
    end)
    expect((t:decor(1) or {}).line_bg).to_equal(true)
    expect((t:decor(3) or {}).line_bg).to_equal(true)
    expect((t:decor(2) or {}).line_bg).to_equal(nil)
    t:feed("j")
    t:wait_for(function()
      return t:message():find("second f", 1, true) ~= nil and (t:decor(2) or {}).line_bg
    end)
  end)

  btv.test.it("lights up a big commit's lines on screen, not all of them", function(t)
    -- Marking every line of a commit on each move froze the editor on a big file.
    local dir = S.repo()
    local l = {}
    for i = 1, 3000 do
      l[i] = "line " .. i
    end
    local path = S.write(dir, "big.txt", table.concat(l, "\n") .. "\n")
    S.git(dir, "add", "big.txt")
    S.git(dir, "commit", "-q", "-m", "big")
    t:cmd("edit " .. path)
    t:cmd("GitBlame")
    t:wait_for(blame.state)
    t:wait_for(function()
      return (t:decor(1) or {}).line_bg
    end)
    local lit = 0
    local buf = blame.state().view:bufnr()
    for _, m in ipairs(btv.buf.extmarks(buf, -1, 0, -1, { details = true })) do
      if m[4].line_hl_group then
        lit = lit + 1
      end
    end
    expect(lit < 500).to_equal(true)
  end)

  btv.test.it("shows the newest blame when an older one answers last", function(t)
    local _, path, shas = history(t)
    local real = btv.git.blame
    local calls = 0
    btv.git.blame = function(...)
      calls = calls + 1
      local p = real(...)
      if calls > 1 then
        return p
      end
      return p:next(function(v)
        return btv.promise.delay(60, v)
      end)
    end
    local ok, err = pcall(function()
      blame.open({ file = path, rev = shas[1] })
      blame.open({ file = path, rev = shas[3] })
      t:wait_for(blame.state)
      btv.await(btv.promise.delay(100))
    end)
    btv.git.blame = real
    if not ok then
      error(err, 0)
    end
    expect(blame.state().rev).to_equal(shas[3])
    expect(#btv.tabpage.list()).to_equal(2)
  end)

  btv.test.it("says a failure that comes as a table by its message", function(t)
    history(t)
    local real = btv.git.discover
    btv.git.discover = function()
      return btv.promise.reject({ code = "EIO", message = "the disk went away" })
    end
    local said = {}
    local real_notify = btv.notify
    btv.notify = function(msg)
      said[#said + 1] = tostring(msg)
    end
    local ok, err = pcall(function()
      t:cmd("GitBlame")
      t:wait_for(function()
        return #said > 0
      end)
    end)
    btv.git.discover, btv.notify = real, real_notify
    if not ok then
      error(err, 0)
    end
    expect(said).to_equal({ "bemtvi-git: the disk went away" })
  end)

  btv.test.it("<CR> shows what the line's commit changed in the file", function(t)
    local _, _, shas = history(t)
    t:cmd("GitBlame")
    t:wait_for(blame.state)
    t:feed("j<CR>")
    t:wait_for(function()
      local d = diff.state()
      return d and d.shown
    end)
    expect(diff.state().panes[1]).to_equal({ "one", "two", "TWO", "three" })
    expect(diff.state().title:find(shas[1] .. " → " .. shas[2], 1, true) ~= nil).to_equal(true)
  end)

  btv.test.it("<CR> and gb on the root commit's line: all added, nothing before", function(t)
    local dir = history(t)
    -- mod.txt is in the repository's first commit, which has no parent.
    t:cmd("edit " .. btv.utils.joinpath(dir, "mod.txt"))
    t:cmd("GitBlame")
    t:wait_for(blame.state)
    t:feed("gb")
    t:wait_for(function()
      return t:message():find("is the first commit", 1, true) ~= nil
    end)
    t:feed("<CR>")
    t:wait_for(function()
      local d = diff.state()
      return d and d.shown
    end)
    expect(diff.state().panes[1]).to_equal({ "one", "two", "three" })
    expect(diff.state().lines[1].kind).to_equal("added")
    expect(diff.state().title:find("(nothing → ", 1, true) ~= nil).to_equal(true)
  end)

  btv.test.it("gb blames the file just before the line's commit", function(t)
    local _, _, shas = history(t)
    t:cmd("GitBlame")
    t:wait_for(blame.state)
    t:feed("G")
    t:wait_for(function()
      return row() == 4
    end)
    t:feed("gb")
    t:wait_for(function()
      local s = blame.state()
      return s and s.rev == shas[2]
    end)
    expect(t:lines()).to_equal({ "one", "TWO", "three" })
    -- Line 2 is the second commit's: before it, the file as the first one wrote it.
    t:feed("2G")
    t:wait_for(function()
      return row() == 2
    end)
    t:feed("gb")
    t:wait_for(function()
      local s = blame.state()
      return s and s.rev == shas[1]
    end)
    -- The first commit of f.txt created it: there is nothing before it.
    t:feed("gb")
    t:wait_for(function()
      return t:message()
        == "f.txt was created in " .. shas[1]:sub(1, 8) .. ": there is nothing before it"
    end)
    expect(blame.state().rev).to_equal(shas[1])
  end)

  btv.test.it("gb across a rename blames the file under the path it had before", function(t)
    local dir = S.repo()
    S.write(dir, "old.txt", "a\nb\nc\n")
    S.git(dir, "add", "old.txt")
    S.git(dir, "commit", "-q", "-m", "add old")
    local first = S.git(dir, "rev-parse", "HEAD"):gsub("%s+$", "")
    S.git(dir, "mv", "old.txt", "new.txt")
    S.write(dir, "new.txt", "a\nB\nc\n")
    S.git(dir, "add", "-A")
    S.git(dir, "commit", "-q", "-m", "rename and change")
    t:cmd("edit " .. btv.utils.joinpath(dir, "new.txt"))
    t:cmd("GitBlame")
    t:wait_for(blame.state)
    -- Line 2 is the renaming commit's: before it the file was old.txt.
    t:feed("2G")
    t:wait_for(function()
      return row() == 2
    end)
    t:feed("gb")
    t:wait_for(function()
      local s = blame.state()
      return s and s.rev == first
    end)
    expect(blame.state().file).to_equal(btv.utils.joinpath(dir, "old.txt"))
    expect(t:lines()).to_equal({ "a", "b", "c" })
    -- old.txt was added by its first commit: nothing before it.
    t:feed("gb")
    t:wait_for(function()
      return t:message()
        == "old.txt was created in " .. first:sub(1, 8) .. ": there is nothing before it"
    end)
  end)

  btv.test.it("<CR> on a renaming commit's line diffs it against the old path", function(t)
    local dir = S.repo()
    S.write(dir, "old.txt", "a\nb\nc\n")
    S.git(dir, "add", "old.txt")
    S.git(dir, "commit", "-q", "-m", "add old")
    S.git(dir, "mv", "old.txt", "new.txt")
    S.write(dir, "new.txt", "a\nB\nc\n")
    S.git(dir, "add", "-A")
    S.git(dir, "commit", "-q", "-m", "rename and change")
    t:cmd("edit " .. btv.utils.joinpath(dir, "new.txt"))
    t:cmd("GitBlame")
    t:wait_for(blame.state)
    t:feed("2G")
    t:wait_for(function()
      return row() == 2
    end)
    t:feed("<CR>")
    -- One changed line: the old side's "b" is there, not three added lines.
    t:wait_for(function()
      local v = diff._views()[1]
      return v and v:bufnr() and btv.tbl.contains(btv.buf.lines(v:bufnr(), 0, -1), "b")
    end)
  end)

  btv.test.it(":GitBlame % and :GitDiff % take the current file", function(t)
    local dir, path = history(t)
    t:cmd("GitBlame %")
    t:wait_for(function()
      local s = blame.state()
      return s and s.file == path
    end)
    blame.close()
    t:cmd("edit " .. path)
    t:cmd("cd " .. dir)
    t:cmd("GitDiff %")
    t:wait_for(function()
      local d = diff.state()
      return d and d.shown and d.title:find("f.txt", 1, true) ~= nil
    end)
  end)

  btv.test.it("says why a file has no blame, and q closes it", function(t)
    local dir = history(t)
    local untracked = S.write(dir, "new.txt", "x\n")
    local ok, err = pcall(btv.await, blame.open({ file = untracked }))
    expect(ok).to_equal(false)
    expect(tostring(err):find("new.txt", 1, true) ~= nil).to_equal(true)
    local tabs = #btv.tabpage.list()
    t:cmd("GitBlame")
    t:wait_for(blame.state)
    expect(#btv.tabpage.list()).to_equal(tabs + 1)
    t:feed("q")
    t:wait_for(function()
      return blame.state() == nil and #btv.tabpage.list() == tabs
    end)
  end)
end)

btv.test.describe(":GitShow", function()
  btv.test.after_each(function(t)
    show.close()
    t:cmd("silent! tabonly!")
    t:cmd("silent! only!")
    t:cmd("enew!")
    t:cmd("cd " .. CWD)
  end)

  btv.test.it("shows the current file at a revision, read-only, with its filetype", function(t)
    local dir = S.repo()
    local path = S.write(dir, "x.lua", "local a = 1\n")
    S.git(dir, "add", "x.lua")
    S.git(dir, "commit", "-q", "-m", "x")
    S.write(dir, "x.lua", "local a = 2\n")
    S.git(dir, "commit", "-q", "-am", "x2")
    t:cmd("edit " .. path)
    t:cmd("GitShow HEAD~1")
    t:wait_for(show.state)
    expect(t:lines()).to_equal({ "local a = 1" })
    expect(btv.bo[btv.buf.current()].filetype).to_equal("lua")
    expect(btv.bo[btv.buf.current()].modifiable).to_equal(false)
  end)

  btv.test.it("takes rev:path, :path for the staged version, and keeps the place", function(t)
    local dir = S.repo()
    local lines = {}
    for i = 1, 60 do
      lines[i] = "line " .. i
    end
    S.write(dir, "long.txt", table.concat(lines, "\n") .. "\n")
    S.git(dir, "add", "long.txt")
    S.git(dir, "commit", "-q", "-m", "long")
    S.write(dir, "mod.txt", "staged\n")
    S.git(dir, "add", "mod.txt")
    S.write(dir, "mod.txt", "worktree\n")
    t:cmd("cd " .. dir)
    t:cmd("enew")
    t:cmd("GitShow :mod.txt")
    t:wait_for(function()
      return show.state() and t:lines()[1] == "staged"
    end)
    t:cmd("GitShow HEAD:long.txt")
    t:wait_for(function()
      return show.state() and t:lines()[1] == "line 1"
    end)
    t:feed("40G")
    t:wait_for(function()
      return row() == 40
    end)
    t:cmd("GitShow HEAD:mod.txt")
    t:wait_for(function()
      return show.state() and t:lines()[1] == "one"
    end)
    t:cmd("GitShow HEAD:long.txt")
    t:wait_for(function()
      return show.state() and t:lines()[1] == "line 1" and row() == 40
    end)
  end)

  btv.test.it("with no argument, shows the file at the diff base, merge base and all", function(t)
    local dir = S.repo()
    S.git(dir, "checkout", "-q", "-b", "topic")
    S.git(dir, "checkout", "-q", "main")
    S.write(dir, "mod.txt", "main moved on\n")
    S.git(dir, "commit", "-q", "-am", "main moves")
    S.git(dir, "checkout", "-q", "topic")
    btv.o["git.base"] = "main"
    btv.o["git.merge_base"] = true
    t:cmd("edit " .. btv.utils.joinpath(dir, "mod.txt"))
    t:cmd("GitShow")
    -- The diff base is where topic forked off main, not main's tip.
    t:wait_for(function()
      return show.state() ~= nil
    end)
    expect(t:lines()).to_equal({ "one", "two", "three" })
  end)

  btv.test.it("shows the newest request when an older one answers last", function(t)
    local _, path = history(t)
    local real = btv.git.show
    local calls = 0
    btv.git.show = function(...)
      calls = calls + 1
      local p = real(...)
      if calls > 1 then
        return p
      end
      return p:next(function(v)
        return btv.promise.delay(60, v)
      end)
    end
    local ok, err = pcall(function()
      show.open({ file = path, rev = "HEAD~2" })
      show.open({ file = path, rev = "HEAD" })
      t:wait_for(show.state)
      btv.await(btv.promise.delay(100))
    end)
    btv.git.show = real
    if not ok then
      error(err, 0)
    end
    expect(t:lines()).to_equal({ "one", "TWO", "three", "four" })
    expect(#btv.tabpage.list()).to_equal(2)
  end)

  btv.test.it("leaves a % or # in a revision as it is", function(t)
    local dir = S.repo()
    S.git(dir, "branch", "fix#1%")
    S.write(dir, "mod.txt", "worktree\n")
    t:cmd("edit " .. btv.utils.joinpath(dir, "mod.txt"))
    t:cmd("GitShow fix#1%:mod.txt")
    t:wait_for(function()
      return show.state() and t:lines()[1] == "one"
    end)
    expect(show.state().key:find("fix#1%:", 1, true) == 1).to_equal(true)
  end)

  btv.test.it("parses its argument", function()
    local root = "/r"
    expect(show.parse("", "/r/a.txt", root, "HEAD")).to_equal({ file = "/r/a.txt", rev = "HEAD" })
    expect(show.parse("v1", "/r/a.txt", root, "HEAD")).to_equal({ file = "/r/a.txt", rev = "v1" })
    expect(show.parse("v1:src/b.txt", nil, root, "HEAD")).to_equal({
      file = "/r/src/b.txt",
      rev = "v1",
    })
    expect(show.parse(":src/b.txt", nil, root, "HEAD")).to_equal({
      file = "/r/src/b.txt",
      rev = ":0",
    })
    expect(show.parse(":2:b.txt", nil, root, "HEAD")).to_equal({ file = "/r/b.txt", rev = ":2" })
    -- The path is after the first colon outside braces, as git splits it.
    expect(show.parse("HEAD:a:b.txt", nil, root, "HEAD")).to_equal({
      file = "/r/a:b.txt",
      rev = "HEAD",
    })
    expect(show.parse(":2:a:b.txt", nil, root, "HEAD")).to_equal({
      file = "/r/a:b.txt",
      rev = ":2",
    })
    expect(show.parse("HEAD^{/fix: it}", "/r/a.txt", root, "HEAD")).to_equal({
      file = "/r/a.txt",
      rev = "HEAD^{/fix: it}",
    })
    expect(show.parse("HEAD^{/fix: it}:b.txt", nil, root, "HEAD")).to_equal({
      file = "/r/b.txt",
      rev = "HEAD^{/fix: it}",
    })
    -- `:/text` names the newest commit whose message matches, not a staged path.
    expect(show.parse(":/fix: it", "/r/a.txt", root, "HEAD")).to_equal({
      file = "/r/a.txt",
      rev = ":/fix: it",
    })
    local ok = pcall(show.parse, "", nil, root, "HEAD")
    expect(ok).to_equal(false)
  end)
end)
