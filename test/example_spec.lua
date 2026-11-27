-- The runnable demo in examples/init.lua: source it, then press the keys its notes tell
-- a reader to press, in a throwaway repo, so the demo cannot rot.

local here = btv.utils.dirname(debug.getinfo(1, "S").source:sub(2))
local root = btv.utils.dirname(here)
local S = dofile(btv.utils.joinpath(here, "support.lua"))

dofile(btv.utils.joinpath(root, "examples", "init.lua"))

local expect = btv.test.expect

local function sign(t, row)
  return ((t:decor(row) or {}).sign or ""):gsub("%s", "")
end

btv.test.describe("examples/init.lua", function()
  btv.test.it("1: marks follow the edits the notes describe", function(t)
    local dir = S.repo()
    local path = S.write(dir, "README.md", "one\ntwo\nthree\nfour\n")
    S.git(dir, "add", "README.md")
    S.git(dir, "commit", "-q", "-m", "readme")
    t:cmd("edit " .. path)
    t:feed("ggOhello<Esc>")
    t:wait_for(function()
      return sign(t, 1) == "▎" and t:decor(1).line_bg
    end, { tries = 300, interval = 10, message = "no added mark" })
    t:feed("jx")
    t:wait_for(function()
      return sign(t, 2) == "▎"
    end, { tries = 300, interval = 10, message = "no changed mark" })
    t:feed("jjdd")
    t:wait_for(function()
      return sign(t, 4) == "‾"
    end, { tries = 300, interval = 10, message = "no removed mark" })
  end)

  btv.test.it("2 and 3: <Space>gc lists the change, <Space>gb / gB move the base", function(t)
    local dir = S.repo()
    S.write(dir, "mod.txt", "changed\n")
    S.git(dir, "commit", "-q", "-am", "second")
    t:cmd("cd " .. dir)

    t:feed("<Space>gc")
    local m = t:wait_for(function()
      return t:menu()
    end, { tries = 300, interval = 10, message = "the picker never opened" })
    expect(m.title).to_be("Git Changes (vs HEAD)")
    t:feed("<Esc>")

    t:feed("<Space>gb")
    expect(btv.o["git.base"]).to_be("HEAD~1")
    t:feed("<Space>gc")
    m = t:wait_for(function()
      local cur = t:menu()
      return cur and #cur.items == 1 and cur
    end, { tries = 300, interval = 10, message = "the commit never listed" })
    expect(m.items).to_equal({ "M  mod.txt" })
    t:feed("<Esc>")

    t:feed("<Space>gB")
    expect(btv.o["git.base"]).to_be("HEAD")
  end)

  btv.test.it("4: <Space>gd opens the diff; s, ]c, a and q do what the notes say", function(t)
    local diff = require("bemtvi-git.diff")
    local dir = S.repo()
    local path = S.write(dir, "README.md", "one\ntwo\nthree\nfour\n")
    S.git(dir, "add", "README.md")
    S.git(dir, "commit", "-q", "-m", "readme")
    t:cmd("edit " .. path)
    t:feed("ggOhello<Esc>jxjjdd") -- step 1's edits
    t:feed("<Space>gd")
    local function shown(panes)
      local st = diff.state()
      return st and st.shown and #st.panes == panes and st
    end
    t:wait_for(function()
      return shown(1)
    end, { tries = 300, interval = 10, message = "the diff never opened" })
    expect(#diff.state().hunks).to_be(2)
    t:feed("s")
    t:wait_for(function()
      return shown(2)
    end, { tries = 300, interval = 10, message = "never went side by side" })
    t:feed("]c")
    t:wait_for(function()
      return t:message() == "change 2/2"
    end, { tries = 300, interval = 10, message = "]c said nothing" })
    local before = #diff.state().panes[1]
    t:feed("a")
    t:wait_for(function()
      local st = shown(2)
      return st and #st.panes[1] >= before
    end, { tries = 300, interval = 10, message = "a showed no more lines" })
    t:feed("q")
    t:wait_for(function()
      return diff.state() == nil and btv.buf.name(btv.buf.current()) == path
    end, { tries = 300, interval = 10, message = "q didn't close the diff" })
  end)

  btv.test.it(
    "5: <Space>gx opens the conflict view; co, cu and q do what the notes say",
    function(t)
      local conflict = require("bemtvi-git.conflict")
      local dir = S.repo()
      local path = S.write(dir, "c.txt", "one\ntwo\n")
      S.git(dir, "add", "c.txt")
      S.git(dir, "commit", "-q", "-m", "c")
      S.git(dir, "checkout", "-q", "-b", "other")
      S.write(dir, "c.txt", "one\nTHEIRS\n")
      S.git(dir, "commit", "-q", "-am", "theirs")
      S.git(dir, "checkout", "-q", "main")
      S.write(dir, "c.txt", "one\nOURS\n")
      S.git(dir, "commit", "-q", "-am", "ours")
      S.try_git(dir, "merge", "-q", "other")
      t:cmd("edit " .. path)
      local buf = btv.buf.current()
      t:wait_for(function()
        return btv.buf.lines(buf, 0, -1, false)[2] == "<<<<<<< HEAD"
      end, { tries = 300, interval = 10, message = "the merge didn't conflict" })
      t:feed("<Space>gx")
      t:wait_for(function()
        local s = conflict.state()
        return s and s.shown
      end, { tries = 300, interval = 10, message = "the conflict view never opened" })
      t:feed("co")
      t:wait_for(function()
        return btv.buf.lines(buf, 0, -1, false)[2] == "OURS"
      end, { tries = 300, interval = 10, message = "co wrote nothing" })
      t:feed("cu")
      t:wait_for(function()
        return btv.buf.lines(buf, 0, -1, false)[2] == "<<<<<<< HEAD"
      end, { tries = 300, interval = 10, message = "cu didn't put the markers back" })
      t:feed("q")
      t:wait_for(function()
        return conflict.state() == nil
      end, { tries = 300, interval = 10, message = "q didn't close the view" })
    end
  )

  btv.test.it("6: <Space>gl blames, <CR> shows the commit, q twice, :GitShow HEAD~1", function(t)
    local blame = require("bemtvi-git.blame")
    local diff = require("bemtvi-git.diff")
    local show = require("bemtvi-git.show")
    local dir = S.repo()
    local path = S.write(dir, "README.md", "one\n")
    S.git(dir, "add", "README.md")
    S.git(dir, "commit", "-q", "-m", "readme")
    S.write(dir, "README.md", "one\ntwo\n")
    S.git(dir, "commit", "-q", "-am", "readme two")
    t:cmd("edit " .. path)
    t:feed("<Space>gl")
    t:wait_for(blame.state, { tries = 300, interval = 10, message = "no blame" })
    t:wait_for(function()
      return t:message():find("readme", 1, true) ~= nil
    end, { tries = 300, interval = 10, message = "no commit summary" })
    t:feed("j<CR>")
    t:wait_for(function()
      local d = diff.state()
      return d and d.shown
    end, { tries = 300, interval = 10, message = "<CR> showed no diff" })
    expect(diff.state().panes[1]).to_equal({ "one", "two" })
    t:feed("q")
    t:wait_for(function()
      return diff.state() == nil
    end, { tries = 300, interval = 10, message = "the diff didn't close" })
    t:feed("q")
    t:wait_for(function()
      return blame.state() == nil and btv.buf.name(btv.buf.current()) == path
    end, { tries = 300, interval = 10, message = "the blame didn't close" })
    t:cmd("GitShow HEAD~1")
    t:wait_for(function()
      return show.state() and t:lines()[1] == "one" and #t:lines() == 1
    end, { tries = 300, interval = 10, message = ":GitShow showed nothing" })
    show.close()
  end)
end)
