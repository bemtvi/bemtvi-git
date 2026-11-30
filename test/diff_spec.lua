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

  btv.test.it("diffs a commit that renamed the file against the old path", function(t)
    local dir, path = open_repo_file(t)
    S.git(dir, "mv", "f.txt", "g.txt")
    local moved = S.write(dir, "g.txt", (TWELVE_TEXT:gsub("l3\n", "THREE\n")))
    S.git(dir, "commit", "-q", "-am", "move and edit")
    btv.await(diff.open({ file = moved, new_rev = "HEAD", old_file = path }))
    -- One changed line, not twelve added.
    expect_pane(t, 1, { "l1", "l2", "l3", "THREE", "l4", "l5", "l6", "⋯ 6 unchanged lines" })
  end)

  -- A change to every line (a reindent) is a diff with every row tinted and numbered:
  -- a mark per row set on each open or refresh froze the editor for seconds.
  btv.test.it("paints the rows on screen of a diff of every line, not every row", function(t)
    local dir = S.repo()
    local lines, moved = {}, {}
    for i = 1, 10000 do
      lines[i] = ("x%d = foo(%d)"):format(i, i)
      moved[i] = "  " .. lines[i]
    end
    local path = S.write(dir, "big.txt", table.concat(lines, "\n") .. "\n")
    S.git(dir, "add", "big.txt")
    S.git(dir, "commit", "-q", "-m", "big")
    S.write(dir, "big.txt", table.concat(moved, "\n") .. "\n")
    local marks = 0
    local real = btv.buf.set_extmark
    btv.buf.set_extmark = function(...)
      marks = marks + 1
      return real(...)
    end
    local ok, err = pcall(function()
      btv.await(diff.open({ file = path }))
    end)
    btv.buf.set_extmark = real
    assert(ok, err)
    expect(marks < 1000).to_be(true)
    -- The rows on screen are drawn: numbers, tint and sign.
    t:wait_for(function()
      local d = t:decor(1)
      return d and d.line_bg and d.sign and (d.gutter or ""):find("1", 1, true) ~= nil
    end, { tries = 300, interval = 10 })
  end)

  btv.test.it("parses the old version once while following the buffer's edits", function(t)
    local dir = S.repo()
    local path = S.write(dir, "doc.md", "intro\n```lua\nlocal x = 1\n```\n")
    S.git(dir, "add", "doc.md")
    S.git(dir, "commit", "-q", "-m", "doc")
    t:cmd("edit " .. path)
    t:cmd("GitDiff")
    t:wait_for(function()
      return pane_count() == 1
    end)
    btv.await(btv.promise.delay(100)) -- the opening's own parses
    local parsed = {}
    local real = btv.treesitter.highlight
    btv.treesitter.highlight = function(lang, text)
      parsed[#parsed + 1] = text
      return real(lang, text)
    end
    local ok, err = pcall(function()
      local buf = btv.buf.list()[1]
      for _, b in ipairs(btv.buf.list()) do
        if btv.buf.name(b) == path then
          buf = b
        end
      end
      btv.await(btv.buf.set_lines(buf, 0, 0, false, { "one" }))
      btv.await(diff.refresh())
      btv.await(btv.buf.set_lines(buf, 0, 0, false, { "two" }))
      btv.await(diff.refresh())
      btv.await(btv.promise.delay(50))
    end)
    btv.treesitter.highlight = real
    assert(ok, err)
    -- Each refresh parses the buffer's new text; the base's is the same each time.
    expect(#parsed).to_equal(2)
  end)

  btv.test.it("tints the change the cursor is in more strongly", function(t)
    local dir, path = open_repo_file(t)
    S.write(dir, "f.txt", (TWELVE_TEXT:gsub("l2\n", "TWO\n"):gsub("l11\n", "ELEVEN\n")))
    btv.await(diff.open({ file = path, buf = false }))
    local buf = diff._views()[1]:bufnr()
    -- The rows with the strong tint, as "row:group".
    local function strong()
      local out = {}
      for _, m in ipairs(btv.buf.extmarks(buf, -1, 0, -1, { details = true })) do
        local g = m[4].line_hl_group
        if g and g:find("Current$") then
          out[#out + 1] = (m[2] + 1) .. ":" .. g
        end
      end
      table.sort(out)
      return table.concat(out, ",")
    end
    local want
    t:wait_for(function()
      -- Unified, context 3: l1, l2 (deleted), TWO, l3.. — the cursor starts on the first.
      want = "2:GitDiffDeleteCurrent,3:GitDiffAddCurrent"
      return strong() == want
    end, { tries = 300, interval = 10 })
    t:feed("]c")
    t:wait_for(function()
      local s = strong()
      return s ~= want and s:find("GitDiffAddCurrent", 1, true) ~= nil and not s:find("^2:")
    end, { tries = 300, interval = 10 })
  end)

  btv.test.it("lets the diff tint show through code that has its own background", function(t)
    -- Inline code with a background, as many themes give markdown's `code`. bemtvi
    -- paints a line background over the background of a span below it in priority,
    -- keeping the span's colours, so the tint has to outrank the copied syntax.
    btv.hl.define(0, "@markup.raw", { fg = "#a0a0a0", bg = "#303030" })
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
    local buf = diff._views()[1]:bufnr()
    -- The highest line tint and the highest syntax span on each row.
    local function layers()
      local out = {}
      for _, m in ipairs(btv.buf.extmarks(buf, -1, 0, -1, { details = true })) do
        local row, d = m[2] + 1, m[4]
        out[row] = out[row] or { tint = 0, syntax = 0 }
        if d.line_hl_group then
          out[row].tint = math.max(out[row].tint, d.priority)
        elseif d.hl_group and d.hl_group:sub(1, 1) == "@" then
          out[row].syntax = math.max(out[row].syntax, d.priority)
        end
      end
      return out
    end
    t:wait_for(function()
      local l = layers()
      return l[3] and l[3].syntax > 0
    end)
    local l = layers()
    -- Rows 2 and 3 are the removed and added lines: tinted above their syntax.
    expect(l[2].tint > l[2].syntax).to_be(true)
    expect(l[3].tint > l[3].syntax).to_be(true)
    -- The changed characters still paint over the tint.
    expect(t:highlights(3)[2] ~= nil).to_be(true)
  end)

  btv.test.it("backs a code fence with a line background, as a buffer does", function(t)
    local dir = S.repo()
    local path = S.write(dir, "doc.md", "intro\n\n```lua\nlocal x = 1\n```\nend\n")
    S.git(dir, "add", "doc.md")
    S.git(dir, "commit", "-q", "-m", "doc")
    t:cmd("edit " .. path)
    t:feed("ccINTRO<Esc>")
    t:cmd("GitDiff")
    t:wait_for(function()
      return pane_count() == 1
    end)
    t:feed("a") -- every line
    local buf = diff._views()[1]:bufnr()
    -- The pane rows backed by the fence's line background.
    local function fenced()
      local rows = {}
      for _, m in ipairs(btv.buf.extmarks(buf, -1, 0, -1, { details = true })) do
        if m[4].line_hl_group == "@markup.raw.block" then
          rows[#rows + 1] = m[2] + 1
        end
      end
      table.sort(rows)
      return table.concat(rows, ",")
    end
    -- Rows: removed intro, added INTRO, blank, the fence's three lines, end.
    t:wait_for(function()
      return fenced() == "4,5,6"
    end)
  end)

  -- A refresh asked for while an older one is still reading must win, even when the
  -- older one resolves first: else the diff shows text the buffer no longer has.
  btv.test.it("shows the newest refresh when an older one resolves first", function(t)
    local refresh_ms = diff.REFRESH_MS
    diff.REFRESH_MS = 100000 -- only the refreshes asked for here
    local delay, restore = S.delay_diffs()
    local ok, err = pcall(function()
      open_repo_file(t)
      local buf = btv.buf.current()
      t:cmd("GitDiff")
      expect_pane(t, 1, { "⋯ 12 unchanged lines" })
      btv.await(btv.buf.set_lines(buf, 0, 0, false, { "A" }))
      delay(30)
      diff.refresh()
      btv.await(btv.buf.set_lines(buf, 0, 0, false, { "B" }))
      delay(150)
      local done = false
      diff.refresh():next(function()
        done = true
      end)
      t:wait_for(function()
        return done
      end, { tries = 200, interval = 10 })
      expect_pane(t, 1, { "B", "A", "l1", "l2", "l3", "⋯ 9 unchanged lines" })
    end)
    restore()
    diff.REFRESH_MS = refresh_ms
    if not ok then
      error(err, 0)
    end
  end)

  btv.test.it("shows the newest of two opens, whichever reads first", function(t)
    local delay, restore = S.delay_diffs()
    local ok, err = pcall(function()
      local dir = open_repo_file(t)
      local other = S.write(dir, "g.txt", "g1\n")
      delay(150)
      local older = false
      diff.open({ file = btv.utils.joinpath(dir, "f.txt") }):next(function()
        older = true
      end)
      local done = false
      diff.open({ file = other }):next(function()
        done = true
      end)
      t:wait_for(function()
        return done
      end, { tries = 200, interval = 10 })
      -- The older open resolves after the newer one, and must not replace it.
      t:wait_for(function()
        return older
      end, { tries = 200, interval = 10 })
      expect(diff.state().title:match("^g%.txt") ~= nil).to_equal(true)
    end)
    restore()
    if not ok then
      error(err, 0)
    end
  end)

  -- A base change while a newer diff is still reading must not put the diff showing
  -- back over it.
  btv.test.it("keeps an open in flight across a base change", function(t)
    local delay, restore = S.delay_diffs()
    local ok, err = pcall(function()
      local dir = open_repo_file(t)
      local other = S.write(dir, "g.txt", "g1\n")
      t:cmd("GitDiff")
      expect_pane(t, 1, { "⋯ 12 unchanged lines" })
      delay(150)
      local done = false
      diff.open({ file = other }):next(function()
        done = true
      end)
      btv.o["git.base"] = "main"
      t:wait_for(function()
        return done
      end, { tries = 200, interval = 10 })
      t:wait_for(function()
        local s = diff.state()
        return s and s.shown and s.title:match("^g%.txt") ~= nil
      end, { tries = 100, interval = 10, message = "the base change dropped the newer open" })
    end)
    restore()
    if not ok then
      error(err, 0)
    end
  end)

  btv.test.it("follows a base change after the diffed buffer is gone", function(t)
    local dir, path = open_repo_file(t)
    local buf = btv.buf.current()
    S.write(dir, "f.txt", "NEW\n" .. TWELVE_TEXT)
    S.git(dir, "commit", "-q", "-am", "new")
    t:cmd("edit! " .. path)
    t:cmd("GitDiff")
    expect_pane(t, 1, { "⋯ 13 unchanged lines" })
    btv.await(btv.cmd("bwipeout! " .. buf))
    t:wait_for(function()
      return not btv.buf.is_valid(buf)
    end)
    -- Against the commit before, the file on disk has a line added.
    btv.o["git.base"] = "HEAD~1"
    expect_pane(t, 1, { "NEW", "l1", "l2", "l3", "⋯ 9 unchanged lines" })
  end)

  btv.test.it("diffs and opens a file whose name has spaces and ex specials", function(t)
    local dir = S.repo()
    local path = S.write(dir, "a b%#.txt", TWELVE_TEXT)
    S.git(dir, "add", "-A")
    S.git(dir, "commit", "-q", "-m", "odd name")
    S.write(dir, "a b%#.txt", "l1\nTWO\n" .. table.concat(TWELVE, "\n", 3) .. "\n")
    btv.await(diff.open({ file = path }))
    expect_pane(t, 1, { "l1", "l2", "TWO", "l3", "l4", "l5", "⋯ 7 unchanged lines" })
    t:wait_for(function()
      return pane_count() == 1
    end)
    t:feed("3G<CR>")
    t:wait_for(function()
      return diff.state() == nil and btv.buf.name(btv.buf.current()) == path
    end)
    expect(btv.win.call(btv.win.current(), btv.win.saveview).lnum).to_equal(2)
  end)
end)
