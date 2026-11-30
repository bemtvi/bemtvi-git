-- `:GitDiffSplit`: the buffer beside the file at the diff base, lined up, as you edit.

local here = btv.utils.dirname(debug.getinfo(1, "S").source:sub(2))
local S = dofile(btv.utils.joinpath(here, "support.lua"))
local split = require("bemtvi-git.split")

require("bemtvi-git").setup({})

local expect = btv.test.expect

local CWD = btv.cwd()

local function numbered(n)
  local out = {}
  for i = 1, n do
    out[i] = "l" .. i
  end
  return table.concat(out, "\n") .. "\n"
end

-- A repo with `f.txt` (l1..ln) committed, opened in the editor.
local function open_file(t, n)
  local dir = S.repo()
  local path = S.write(dir, "f.txt", numbered(n))
  S.git(dir, "add", "f.txt")
  S.git(dir, "commit", "-q", "-m", "f")
  t:cmd("edit " .. path)
  return path, btv.buf.current()
end

-- The buffer's `virt_lines` fillers: `{ [buffer line] = count }` ("above" or "below").
local function fillers(buf)
  local out = {}
  for _, m in ipairs(btv.buf.extmarks(buf, -1, 0, -1, { details = true })) do
    local d = m[4]
    if d.virt_lines then
      out[#out + 1] = (m[2] + 1) .. (d.virt_lines_above and "^" or "v") .. #d.virt_lines
    end
  end
  table.sort(out)
  return out
end

local function view_of(win)
  return btv.win.call(win, btv.win.saveview)
end

local function base_is(t, want)
  local got
  local ok = pcall(function()
    t:wait_for(function()
      local s = split.state()
      got = s and s.base
      return got ~= nil and table.concat(got, "|") == table.concat(want, "|")
    end, { tries = 300, interval = 10 })
  end)
  if not ok then
    expect(got).to_equal(want)
  end
end

btv.test.describe(":GitDiffSplit", function()
  btv.test.before_each(function(t)
    split.close()
    t:cmd("silent! only!")
    btv.o["git.base"] = nil
    btv.o["git.merge_base"] = nil
  end)

  btv.test.after_each(function(t)
    split.close()
    t:cmd("silent! tabonly!")
    t:cmd("silent! only!")
    t:cmd("enew!")
    t:cmd("cd " .. CWD)
  end)

  btv.test.it("lines the base up with the buffer, fillers on both sides", function(t)
    local _, buf = open_file(t, 12)
    -- Change l3, delete l6, add a line after l9: unsaved.
    t:feed("3GccTHREE<Esc>6Gdd8Goadded<Esc>gg")
    t:cmd("GitDiffSplit")
    base_is(t, { "l1", "l2", "l3", "l4", "l5", "l6", "l7", "l8", "l9", "", "l10", "l11", "l12" })
    local s = split.state()
    -- The buffer keeps the focus and its text; the base is a second window.
    expect(btv.win.current()).to_equal(s.left)
    expect(btv.win.buf(s.left)).to_equal(buf)
    expect(#btv.win.list()).to_equal(2)
    expect(btv.buf.lines(buf, 0, 3, false)).to_equal({ "l1", "l2", "THREE" })
    -- Opposite the base's l6, one filler above the buffer's l7 (its line 6).
    expect(fillers(buf)).to_equal({ "6^1" })
    -- Neither window wraps or slides while lined up.
    expect(btv.wo[s.left].wrap).to_equal(false)
    expect(btv.wo[s.view:winid()].wrap).to_equal(false)
  end)

  btv.test.it("marks the buffer's changed characters over its change-mark tint", function(t)
    local _, buf = open_file(t, 5)
    t:feed("2GA new<Esc>") -- l2 -> "l2 new": added text to mark on the buffer side
    t:cmd("GitDiffSplit")
    t:wait_for(split.state)
    -- On the buffer's line 2: the change marks' tint and the changed characters.
    local tint, text
    t:wait_for(function()
      tint, text = nil, nil
      for _, m in ipairs(btv.buf.extmarks(buf, -1, 0, -1, { details = true })) do
        local d = m[4]
        if m[2] == 1 and d.line_hl_group == "GitChangesChangeLine" then
          tint = d.priority
        elseif m[2] == 1 and d.hl_group == "GitDiffAddText" then
          text = d.priority
        end
      end
      return tint ~= nil and text ~= nil
    end)
    -- A line background outranks the background of a span below it in priority, so the
    -- tint has to sit under the changed characters (and over the syntax colours).
    expect(text > tint).to_be(true)
    expect(tint > 100).to_be(true)
  end)

  btv.test.it("follows the edits as you type", function(t)
    local _, buf = open_file(t, 5)
    t:cmd("GitDiffSplit")
    base_is(t, { "l1", "l2", "l3", "l4", "l5" })
    t:feed("ggOtop<Esc>")
    base_is(t, { "", "l1", "l2", "l3", "l4", "l5" })
    t:feed("Gdd")
    base_is(t, { "", "l1", "l2", "l3", "l4", "l5" })
    t:wait_for(function()
      -- The removed l5 was the last line: its filler is below the buffer's last one.
      return table.concat(fillers(buf), ",") == "5v1"
    end)
  end)

  btv.test.it("scrolls and moves the cursor together, by the line", function(t)
    local _, buf = open_file(t, 120)
    -- Ten lines removed in the middle: from there on, buffer line N is base row N + 10.
    t:feed("20G10ddgg")
    t:cmd("GitDiffSplit")
    t:wait_for(split.state)
    local s = split.state()
    local left, right = s.left, s.view:winid()
    expect(btv.buf.lines(buf, 19, 20, false)).to_equal({ "l30" })
    -- Scroll the buffer to its line 25 (l35): the base shows l35's row.
    btv.win.set_topline(left, 25)
    t:wait_for(function()
      return view_of(right).topline == 35
    end)
    -- Scroll the base two rows: the buffer follows to the line on that row.
    btv.win.set_current(right)
    t:wait_for(function()
      return btv.win.current() == right
    end)
    t:feed("<C-e><C-e>")
    t:wait_for(function()
      return view_of(right).topline == 37 and view_of(left).topline == 27
    end)
    -- The cursor too: buffer line 60 (l70) is on the base's row 70.
    btv.win.set_current(left)
    t:wait_for(function()
      return btv.win.current() == left
    end)
    t:feed("60G")
    t:wait_for(function()
      return view_of(right).lnum == 70
    end)
    -- And the ten removed lines stand as one run of fillers above the buffer's l30.
    expect(fillers(buf)).to_equal({ "20^10" })
    -- With l30 (line 20) on top, the buffer draws that run above it: the base starts at
    -- the run's first row, its l20.
    btv.win.set_topline(left, 20)
    t:wait_for(function()
      return view_of(right).topline == 20
    end)
    -- Scrolling the base down into the run skips past it (the buffer can't show part of
    -- it); scrolling back up lands on its start.
    btv.win.set_current(right)
    t:wait_for(function()
      return btv.win.current() == right
    end)
    t:feed("<C-e>")
    t:wait_for(function()
      return view_of(right).topline == 31 and view_of(left).topline == 21
    end)
    t:feed("<C-y>")
    t:wait_for(function()
      return view_of(right).topline == 20 and view_of(left).topline == 20
    end)
  end)

  btv.test.it("shows a new file as all fillers on the base side", function(t)
    local dir = S.repo()
    local path = S.write(dir, "new.txt", "a\nb\n")
    t:cmd("edit " .. path)
    t:cmd("GitDiffSplit")
    base_is(t, { "", "" })
  end)

  btv.test.it("closes with :GitDiffSplit or q, giving the buffer back as it was", function(t)
    local _, buf = open_file(t, 5)
    local left = btv.win.current()
    btv.wo[left].wrap = true
    t:feed("ggdd")
    t:cmd("GitDiffSplit")
    t:wait_for(split.state)
    expect(#fillers(buf)).to_equal(1)
    t:cmd("GitDiffSplit")
    t:wait_for(function()
      return split.state() == nil and #btv.win.list() == 1
    end)
    expect(fillers(buf)).to_equal({})
    expect(btv.wo[left].wrap).to_equal(true)
    expect(btv.buf.lines(buf, 0, 1, false)).to_equal({ "l2" })
    -- q in the base pane closes it too.
    t:cmd("GitDiffSplit")
    t:wait_for(split.state)
    btv.win.set_current(split.state().view:winid())
    t:wait_for(function()
      return btv.win.current() ~= left
    end)
    t:feed("q")
    t:wait_for(function()
      return split.state() == nil and #btv.win.list() == 1
    end)
    expect(fillers(buf)).to_equal({})
  end)

  btv.test.it("closes when the buffer is wiped from the base pane", function(t)
    local _, buf = open_file(t, 3)
    t:feed("ggdd")
    t:cmd("GitDiffSplit")
    t:wait_for(split.state)
    local view = split.state().view
    btv.win.set_current(view:winid())
    t:wait_for(function()
      return btv.win.current() == view:winid()
    end)
    t:cmd("bwipeout! " .. buf)
    t:wait_for(function()
      return split.state() == nil and view:winid() == nil
    end, { tries = 100, interval = 10, message = "the split outlived its buffer" })
  end)

  btv.test.it("backs the base's code fence with a line background", function(t)
    local dir = S.repo()
    local path = S.write(dir, "doc.md", "intro\n```lua\nlocal x = 1\n```\n")
    S.git(dir, "add", "doc.md")
    S.git(dir, "commit", "-q", "-m", "doc")
    t:cmd("edit " .. path)
    t:feed("ggOnew<Esc>")
    t:cmd("GitDiffSplit")
    t:wait_for(split.state)
    local vbuf = split.state().view:bufnr()
    local function fenced()
      local rows = {}
      for _, m in ipairs(btv.buf.extmarks(vbuf, -1, 0, -1, { details = true })) do
        if m[4].line_hl_group == "@markup.raw.block" then
          rows[#rows + 1] = m[2] + 1
        end
      end
      table.sort(rows)
      return table.concat(rows, ",")
    end
    -- Base rows: a filler opposite `new`, intro, then the fence's three lines.
    t:wait_for(function()
      return fenced() == "3,4,5"
    end)
  end)

  -- The base shows every line of the file, so painting each of its rows on every settled
  -- edit cost a big file seconds: its numbers, tints and colours are drawn for the rows
  -- on screen.
  btv.test.it("paints the rows on screen of a big base, not every row", function(t)
    local _, buf = open_file(t, 20000)
    t:feed("3Gdd")
    t:cmd("GitDiffSplit")
    t:wait_for(split.state, { tries = 400, interval = 10 })
    local marks = 0
    local real = btv.buf.set_extmark
    btv.buf.set_extmark = function(...)
      marks = marks + 1
      return real(...)
    end
    local ok, err = pcall(function()
      t:feed("ggccchanged<Esc>")
      btv.await(split.refresh())
    end)
    btv.buf.set_extmark = real
    assert(ok, err)
    expect(marks < 1000).to_be(true)
    -- And the rows on screen are drawn: numbers, and the removed line's tint and sign.
    local right = split.state().view:winid()
    btv.win.set_current(right)
    t:wait_for(function()
      local d = t:decor(3)
      return btv.win.current() == right
        and d
        and d.line_bg
        and d.sign
        and d.sign:find("-", 1, true)
        and (t:decor(1).gutter or ""):find("1", 1, true) ~= nil
    end, { tries = 300, interval = 10 })
    expect(btv.buf.line_count(buf)).to_equal(19999)
  end)

  btv.test.it("colours a base that didn't change without parsing it again", function(t)
    local dir = S.repo()
    local path = S.write(dir, "doc.md", "intro\n```lua\nlocal x = 1\n```\n")
    S.git(dir, "add", "doc.md")
    S.git(dir, "commit", "-q", "-m", "doc")
    t:cmd("edit " .. path)
    t:cmd("GitDiffSplit")
    t:wait_for(split.state)
    local parses = 0
    local real = btv.treesitter.highlight
    btv.treesitter.highlight = function(...)
      parses = parses + 1
      return real(...)
    end
    local ok, err = pcall(function()
      t:feed("ggOnew<Esc>")
      btv.await(split.refresh())
      t:feed("ggOnewer<Esc>")
      btv.await(split.refresh())
    end)
    btv.treesitter.highlight = real
    assert(ok, err)
    expect(parses).to_equal(0)
  end)

  -- A refresh asked for while an older one is still reading must win, even when the
  -- older one resolves first: else the base stays lined up with text the buffer no
  -- longer has.
  btv.test.it("shows the newest refresh when an older one resolves first", function(t)
    local refresh_ms = split.REFRESH_MS
    split.REFRESH_MS = 100000 -- only the refreshes asked for here
    local delay, restore = S.delay_diffs()
    local ok, err = pcall(function()
      local _, buf = open_file(t, 3)
      t:cmd("GitDiffSplit")
      base_is(t, { "l1", "l2", "l3" })
      t:feed("ggOA<Esc>")
      t:wait_for(function()
        return btv.buf.lines(buf, 0, 1, false)[1] == "A"
      end)
      delay(30)
      split.refresh()
      t:feed("ggOB<Esc>")
      t:wait_for(function()
        return btv.buf.lines(buf, 0, 1, false)[1] == "B"
      end)
      delay(150)
      local done = false
      split.refresh():next(function()
        done = true
      end)
      t:wait_for(function()
        return done
      end, { tries = 200, interval = 10 })
      base_is(t, { "", "", "l1", "l2", "l3" })
    end)
    restore()
    split.REFRESH_MS = refresh_ms
    if not ok then
      error(err, 0)
    end
  end)

  btv.test.it("splits the buffer's window, even when the focus moved meanwhile", function(t)
    local delay, restore = S.delay_diffs()
    local ok, err = pcall(function()
      local _, buf = open_file(t, 3)
      local win = btv.win.current()
      delay(300)
      t:cmd("GitDiffSplit")
      -- Another window takes the focus while the base is read.
      t:cmd("vnew")
      t:wait_for(function()
        return btv.win.current() ~= win
      end)
      t:wait_for(split.state, { tries = 200, interval = 10 })
      local s = split.state()
      expect(s.left).to_equal(win)
      expect(btv.win.buf(s.left)).to_equal(buf)
    end)
    restore()
    if not ok then
      error(err, 0)
    end
  end)
end)
