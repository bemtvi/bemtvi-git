-- :GitDiffAll: every changed file's diff in one view, as `git diff` prints it, opened in
-- the right dock; <CR> opens the file at the line under the cursor in the main area.

local here = btv.utils.dirname(debug.getinfo(1, "S").source:sub(2))
local S = dofile(btv.utils.joinpath(here, "support.lua"))
local diffall = require("bemtvi-git.diffall")

require("bemtvi-git").setup({})

local expect = btv.test.expect

-- The view's lines, once it shows (and, with `want`, once a line equal to it is there).
local function view_lines(t, want)
  local lines
  local ok, err = pcall(t.wait_for, t, function()
    local s = diffall.state()
    local buf = s and s.view:bufnr()
    if not (buf and s.view:winid()) then
      return false
    end
    lines = btv.buf.lines(buf, 0, -1, false)
    return want == nil or btv.tbl.contains(lines, want)
  end, { tries = 300, interval = 10 })
  if not ok then
    error(
      "the diff view never showed "
        .. tostring(want)
        .. "; it shows:\n"
        .. table.concat(lines or { "(nothing)" }, "\n")
        .. "\n("
        .. tostring(err)
        .. ")",
      0
    )
  end
  return lines
end

-- The view's row holding `text`, 1-based.
local function row_of(t, text)
  for i, l in ipairs(view_lines(t, text)) do
    if l == text then
      return i
    end
  end
end

-- A repo with a.txt (lines a..f) and c.txt committed, then: a.txt's line b changed and
-- a line added at its end, b.txt added and staged, c.txt deleted, and new.txt untracked.
local function changed_repo()
  local dir = S.repo()
  S.write(dir, "a.txt", "a\nb\nc\nd\ne\nf\n")
  S.write(dir, "c.txt", "gone\n")
  S.git(dir, "add", "-A")
  S.git(dir, "commit", "-q", "-m", "one")
  S.write(dir, "a.txt", "a\nB\nc\nd\ne\nf\ng\n")
  S.write(dir, "b.txt", "bee\n")
  S.git(dir, "add", "b.txt")
  S.git(dir, "rm", "-q", "c.txt")
  S.write(dir, "new.txt", "fresh\n")
  return dir
end

btv.test.describe(":GitDiffAll", function()
  -- A view left open would stay in its dock for the spec files after this one.
  btv.test.after_each(function()
    diffall.close()
  end)
  btv.test.before_each(function()
    diffall.close()
    btv.o["git.untracked_changes"] = nil
    btv.o["git.diff_all_place"] = nil
    btv.o["git.diff_context"] = nil
  end)

  btv.test.it("shows every changed file's hunks as git diff does", function(t)
    local dir = changed_repo()
    t:cmd("cd " .. dir)
    t:cmd("GitDiffAll")
    local lines = view_lines(t, "? new.txt   +1 -0")
    expect(lines).to_equal({
      "4 changed files against HEAD   +4 -2",
      "",
      "M a.txt   +2 -1",
      "@@ -1,6 +1,7 @@",
      " a",
      "-b",
      "+B",
      " c",
      " d",
      " e",
      " f",
      "+g",
      "",
      "A b.txt   +1 -0",
      "@@ -0,0 +1 @@",
      "+bee",
      "",
      "D c.txt   +0 -1",
      "@@ -1 +0,0 @@",
      "-gone",
      "",
      "? new.txt   +1 -0",
      "@@ -0,0 +1 @@",
      "+fresh",
    })
  end)

  btv.test.it(
    "opens in the right dock, and <CR> opens the file at that line in the main area",
    function(t)
      local dir = changed_repo()
      t:cmd("cd " .. dir)
      local main = btv.win.current()
      t:cmd("GitDiffAll")
      local row = row_of(t, "+g")
      local s = diffall.state()
      local win = s.view:winid()
      expect(btv.win.current()).to_be(win)
      -- In a dock, not the main area: listing the main area's buffers leaves it out.
      btv.win.set_current(main)
      t:wait_for(function()
        return btv.win.current() == main
      end)
      expect(btv.tbl.contains(btv.buf.list({ focused = true }), s.view:bufnr())).to_be(false)
      -- The right dock, by name: focusing it lands on the view.
      btv.layer.focus("right")
      t:wait_for(function()
        return btv.win.current() == win
      end, { tries = 100, interval = 10, message = "the view is not in the right dock" })
      btv.win.set_cursor(win, row, 0)
      t:feed("<CR>")
      local path = btv.utils.joinpath(dir, "a.txt")
      t:wait_for(function()
        return btv.utils.normalize(btv.buf.name(btv.buf.current())) == btv.utils.normalize(path)
          and t:cursor()[1] == 7
      end, { tries = 300, interval = 10, message = "a.txt never opened at line 7" })
      expect(btv.win.current() ~= win).to_be(true)
      -- The view stays where it was.
      expect(diffall.state().view:winid()).to_be(win)
    end
  )

  btv.test.it("opens a removed line's place, and says a deleted file has none", function(t)
    local dir = changed_repo()
    t:cmd("cd " .. dir)
    t:cmd("GitDiffAll")
    local win
    t:wait_for(function()
      local s = diffall.state()
      win = s and s.view:winid()
      return win ~= nil
    end)
    btv.win.set_cursor(win, row_of(t, "-gone"), 0)
    t:feed("<CR>")
    t:wait_for(function()
      return t:message() == "c.txt is deleted: there is no file to open"
    end)
    btv.win.set_cursor(win, row_of(t, "-b"), 0)
    t:feed("<CR>")
    t:wait_for(function()
      return btv.utils.basename(btv.buf.name(btv.buf.current())) == "a.txt" and t:cursor()[1] == 2
    end, { tries = 300, interval = 10, message = "a.txt never opened at line 2" })
  end)

  btv.test.it("shows a buffer's unsaved edits, following them", function(t)
    local dir = changed_repo()
    t:cmd("cd " .. dir)
    t:cmd("edit " .. btv.utils.joinpath(dir, "a.txt"))
    t:feed("4GccD<Esc>")
    t:cmd("GitDiffAll")
    view_lines(t, "+D")
    -- An edit in the main area shows up in the view.
    btv.layer.main()
    t:wait_for(function()
      return btv.utils.basename(btv.buf.name(btv.buf.current())) == "a.txt"
    end)
    t:feed("5GccE<Esc>")
    view_lines(t, "+E")
    -- And a file that wasn't changed appears once it is.
    t:cmd("write")
    t:cmd("edit " .. S.write(dir, "clean.txt", "x\n"))
    S.git(dir, "add", "clean.txt")
    S.git(dir, "commit", "-q", "-m", "clean", "--", "clean.txt")
    t:feed("ccy<Esc>")
    view_lines(t, "M clean.txt   +1 -1")
  end)

  btv.test.it("merges nearby hunks and cuts context to git.diff_context", function(t)
    local dir = S.repo()
    local text = {}
    for i = 1, 20 do
      text[i] = "l" .. i
    end
    S.write(dir, "f.txt", table.concat(text, "\n") .. "\n")
    S.git(dir, "add", "f.txt")
    S.git(dir, "commit", "-q", "-m", "f")
    text[3], text[6], text[18] = "THREE", "SIX", "EIGHTEEN"
    S.write(dir, "f.txt", table.concat(text, "\n") .. "\n")
    btv.o["git.diff_context"] = 1
    t:cmd("cd " .. dir)
    t:cmd("GitDiffAll")
    local lines = view_lines(t, "+EIGHTEEN")
    expect({ table.unpack(lines, 3) }).to_equal({
      "M f.txt   +3 -3",
      "@@ -2,6 +2,6 @@",
      " l2",
      "-l3",
      "+THREE",
      " l4",
      " l5",
      "-l6",
      "+SIX",
      " l7",
      "@@ -17,3 +17,3 @@",
      " l17",
      "-l18",
      "+EIGHTEEN",
      " l19",
    })
  end)

  btv.test.it("]c / [c and ]f / [f move between changes and files; q closes", function(t)
    local dir = changed_repo()
    t:cmd("cd " .. dir)
    t:cmd("GitDiffAll")
    view_lines(t, "+fresh")
    local win = diffall.state().view:winid()
    btv.win.set_cursor(win, 1, 0)
    t:feed("]c")
    expect(btv.cursor.get(win)[1]).to_be(4)
    t:feed("]f")
    expect(btv.cursor.get(win)[1]).to_be(14)
    t:feed("[f")
    expect(btv.cursor.get(win)[1]).to_be(3)
    t:feed("q")
    t:wait_for(function()
      return diffall.state() == nil
    end)
  end)

  btv.test.it("leaves untracked files out with git.untracked_changes off", function(t)
    local dir = changed_repo()
    btv.o["git.untracked_changes"] = false
    t:cmd("cd " .. dir)
    t:cmd("GitDiffAll")
    local lines = view_lines(t, "D c.txt   +0 -1")
    expect(btv.tbl.contains(lines, "? new.txt   +1 -0")).to_be(false)
    expect(lines[1]).to_equal("3 changed files against HEAD   +3 -2")
  end)

  btv.test.it(
    "opens in a tab with git.diff_all_place = tab, and fails loud on a bad place",
    function(t)
      local dir = changed_repo()
      t:cmd("cd " .. dir)
      btv.o["git.diff_all_place"] = "tab"
      local tabs = #btv.tabpage.list()
      t:cmd("GitDiffAll")
      view_lines(t)
      expect(#btv.tabpage.list()).to_be(tabs + 1)
      diffall.close()
      btv.o["git.diff_all_place"] = "middle"
      local ok, err = pcall(btv.await, diffall.open())
      expect(ok).to_be(false)
      expect(tostring(err):find("must be right, left, top, bottom or tab", 1, true) ~= nil).to_be(
        true
      )
    end
  )

  btv.test.it("says so outside a repository, and when nothing changed", function(t)
    local ok, err = pcall(btv.await, diffall.open({ dir = btv.test.tempdir() }))
    expect(ok).to_be(false)
    expect(tostring(err):find("not in a git repository", 1, true) ~= nil).to_be(true)
    local dir = S.repo()
    S.write(dir, "f.txt", "x\n")
    S.git(dir, "add", "f.txt")
    S.git(dir, "commit", "-q", "-m", "f")
    t:cmd("cd " .. dir)
    t:cmd("GitDiffAll")
    expect(view_lines(t, "No changes against HEAD")).to_equal({ "No changes against HEAD" })
  end)

  btv.test.it("shows a new file being typed as untracked, unless they're left out", function(t)
    local dir = changed_repo()
    t:cmd("cd " .. dir)
    t:cmd("GitDiffAll")
    view_lines(t, "+fresh")
    local view_win = diffall.state().view:winid()
    btv.layer.main()
    t:wait_for(function()
      return btv.win.current() ~= view_win
    end)
    t:cmd("edit " .. btv.utils.joinpath(dir, "brand.txt"))
    t:feed("inew text<Esc>")
    view_lines(t, "? brand.txt   +1 -0")
    -- With untracked files left out, a new one typed into stays out too.
    btv.o["git.untracked_changes"] = false
    t:cmd("edit " .. btv.utils.joinpath(dir, "other.txt"))
    t:feed("iother<Esc>")
    t:feed("ccother!<Esc>")
    btv.await(btv.promise.delay(diffall.REFRESH_MS * 3))
    t:idle()
    local lines = btv.buf.lines(diffall.state().view:bufnr(), 0, -1, false)
    for _, l in ipairs(lines) do
      expect(l:find("other.txt", 1, true)).to_be_nil()
    end
  end)

  btv.test.it("shows a file edited only in its buffer, clean on disk", function(t)
    local dir = S.repo()
    S.write(dir, "f.txt", "a\nb\n")
    S.git(dir, "add", "f.txt")
    S.git(dir, "commit", "-q", "-m", "f")
    t:cmd("edit " .. btv.utils.joinpath(dir, "f.txt"))
    t:feed("ggccA<Esc>")
    t:cmd("GitDiffAll")
    local lines = view_lines(t, "M f.txt   +1 -1")
    expect(btv.tbl.contains(lines, "+A")).to_be(true)
  end)

  btv.test.it("stands a file's heading for its diff past the view's row budget", function(t)
    local dir = changed_repo()
    local budget = diffall.MAX_ROWS
    diffall.MAX_ROWS = 14
    local ok, err = pcall(function()
      t:cmd("cd " .. dir)
      t:cmd("GitDiffAll")
      local lines = view_lines(t, "? new.txt   +1 -0")
      expect(
        table
          .concat(lines, "\n")
          :find("A b.txt   +1 -0\n  ⋯ 2 lines of diff left out (d shows them)", 1, true)
          ~= nil
      ).to_be(true)
      expect(btv.tbl.contains(lines, "+B")).to_be(true)
    end)
    diffall.MAX_ROWS = budget
    assert(ok, err)
  end)

  btv.test.it("cuts a huge file's diff short, saying how much is left", function(t)
    local dir = S.repo()
    S.write(dir, "f.txt", "x\n")
    S.git(dir, "add", "f.txt")
    S.git(dir, "commit", "-q", "-m", "f")
    local big = {}
    for i = 1, 5000 do
      big[i] = "line " .. i
    end
    S.write(dir, "f.txt", table.concat(big, "\n") .. "\n")
    t:cmd("cd " .. dir)
    t:cmd("GitDiffAll")
    local lines = view_lines(t)
    t:wait_for(function()
      lines = btv.buf.lines(diffall.state().view:bufnr(), 0, -1, false)
      return #lines > 10
    end)
    expect(#lines < diffall.MAX_FILE_ROWS + 10).to_be(true)
    expect(lines[#lines]:find("more lines", 1, true) ~= nil).to_be(true)
  end)
end)
