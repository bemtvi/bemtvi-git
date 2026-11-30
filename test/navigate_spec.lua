-- Moving between a buffer's changes: `]c` / `[c` and `:GitNextChange` / `:GitPrevChange`,
-- driven with real keys on a file in a real repo.

local here = btv.utils.dirname(debug.getinfo(1, "S").source:sub(2))
local S = dofile(btv.utils.joinpath(here, "support.lua"))
local hunks = require("bemtvi-git.hunks")

require("bemtvi-git").setup({})

local expect = btv.test.expect

local function row(t)
  return t:cursor()[1]
end

-- A committed file of lines a..j, opened and edited into three changes: line 2 changed,
-- the old line 5 removed (so the removal is marked on the line below it, now row 5), and
-- a line added after the old line 8 (now row 8). Returns once the marks are in.
local function edited(t)
  local dir = S.repo()
  local path = S.write(dir, "f.txt", "a\nb\nc\nd\ne\nf\ng\nh\ni\nj\n")
  S.git(dir, "add", "f.txt")
  S.git(dir, "commit", "-q", "-m", "f")
  t:cmd("edit " .. path)
  t:feed("2GccB<Esc>5Gdd7Goadded<Esc>")
  t:wait_for(function()
    local h = hunks.get(t:buf())
    return h and #h == 3
  end, { tries = 300, interval = 10, message = "the three changes were never marked" })
  t:feed("gg")
  return path
end

btv.test.describe("moving between changes", function()
  btv.test.it("]c and [c go to the next and previous change, and stop at either end", function(t)
    edited(t)
    t:feed("]c")
    expect(row(t)).to_be(2)
    expect(t:message()).to_equal("change 1/3")
    t:feed("]c")
    expect(row(t)).to_be(5)
    t:feed("]c")
    expect(row(t)).to_be(8)
    expect(t:message()).to_equal("change 3/3")
    t:feed("]c")
    expect(row(t)).to_be(8)
    expect(t:message()).to_equal("no next change")
    t:feed("[c")
    expect(row(t)).to_be(5)
    t:feed("[c[c")
    expect(row(t)).to_be(2)
    expect(t:message()).to_equal("no previous change")
  end)

  btv.test.it("take a count", function(t)
    edited(t)
    t:feed("2]c")
    expect(row(t)).to_be(5)
    t:feed("G2[c")
    expect(row(t)).to_be(5)
    -- More than there are: as far as they go.
    t:feed("gg9]c")
    expect(row(t)).to_be(8)
  end)

  btv.test.it("from inside a change, go to the next one, and back to its start", function(t)
    local dir = S.repo()
    local path = S.write(dir, "f.txt", "a\nb\nc\nd\ne\n")
    S.git(dir, "add", "f.txt")
    S.git(dir, "commit", "-q", "-m", "f")
    t:cmd("edit " .. path)
    t:feed("2GccB<Esc>jccC<Esc>")
    t:wait_for(function()
      local h = hunks.get(t:buf())
      return h and #h == 1
    end, { tries = 300, interval = 10 })
    t:feed("3G[c")
    expect(row(t)).to_be(2)
    t:feed("3G]c")
    expect(row(t)).to_be(3)
    expect(t:message()).to_equal("no next change")
  end)

  btv.test.it(":GitNextChange and :GitPrevChange move as ]c and [c do", function(t)
    edited(t)
    t:cmd("GitNextChange")
    expect(row(t)).to_be(2)
    t:cmd("GitNextChange")
    expect(row(t)).to_be(5)
    t:cmd("GitPrevChange")
    expect(row(t)).to_be(2)
  end)

  btv.test.it("say so in a buffer with no changes", function(t)
    local dir = S.repo()
    local path = S.write(dir, "f.txt", "a\nb\n")
    S.git(dir, "add", "f.txt")
    S.git(dir, "commit", "-q", "-m", "f")
    t:cmd("edit " .. path)
    t:wait_for(function()
      return hunks._tracked(t:buf()) and hunks.get(t:buf()) ~= nil
    end, { tries = 300, interval = 10 })
    t:feed("]c")
    expect(row(t)).to_be(1)
    expect(t:message()).to_equal("no changes")
    -- Nor does a file outside any repository have any.
    t:cmd("edit " .. S.write(btv.test.tempdir(), "loose.txt", "x\n"))
    t:feed("]c")
    expect(t:message()).to_equal("no changes")
  end)
end)
