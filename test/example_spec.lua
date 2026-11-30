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
  -- The example's `setup({ keymaps = true })` maps its <Space>g… keys, but every spec file
  -- is sourced before any test runs, and the later ones call `setup({})`, which takes them
  -- back. Each test here starts from the example's setup again (the baseline puts the
  -- global maps back for the other files).
  btv.test.before_each(function()
    require("bemtvi-git").setup({ keymaps = true })
  end)
  -- The conflict sample is a file of this repo: whatever a step did to it stays in its
  -- buffer only, which goes, so later spec files don't see it on screen.
  btv.test.after_each(function(t)
    require("bemtvi-git.conflict").close()
    require("bemtvi-git.diffall").close()
    local sample = btv.utils.joinpath(root, "examples", "conflict.py")
    for _, b in ipairs(btv.buf.list()) do
      if btv.buf.name(b) == sample then
        t:cmd("enew!")
        t:cmd("bwipeout! " .. b)
      end
    end
  end)

  btv.test.it("1: marks follow the edits the notes describe", function(t)
    local dir = S.repo()
    local path = S.write(dir, "README.md", "one\ntwo\nthree\nfour\n")
    S.git(dir, "add", "README.md")
    S.git(dir, "commit", "-q", "-m", "readme")
    t:cmd("edit " .. path)
    t:feed("ggOhello<Esc>")
    t:wait_for(function()
      return sign(t, 1) == "+" and t:decor(1).line_bg
    end, { tries = 300, interval = 10, message = "no added mark" })
    t:feed("jx")
    t:wait_for(function()
      return sign(t, 2) == "~"
    end, { tries = 300, interval = 10, message = "no changed mark" })
    t:feed("jjdd")
    t:wait_for(function()
      return sign(t, 4) == "-"
    end, { tries = 300, interval = 10, message = "no removed mark" })
    t:feed("gg]c")
    expect(t:cursor()[1]).to_be(4)
    expect(t:message()).to_equal("change 2/2")
    t:feed("[c")
    expect(t:cursor()[1]).to_be(1)
  end)

  btv.test.it("4c: <Space>ga shows every change in the right dock; ]c, <CR> and q", function(t)
    local diffall = require("bemtvi-git.diffall")
    local dir = S.repo()
    local path = S.write(dir, "README.md", "one\ntwo\nthree\nfour\n")
    S.git(dir, "add", "README.md")
    S.git(dir, "commit", "-q", "-m", "readme")
    t:cmd("edit " .. path)
    t:feed("ggOhello<Esc>jx")
    t:feed("<Space>ga")
    local win
    t:wait_for(function()
      local s = diffall.state()
      win = s and s.view:winid()
      return win and btv.win.current() == win and #s.rows > 3
    end, { tries = 300, interval = 10, message = "the view never opened" })
    expect(btv.buf.lines(diffall.state().view:bufnr(), 2, 4, false)).to_equal({
      "M README.md   +2 -1",
      "@@ -1,4 +1,5 @@",
    })
    t:feed("gg]c<CR>")
    t:wait_for(function()
      return btv.buf.current() ~= diffall.state().view:bufnr() and t:cursor()[1] == 1
    end, { tries = 300, interval = 10, message = "README.md never opened at the hunk" })
    expect(btv.buf.name(btv.buf.current())).to_equal(path)
    expect(diffall.state().view:winid()).to_be(win)
    t:feed("<Space>ga")
    t:wait_for(function()
      return btv.win.current() == win
    end)
    t:feed("q")
    t:wait_for(function()
      return diffall.state() == nil
    end)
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

  btv.test.it("5: <Space>gx on examples/conflict.py: co, ]c, ct, u and q", function(t)
    local conflict = require("bemtvi-git.conflict")
    local path = btv.utils.joinpath(root, "examples", "conflict.py")
    t:cmd("edit " .. path)
    local buf = btv.buf.current()
    t:feed("<Space>gx")
    t:wait_for(function()
      local s = conflict.state()
      return s and s.shown
    end, { tries = 300, interval = 10, message = "the conflict view never opened" })
    local s = conflict.state()
    expect(#s.regions).to_be(5)
    -- Conflict 1 is diff3 style: the base section is left out of the panes.
    expect(s.panes[1][s.regions[1].first]).to_be("@dataclass(frozen=True)")
    expect(s.panes[2][s.regions[1].first]).to_be("@dataclass")
    local function file_has(line)
      for _, l in ipairs(btv.buf.lines(buf, 0, -1, false)) do
        if l == line then
          return true
        end
      end
      return false
    end
    -- Each open conflict has one `<<<<<<< HEAD` line in the file.
    local function open_markers()
      local n = 0
      for _, l in ipairs(btv.buf.lines(buf, 0, -1, false)) do
        if l == "<<<<<<< HEAD" then
          n = n + 1
        end
      end
      return n
    end
    expect(open_markers()).to_be(5)
    t:feed("co")
    t:wait_for(function()
      return t:message() == "conflict 1 resolved, 4 open" and open_markers() == 4
    end, { tries = 300, interval = 10, message = "co said nothing" })
    expect(file_has("||||||| merged common ancestors")).to_be(false)
    t:feed("]c")
    t:wait_for(function()
      local cur = btv.win.call(btv.win.current(), btv.win.saveview).lnum
      return cur == conflict.state().regions[2].first
    end, { tries = 300, interval = 10, message = "]c didn't reach conflict 2" })
    t:feed("ct")
    t:wait_for(function()
      return open_markers() == 3
    end, { tries = 300, interval = 10, message = "ct wrote nothing" })
    -- Theirs is in, with its column-0 look-alikes kept as text.
    expect(file_has("class Point(Shape):")).to_be(true)
    expect(file_has("========")).to_be(true)
    expect(file_has(">>>>>>>> so they are this docstring's text, not the end of the conflict")).to_be(
      true
    )
    t:feed("u")
    t:wait_for(function()
      return open_markers() == 4 and t:message() == "conflict 2 is open again, 4 open"
    end, { tries = 300, interval = 10, message = "u didn't put the markers back" })
    t:feed("q")
    t:wait_for(function()
      return conflict.state() == nil
    end, { tries = 300, interval = 10, message = "q didn't close the view" })
  end)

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

  btv.test.it(
    "4b: <Space>gs opens the base beside the buffer; it follows; again closes",
    function(t)
      local split = require("bemtvi-git.split")
      t:cmd("silent! only!")
      local dir = S.repo()
      local path = S.write(dir, "README.md", "one\ntwo\n")
      S.git(dir, "add", "README.md")
      S.git(dir, "commit", "-q", "-m", "readme")
      t:cmd("edit " .. path)
      local buf = btv.buf.current()
      t:feed("ggOhello<Esc>") -- step 1's added line
      t:feed("<Space>gs")
      t:wait_for(function()
        local s = split.state()
        return s and table.concat(s.base, "|") == "|one|two"
      end, { tries = 300, interval = 10, message = "the base never opened, lined up" })
      expect(btv.win.current()).to_be(split.state().left)
      t:feed("ggOmore<Esc>")
      t:wait_for(function()
        local s = split.state()
        return s and table.concat(s.base, "|") == "||one|two"
      end, { tries = 300, interval = 10, message = "the base didn't follow" })
      t:feed("<Space>gs")
      t:wait_for(function()
        return split.state() == nil and #btv.win.list() == 1
      end, { tries = 300, interval = 10, message = "<Space>gs didn't close it" })
      expect(btv.buf.lines(buf, 0, 2, false)).to_equal({ "more", "hello" })
    end
  )
end)
