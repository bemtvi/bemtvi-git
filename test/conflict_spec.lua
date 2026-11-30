-- `:GitConflict`: a real merge conflict's sides over the result, resolved with keys.

local here = btv.utils.dirname(debug.getinfo(1, "S").source:sub(2))
local S = dofile(btv.utils.joinpath(here, "support.lua"))
local conflict = require("bemtvi-git.conflict")

require("bemtvi-git").setup({})

local expect = btv.test.expect

local CWD = btv.cwd()

-- A repo where merging `feature` into `main` conflicts twice in `f.txt`, left mid-merge
-- with the file open. Returns the file's path.
local function conflicted(t)
  local dir = S.repo()
  local base = "head\nA\nm1\nm2\nm3\nm4\nB\ntail\n"
  local path = S.write(dir, "f.txt", base)
  S.git(dir, "add", "f.txt")
  S.git(dir, "commit", "-q", "-m", "base")
  S.git(dir, "checkout", "-q", "-b", "feature")
  S.write(dir, "f.txt", (base:gsub("\nA\n", "\nA theirs\n"):gsub("\nB\n", "\nB theirs\n")))
  S.git(dir, "commit", "-q", "-am", "theirs")
  S.git(dir, "checkout", "-q", "main")
  S.write(dir, "f.txt", (base:gsub("\nA\n", "\nA ours\n"):gsub("\nB\n", "\nB ours\n")))
  S.git(dir, "commit", "-q", "-am", "ours")
  -- The merge stops on the conflicts, which is the state under test.
  local merge = S.try_git(dir, "merge", "-q", "feature")
  if merge.code == 0 then
    error("the merge didn't conflict", 0)
  end
  t:cmd("edit " .. path)
  t:wait_for(function()
    return btv.buf.lines(0, 0, -1, false)[2] == "<<<<<<< HEAD"
  end)
  return path, btv.buf.current()
end

local function shown()
  local s = conflict.state()
  return s and s.shown and s
end

local function row()
  return btv.win.call(btv.win.current(), btv.win.saveview).lnum
end

btv.test.describe(":GitConflict", function()
  btv.test.before_each(function()
    conflict.close()
  end)

  btv.test.after_each(function(t)
    conflict.close()
    t:cmd("silent! tabonly!")
    t:cmd("silent! only!")
    t:cmd("enew!")
    t:cmd("cd " .. CWD)
  end)

  btv.test.it("shows ours and theirs over the result, at the first conflict", function(t)
    conflicted(t)
    t:cmd("GitConflict")
    t:wait_for(shown)
    local s = conflict.state()
    expect(s.panes[1]).to_equal({ "head", "A ours", "m1", "m2", "m3", "m4", "B ours", "tail" })
    expect(s.panes[2]).to_equal({ "head", "A theirs", "m1", "m2", "m3", "m4", "B theirs", "tail" })
    expect(s.panes[3][2]).to_equal("conflict 1: co ours, ct theirs, cb both")
    expect(#conflict._views()).to_equal(3)
    expect(row()).to_equal(2)
    -- The ours side is tinted and signed, the result's placeholder row tinted.
    local d = t:decor(2) or {}
    expect(d.line_bg ~= nil).to_equal(true)
  end)

  btv.test.it("co / ct / cb write the choice into the buffer, u takes it back", function(t)
    local path, buf = conflicted(t)
    t:cmd("GitConflict")
    t:wait_for(shown)
    t:feed("co")
    t:wait_for(function()
      local s = shown()
      return s and s.choices[1] == "ours"
    end)
    t:wait_for(function()
      return btv.buf.lines(buf, 0, 2, false)[2] == "A ours"
    end)
    expect(t:message()).to_equal("conflict 1 resolved, 1 open")
    expect(conflict.state().panes[3][2]).to_equal("A ours")
    -- A resolved conflict can only be undone.
    t:feed("ct")
    t:wait_for(function()
      return t:message() == "this conflict is resolved: u undoes it first"
    end)
    t:feed("u")
    t:wait_for(function()
      return btv.buf.lines(buf, 0, 2, false)[2] == "<<<<<<< HEAD"
    end)
    expect(conflict.state().choices[1]).to_equal(nil)
    -- Both, ours first, in the second conflict, which ]c reaches.
    t:feed("]c")
    t:wait_for(function()
      return row() == conflict.state().regions[2].first
    end)
    t:feed("cb")
    t:wait_for(function()
      local l = btv.buf.lines(buf, 0, -1, false)
      return l[#l - 2] == "B ours" and l[#l - 1] == "B theirs"
    end)
    -- Nothing is saved: the file on disk still has its markers.
    expect(btv.bo[buf].modified).to_equal(true)
    local disk = btv.await(btv.fs.read_text(path))
    expect(disk:find("<<<<<<< HEAD", 1, true) ~= nil).to_equal(true)
  end)

  btv.test.it("u off a resolved conflict undoes the last choice, and goes there", function(t)
    local _, buf = conflicted(t)
    t:cmd("GitConflict")
    t:wait_for(shown)
    t:feed("co")
    t:wait_for(function()
      local s = shown()
      return s and s.choices[1] == "ours"
    end)
    -- On the second, still open, conflict: u takes back the first one's choice.
    t:feed("]c")
    t:wait_for(function()
      return row() == conflict.state().regions[2].first
    end)
    t:feed("u")
    t:wait_for(function()
      return btv.buf.lines(buf, 0, 2, false)[2] == "<<<<<<< HEAD"
        and row() == conflict.state().regions[1].first
    end)
    expect(t:message()).to_equal("conflict 1 is open again, 2 open")
    t:feed("u")
    t:wait_for(function()
      return t:message() == "no choice to undo"
    end)
  end)

  btv.test.it("]c and [c visit only the open conflicts, and say when there are none", function(t)
    conflicted(t)
    t:cmd("GitConflict")
    t:wait_for(shown)
    t:feed("co")
    t:wait_for(function()
      local s = shown()
      return s and s.choices[1] == "ours"
    end)
    t:feed("gg]c")
    t:wait_for(function()
      return row() == conflict.state().regions[2].first
    end)
    t:feed("[c")
    t:wait_for(function()
      return t:message() == "no prev open conflict"
    end)
    t:feed("ct")
    t:wait_for(function()
      return t:message() == "all conflicts resolved: :w the file, then git add it"
    end)
    t:feed("]c")
    t:wait_for(function()
      return t:message() == "no open conflicts"
    end)
  end)

  btv.test.it("reads the conflicts again when the buffer is edited elsewhere", function(t)
    local _, buf = conflicted(t)
    t:cmd("GitConflict")
    t:wait_for(shown)
    -- Resolve the first by hand in the buffer: delete its five marker-block lines and
    -- type a line of our own, from the file's own tab.
    t:cmd("tabprevious")
    t:wait_for(function()
      return btv.buf.current() == buf
    end)
    t:feed("2G6ddOmine<Esc>")
    t:cmd("tabnext")
    t:wait_for(function()
      local s = shown()
      return s and #s.regions == 1 and s.panes[1][2] == "mine"
    end)
  end)

  btv.test.it("reads the buffer once a burst of edits settles, from the file's tab", function(t)
    local model = require("bemtvi-git.conflict.model")
    local _, buf = conflicted(t)
    t:cmd("GitConflict")
    t:wait_for(shown)
    t:cmd("tabprevious")
    t:wait_for(function()
      return btv.buf.current() == buf
    end)
    local real = model.parse
    local parses = 0
    model.parse = function(...)
      parses = parses + 1
      return real(...)
    end
    local ok, err = pcall(function()
      t:feed("G")
      for _ = 1, 5 do
        t:feed("Ax<Esc>")
      end
      -- Read again while its tab is not the one on screen.
      t:wait_for(function()
        local s = shown()
        return s and s.panes[3][#s.panes[3]] == "tailxxxxx"
      end)
      t:idle()
    end)
    model.parse = real
    if not ok then
      error(err, 0)
    end
    expect(parses).to_equal(1)
  end)

  btv.test.it("q closes every pane; <CR> opens the file at the result's line", function(t)
    local _, buf = conflicted(t)
    local tabs = #btv.tabpage.list()
    t:cmd("GitConflict")
    t:wait_for(shown)
    expect(#btv.tabpage.list()).to_equal(tabs + 1)
    t:feed("q")
    t:wait_for(function()
      return conflict.state() == nil and #btv.tabpage.list() == tabs
    end)
    t:cmd("GitConflict")
    t:wait_for(shown)
    t:feed("G<CR>")
    -- The last row is the file's last line, past both open marker blocks.
    local last = #btv.buf.lines(buf, 0, -1, false)
    t:wait_for(function()
      return conflict.state() == nil and btv.buf.current() == buf and row() == last
    end)
  end)

  btv.test.it("opens from the changed-files picker with <C-o> on a conflicted file", function(t)
    local path = conflicted(t)
    t:cmd("enew")
    t:cmd("cd " .. btv.utils.dirname(path))
    t:cmd("GitChanges")
    t:wait_for(function()
      return btv._picker ~= nil and #(btv._picker.items or {}) > 0
    end)
    t:feed("<C-o>")
    t:wait_for(function()
      local s = shown()
      return s and btv.buf.name(s.buf) == path
    end)
  end)

  btv.test.it("from the picker, waits for a file whose text is read later", function(t)
    -- A daemon session names the new buffer at once and fills it when the bytes land,
    -- with `BufReadPost`. A `BufReadCmd` that fills it later does the same, locally.
    local path, buf = conflicted(t)
    local text = btv.buf.lines(buf, 0, -1, false)
    t:cmd("enew")
    t:cmd("bwipeout! " .. buf)
    local id = btv.autocmd.create("BufReadCmd", {
      pattern = path,
      callback = function(a)
        btv.timer(function()
          btv.buf.set_lines(a.buf, 0, -1, false, text):next(function()
            btv.autocmd.exec("BufReadPost", { buffer = a.buf })
          end)
        end, 50)
        return true
      end,
    })
    local ok, err = pcall(function()
      t:cmd("cd " .. btv.utils.dirname(path))
      t:cmd("GitChanges")
      t:wait_for(function()
        return btv._picker ~= nil and #(btv._picker.items or {}) > 0
      end)
      t:feed("<C-o>")
      t:wait_for(function()
        local s = shown()
        return s and btv.buf.name(s.buf) == path
      end)
    end)
    btv.autocmd.del(id)
    if not ok then
      error(err, 0)
    end
  end)

  btv.test.it("tints a side's lines above their syntax colours", function(t)
    btv.hl.define(0, "@markup.raw", { fg = "#a0a0a0", bg = "#303030" })
    local dir = btv.test.tempdir()
    local path = S.write(
      dir,
      "doc.md",
      "keep `same`\n<<<<<<< HEAD\nours `a`\n=======\ntheirs `b`\n>>>>>>> other\n"
    )
    t:cmd("edit " .. path)
    t:cmd("GitConflict")
    t:wait_for(shown)
    local buf = conflict._views()[1]:bufnr()
    local tint, syntax = 0, 0
    t:wait_for(function()
      tint, syntax = 0, 0
      for _, m in ipairs(btv.buf.extmarks(buf, -1, 0, -1, { details = true })) do
        local d = m[4]
        if m[2] ~= 1 then -- only row 2, the ours side's line
          d = {}
        end
        if d.line_hl_group then
          tint = math.max(tint, d.priority)
        elseif d.hl_group and d.hl_group:sub(1, 1) == "@" then
          syntax = math.max(syntax, d.priority)
        end
      end
      return syntax > 0
    end)
    expect(tint > syntax).to_be(true)
  end)

  btv.test.it("says so on a buffer with no conflict markers", function(t)
    t:cmd("enew")
    btv.buf.set_lines(0, 0, -1, false, { "nothing", "here" })
    local ok, err = pcall(btv.await, conflict.open(0))
    expect(ok).to_equal(false)
    expect(tostring(err):find("no conflict markers", 1, true) ~= nil).to_equal(true)
  end)
end)

btv.test.describe(":GitConflict failures", function()
  btv.test.it("says a failure once, with no unhandled-rejection report", function(t)
    t:cmd("enew!")
    btv.buf.set_lines(0, 0, -1, false, { "nothing", "here" })
    local said = {}
    local real_btv, real_vim = btv.notify, vim.notify
    local function capture(msg)
      said[#said + 1] = tostring(msg)
    end
    btv.notify, vim.notify = capture, capture
    local ok, err = pcall(function()
      t:cmd("GitConflict")
      t:wait_for(function()
        return #said > 0
      end)
      -- Room for a late unhandled-rejection report.
      btv.await(btv.promise.delay(100))
    end)
    btv.notify, vim.notify = real_btv, real_vim
    if not ok then
      error(err, 0)
    end
    expect(said).to_equal({ "bemtvi-git: no conflict markers in this buffer" })
  end)
end)

btv.test.describe(":GitConflict line endings", function()
  btv.test.after_each(function(t)
    conflict.close()
    t:cmd("silent! tabonly!")
    t:cmd("silent! only!")
    t:cmd("enew!")
  end)

  btv.test.it("reads CRLF markers in a file of mixed line endings", function(t)
    -- git writes the markers with the CRLF of the lines around them; a file whose other
    -- lines end in LF keeps the CR on those lines in the buffer.
    local dir = btv.test.tempdir()
    local path = S.write(
      dir,
      "mixed.txt",
      "lf line\nkeep\r\n<<<<<<< HEAD\r\nours\r\n=======\r\ntheirs\r\n>>>>>>> other\r\n"
    )
    t:cmd("edit " .. path)
    t:wait_for(function()
      return #btv.buf.lines(0, 0, -1, false) >= 7
    end)
    local buf = btv.buf.current()
    t:cmd("GitConflict")
    t:wait_for(shown)
    local s = conflict.state()
    expect(#s.regions).to_equal(1)
    t:feed("ct")
    t:wait_for(function()
      local l = btv.buf.lines(buf, 0, -1, false)
      return #l == 3 and l[3]:sub(1, 6) == "theirs"
    end)
  end)
end)

btv.test.describe(":GitConflict and its buffer", function()
  btv.test.after_each(function(t)
    conflict.close()
    t:cmd("silent! tabonly!")
    t:cmd("silent! only!")
    t:cmd("enew!")
    t:cmd("cd " .. CWD)
  end)

  btv.test.it("a choice the buffer refuses leaves the conflict open", function(t)
    local _, buf = conflicted(t)
    t:cmd("GitConflict")
    t:wait_for(shown)
    btv.bo[buf].modifiable = false
    local ok = pcall(conflict.choose, "ours")
    btv.bo[buf].modifiable = true
    expect(ok).to_equal(false)
    expect(conflict.state().choices[1]).to_equal(nil)
    expect(conflict.state().regions[1].resolved).to_equal(false)
    -- And the view still takes the choice once the buffer does.
    t:feed("co")
    t:wait_for(function()
      return btv.buf.lines(buf, 0, 2, false)[2] == "A ours"
    end)
    expect(conflict.state().choices[1]).to_equal("ours")
  end)

  btv.test.it("opened twice at once, leaves one view", function(t)
    local _, buf = conflicted(t)
    local tabs = #btv.tabpage.list()
    local first = conflict.open(buf)
    conflict.open(buf)
    t:wait_for(shown)
    t:idle()
    expect(#btv.tabpage.list()).to_equal(tabs + 1)
    -- The first, superseded, ends quietly rather than failing as never mounted.
    local ok, err = pcall(btv.await, first)
    expect({ ok, err }).to_equal({ true, nil })
  end)

  btv.test.it("closes when the conflicted buffer is wiped", function(t)
    local _, buf = conflicted(t)
    t:cmd("GitConflict")
    t:wait_for(shown)
    local views = conflict._views()
    t:cmd("bwipeout! " .. buf)
    t:wait_for(function()
      return conflict.state() == nil
    end)
    for _, view in ipairs(views) do
      expect(view:winid()).to_equal(nil)
    end
  end)
end)
