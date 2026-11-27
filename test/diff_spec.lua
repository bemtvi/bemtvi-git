-- `:GitDiff`: a file's diff against the diff base in its own tab, driven with real keys
-- on a file in a real repo.

local here = btv.utils.dirname(debug.getinfo(1, "S").source:sub(2))
local S = dofile(btv.utils.joinpath(here, "support.lua"))
local diff = require("bemtvi-git.diff")

require("bemtvi-git").setup({})

local expect = btv.test.expect

-- The directory the specs started in: the picker spec moves to its repo.
local CWD = btv.cwd()

-- Twelve committed lines, l1..l12.
local TWELVE = {}
for i = 1, 12 do
  TWELVE[i] = "l" .. i
end
local TWELVE_TEXT = table.concat(TWELVE, "\n") .. "\n"

-- A repo whose `f.txt` holds l1..l12, opened in the editor.
local function open_repo_file(t)
  local dir = S.repo()
  local path = S.write(dir, "f.txt", TWELVE_TEXT)
  S.git(dir, "add", "f.txt")
  S.git(dir, "commit", "-q", "-m", "f")
  t:cmd("edit " .. path)
  return dir, path
end

-- Wait for the diff to show `want` as its first pane's rows (a list of strings).
local function expect_pane(t, index, want)
  local got
  local ok = pcall(function()
    t:wait_for(function()
      local s = diff.state()
      got = s and s.panes[index]
      return s ~= nil
        and s.shown
        and got ~= nil
        and table.concat(got, "|") == table.concat(want, "|")
    end, { tries = 300, interval = 10 })
  end)
  if not ok then
    expect(got).to_equal(want)
  end
end

-- The number of panes, once the diff is on screen with its keys (0 before).
local function pane_count()
  local s = diff.state()
  return s and s.shown and #s.panes or 0
end

-- The focused window's cursor row.
local function row()
  return btv.win.call(btv.win.current(), btv.win.saveview).lnum
end

btv.test.describe(":GitDiff", function()
  btv.test.before_each(function()
    diff.close()
    btv.o["git.base"] = nil
    btv.o["git.merge_base"] = nil
    btv.o["git.diff_layout"] = nil
    btv.o["git.diff_context"] = nil
  end)

  -- Each case leaves one tab, one window, and the directory it started in, so later
  -- spec files don't see this file's buffers on screen.
  btv.test.after_each(function(t)
    diff.close()
    t:cmd("silent! tabonly!")
    t:cmd("silent! only!")
    t:cmd("enew!")
    t:cmd("cd " .. CWD)
  end)

  btv.test.it("shows the buffer's unsaved edits against HEAD, with context and gaps", function(t)
    open_repo_file(t)
    t:feed("6Gccsix<Esc>") -- l6 -> six, unsaved
    t:cmd("GitDiff")
    expect_pane(t, 1, {
      "⋯ 2 unchanged lines",
      "l3",
      "l4",
      "l5",
      "l6",
      "six",
      "l7",
      "l8",
      "l9",
      "⋯ 3 unchanged lines",
    })
    expect(diff.state().title:find("f.txt (HEAD → buffer)", 1, true) ~= nil).to_equal(true)
    -- The cursor starts on the change, which the deleted row's gutter numbers as old 6.
    t:wait_for(function()
      return row() == 5
    end)
    local d = t:decor(5) or {}
    expect((d.sign or ""):gsub("%s", "")).to_equal("-")
    expect(d.line_bg ~= nil).to_equal(true)
  end)

  btv.test.it("toggles side by side, all lines and context with keys", function(t)
    open_repo_file(t)
    t:feed("2Gddjjoadded<Esc>") -- delete l2, add a line after l5
    t:cmd("GitDiff")
    expect_pane(t, 1, {
      "l1",
      "l2",
      "l3",
      "l4",
      "l5",
      "added",
      "l6",
      "l7",
      "l8",
      "⋯ 4 unchanged lines",
    })
    t:feed("s")
    t:wait_for(function()
      return pane_count() == 2
    end)
    -- A filler row is an empty line the fill character is drawn over.
    expect_pane(
      t,
      1,
      { "l1", "l2", "l3", "l4", "l5", "", "l6", "l7", "l8", "⋯ 4 unchanged lines" }
    )
    expect_pane(
      t,
      2,
      { "l1", "", "l3", "l4", "l5", "added", "l6", "l7", "l8", "⋯ 4 unchanged lines" }
    )
    t:feed("a")
    t:wait_for(function()
      local s = diff.state()
      return s and s.shown and #s.panes[1] == 13
    end)
    t:feed("s")
    t:wait_for(function()
      return pane_count() == 1
    end)
    t:feed("a--") -- back to context, then two lines less of it
    expect_pane(
      t,
      1,
      { "l1", "l2", "l3", "⋯ 1 unchanged line", "l5", "added", "l6", "⋯ 6 unchanged lines" }
    )
  end)

  btv.test.it("moves between changes with ]c / [c and says which it is", function(t)
    open_repo_file(t)
    t:feed("2GccB<Esc>10GccJ<Esc>")
    t:cmd("GitDiff")
    t:wait_for(function()
      return pane_count() == 1
    end)
    local first, second = diff.state().hunks[1], diff.state().hunks[2]
    expect(row()).to_equal(first)
    t:feed("]c")
    t:wait_for(function()
      return row() == second
    end)
    t:wait_for(function()
      return t:message() == "change 2/2"
    end)
    t:feed("]c")
    t:wait_for(function()
      return t:message() == "no next change"
    end)
    expect(row()).to_equal(second)
    t:feed("[c")
    t:wait_for(function()
      return row() == first
    end)
  end)

  btv.test.it("follows edits to the diffed buffer", function(t)
    local _, path = open_repo_file(t)
    t:cmd("GitDiff")
    expect_pane(t, 1, { "⋯ 12 unchanged lines" })
    -- Edit the file in its own tab, as a user would, and come back.
    t:cmd("tabprevious")
    t:wait_for(function()
      return btv.buf.name(btv.buf.current()) == path
    end)
    t:feed("ggjOFIRST<Esc>")
    t:cmd("tabnext")
    expect_pane(t, 1, { "l1", "FIRST", "l2", "l3", "l4", "⋯ 8 unchanged lines" })
  end)

  btv.test.it("compares against the merge base of git.base when asked", function(t)
    local dir, path = open_repo_file(t)
    S.git(dir, "checkout", "-q", "-b", "feature")
    S.git(dir, "checkout", "-q", "main")
    S.write(dir, "f.txt", "LANDED\n" .. TWELVE_TEXT)
    S.git(dir, "commit", "-q", "-am", "main moves on")
    S.git(dir, "checkout", "-q", "feature")
    t:cmd("edit! " .. path)
    btv.o["git.base"] = "main"
    t:cmd("GitDiff")
    -- Against main's tip, the line that landed there later reads as removed.
    expect_pane(t, 1, { "LANDED", "l1", "l2", "l3", "⋯ 9 unchanged lines" })
    -- The open diff follows the option.
    btv.o["git.merge_base"] = true
    expect_pane(t, 1, { "⋯ 12 unchanged lines" })
    expect(diff.state().title:find("merge base of main", 1, true) ~= nil).to_equal(true)
  end)

  btv.test.it("opens from the changed-files picker with <C-o>", function(t)
    local dir = S.repo()
    S.write(dir, "mod.txt", "one\nTWO\nthree\n")
    t:cmd("cd " .. dir)
    t:cmd("GitChanges")
    t:wait_for(function()
      return btv._picker ~= nil and #(btv._picker.items or {}) > 0
    end)
    t:feed("<C-o>")
    expect_pane(t, 1, { "one", "two", "TWO", "three" })
    expect(diff.state().title:find("mod.txt (HEAD → working tree)", 1, true) ~= nil).to_equal(
      true
    )
  end)

  btv.test.it("opens the file at the line under the cursor with <CR>", function(t)
    local _, path = open_repo_file(t)
    t:feed("8GccEIGHT<Esc>")
    t:cmd("tabnew")
    t:cmd("GitDiff " .. path)
    t:wait_for(function()
      return pane_count() == 1
    end)
    t:feed("j<CR>") -- from the removed l8 down to its replacement, new line 8
    t:wait_for(function()
      return diff.state() == nil and btv.buf.name(btv.buf.current()) == path
    end)
    expect(btv.win.call(btv.win.current(), btv.win.saveview).lnum).to_equal(8)
  end)

  btv.test.it("closes every pane, and their tab, with q", function(t)
    open_repo_file(t)
    t:feed("ccX<Esc>")
    local tabs = #btv.tabpage.list()
    t:cmd("GitDiff")
    t:wait_for(function()
      return pane_count() == 1
    end)
    t:feed("s")
    t:wait_for(function()
      return pane_count() == 2
    end)
    expect(#btv.tabpage.list()).to_equal(tabs + 1)
    t:feed("q")
    t:wait_for(function()
      return diff.state() == nil and #btv.tabpage.list() == tabs
    end)
  end)

  btv.test.it("keeps side-by-side panes scrolled together", function(t)
    local dir = S.repo()
    local long = {}
    for i = 1, 80 do
      long[i] = "line " .. i
    end
    local path = S.write(dir, "long.txt", table.concat(long, "\n") .. "\n")
    S.git(dir, "add", "long.txt")
    S.git(dir, "commit", "-q", "-m", "long")
    t:cmd("edit " .. path)
    t:feed("ggccX<Esc>")
    t:cmd("GitDiff")
    t:wait_for(function()
      return pane_count() == 1
    end)
    t:feed("as") -- every line, side by side
    t:wait_for(function()
      local st = diff.state()
      return pane_count() == 2 and #st.panes[1] == 80
    end)
    local views = diff._views()
    local left, right = views[1]:winid(), views[2]:winid()
    btv.win.set_current(right)
    t:wait_for(function()
      return btv.win.current() == right
    end)
    t:feed("<C-e><C-e>")
    t:wait_for(function()
      local l = btv.win.call(left, btv.win.saveview)
      local r = btv.win.call(right, btv.win.saveview)
      return r.topline == 3 and l.topline == 3
    end)
    t:feed("5j")
    t:wait_for(function()
      return btv.win.call(left, btv.win.saveview).lnum == btv.win.call(right, btv.win.saveview).lnum
    end)
  end)

  btv.test.it("diffs a file between a revision and its parent", function(t)
    local dir, path = open_repo_file(t)
    S.write(dir, "f.txt", (TWELVE_TEXT:gsub("l3\n", "THREE\n")))
    S.git(dir, "commit", "-q", "-am", "three")
    S.write(dir, "f.txt", "worktree only\n")
    btv.await(diff.open({ file = path, new_rev = "HEAD" }))
    expect_pane(t, 1, { "l1", "l2", "l3", "THREE", "l4", "l5", "l6", "⋯ 6 unchanged lines" })
    expect(diff.state().title:find("f.txt (HEAD^ → HEAD)", 1, true) ~= nil).to_equal(true)
  end)

  btv.test.it("lets the diff tint show through code that has its own background", function(t)
    -- Inline code with a background, as many themes give markdown's `code`.
    btv.hl.define(0, "@markup.raw", { fg = "#a0a0a0", bg = "#303030", italic = true })
    local dir = S.repo()
    local path = S.write(dir, "doc.md", "keep `same` here\nuse `old` now\n")
    S.git(dir, "add", "doc.md")
    S.git(dir, "commit", "-q", "-m", "doc")
    t:cmd("edit " .. path)
    t:feed("jccuse `new` now<Esc>")
    t:cmd("GitDiff")
    t:wait_for(function()
      return pane_count() == 1
    end)
    -- Row 1 is unchanged, 2 the removed line, 3 the added one.
    local function group_at(row, col)
      for _, span in ipairs(t:highlights(row)) do
        if span[1] <= col and col < span[2] then
          return span[3]
        end
      end
    end
    t:wait_for(function()
      return group_at(1, 6) ~= nil and group_at(3, 4) ~= nil
    end)
    -- Unchanged code keeps its own look, background and all.
    expect(group_at(1, 6)).to_equal("@markup.raw")
    -- On the changed rows the code's colours come without its background (column 4 is
    -- the opening backtick: code, but not one of the changed characters, which take
    -- the stronger diff colour over everything).
    local fg = group_at(3, 4)
    expect(fg).to_equal("GitFgOnly__markup_raw")
    expect(group_at(2, 4)).to_equal(fg)
    expect(group_at(3, 5)).to_equal("GitDiffAddText")
    local def = btv.hl.get(0, { name = fg, link = false })
    expect(def.bg).to_equal(nil)
    expect(def.fg).to_equal(0xa0a0a0)
    expect(def.italic).to_equal(true)
    -- A new theme reaches the copy at once.
    btv.hl.define(0, "@markup.raw", { fg = "#00ff00", bg = "#111111" })
    t:cmd("doautocmd ColorScheme")
    t:wait_for(function()
      return btv.hl.get(0, { name = fg, link = false }).fg == 0x00ff00
    end)
  end)
end)
