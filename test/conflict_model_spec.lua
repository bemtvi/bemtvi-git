-- The conflict model, pure: markers to segments, the three panes, the result.

local model = require("bemtvi-git.conflict.model")

local expect = btv.test.expect

local FILE = {
  "head",
  "<<<<<<< HEAD",
  "ours 1",
  "ours 2",
  "=======",
  "theirs 1",
  ">>>>>>> feature",
  "middle",
  "<<<<<<< HEAD",
  "=======",
  "theirs only",
  ">>>>>>> feature",
  "tail",
}

-- "<kind>:<text>" per row.
local function shape(rows)
  local out = {}
  for i, r in ipairs(rows) do
    out[i] = r.kind .. ":" .. r.text
  end
  return out
end

btv.test.describe("conflict model", function()
  btv.test.it("parses common lines and conflicts with their sides and labels", function()
    local segs = model.parse(FILE)
    expect(#segs).to_equal(5)
    expect(segs[1].common).to_equal({ "head" })
    local c = segs[2].conflict
    expect(c.ours).to_equal({ "ours 1", "ours 2" })
    expect(c.theirs).to_equal({ "theirs 1" })
    expect(c.ours_label).to_equal("HEAD")
    expect(c.theirs_label).to_equal("feature")
    expect(#c.raw).to_equal(6)
    expect(segs[4].conflict.ours).to_equal({})
    expect(model.result(segs, {})).to_equal(FILE)
  end)

  btv.test.it("parses the diff3 style's base section", function()
    local segs = model.parse({ "<<<<<<< a", "x", "||||||| base", "o", "=======", "y", ">>>>>>> b" })
    local c = segs[1].conflict
    expect(c.ours).to_equal({ "x" })
    expect(c.base).to_equal({ "o" })
    expect(c.theirs).to_equal({ "y" })
  end)

  btv.test.it("leaves a ======= outside a conflict alone", function()
    local segs = model.parse({ "Title", "=======", "text" })
    expect(#segs).to_equal(1)
    expect(segs[1].common).to_equal({ "Title", "=======", "text" })
  end)

  btv.test.it("reads markers longer than 7, as conflict-marker-size makes them", function()
    -- A file whose text has 7-character marker lines gets longer markers from git.
    local segs = model.parse({
      "Title",
      "=======",
      "<<<<<<<<<< HEAD",
      "x",
      "=======",
      "==========",
      "y",
      ">>>>>>>>>> b",
    })
    expect(#segs).to_equal(2)
    expect(segs[1].common).to_equal({ "Title", "=======" })
    local c = segs[2].conflict
    expect(c.ours).to_equal({ "x", "=======" })
    expect(c.theirs).to_equal({ "y" })
    expect(c.theirs_label).to_equal("b")
  end)

  btv.test.it(
    "leaves a longer marker-like line alone in a file of 7-character conflicts",
    function()
      -- A markdown rule or a test fixture: text, not a conflict that never ends.
      local segs = model.parse({
        "<<<<<<<<<<",
        "note",
        "<<<<<<< HEAD",
        "x",
        "=======",
        "y",
        ">>>>>>> b",
      })
      expect(#segs).to_equal(2)
      expect(segs[1].common).to_equal({ "<<<<<<<<<<", "note" })
      expect(segs[2].conflict.ours).to_equal({ "x" })
      expect(segs[2].conflict.theirs).to_equal({ "y" })
    end
  )

  btv.test.it("reads conflict-marker-size markers past a 7-character line in the text", function()
    local segs = model.parse({
      "<<<<<<< not a conflict",
      "<<<<<<<<< HEAD",
      "x",
      "=========",
      "y",
      ">>>>>>>>> b",
    })
    expect(#segs).to_equal(2)
    expect(segs[1].common).to_equal({ "<<<<<<< not a conflict" })
    expect(segs[2].conflict.theirs_label).to_equal("b")
  end)

  btv.test.it("keeps a recursive merge's longer inner markers in the base", function()
    local segs = model.parse({
      "<<<<<<< a",
      "x",
      "||||||| merged common ancestors",
      "<<<<<<<<< Temporary merge branch 1",
      "p",
      "=========",
      "q",
      ">>>>>>>>> Temporary merge branch 2",
      "=======",
      "y",
      ">>>>>>> b",
    })
    local c = segs[1].conflict
    expect(#c.base).to_equal(5)
    expect(c.theirs).to_equal({ "y" })
  end)

  btv.test.it("refuses a nested, unterminated or out-of-order conflict", function()
    for _, lines in ipairs({
      { "<<<<<<< a", "<<<<<<< b", "=======", ">>>>>>> c" },
      { "<<<<<<< a", "x", "=======" },
      { "<<<<<<< a", "x", ">>>>>>> b" },
    }) do
      local ok = pcall(model.parse, lines)
      expect(ok).to_equal(false)
    end
  end)

  btv.test.it("makes the result from the choices", function()
    local segs = model.parse(FILE)
    local result = model.result(segs, { "theirs", "both_theirs_first" })
    expect(result).to_equal({ "head", "theirs 1", "middle", "theirs only", "tail" })
    expect({ model.span(segs, { "theirs" }, 2) }).to_equal({ 4, 4 })
    expect({ model.span(segs, {}, 1) }).to_equal({ 2, 6 })
  end)

  btv.test.it("lays out three panes row for row, with fillers and a marker row", function()
    local segs = model.parse(FILE)
    local p = model.panes(segs, {})
    expect(shape(p.ours)).to_equal({
      "common:head",
      "ours:ours 1",
      "ours:ours 2",
      "common:middle",
      "none:",
      "common:tail",
    })
    expect(shape(p.theirs)).to_equal({
      "common:head",
      "theirs:theirs 1",
      "none:",
      "common:middle",
      "theirs:theirs only",
      "common:tail",
    })
    expect(shape(p.result)).to_equal({
      "common:head",
      "marker:conflict 1: co ours, ct theirs, cb both",
      "none:",
      "common:middle",
      "marker:conflict 2: co ours, ct theirs, cb both",
      "common:tail",
    })
    expect(p.regions).to_equal({
      { first = 2, last = 3, resolved = false },
      { first = 5, last = 5, resolved = false },
    })
    -- The ours pane numbers its own version's lines: tail is its 5th line. The result
    -- numbers the file's, where both open marker blocks still are: tail is line 13.
    expect(p.ours[6].number).to_equal(5)
    expect(p.result[6].number).to_equal(13)
  end)

  btv.test.it("grows a conflict's rows to fit both sides chosen", function()
    local segs = model.parse(FILE)
    local p = model.panes(segs, { "both" })
    expect(shape(p.result)).to_equal({
      "common:head",
      "ours:ours 1",
      "ours:ours 2",
      "theirs:theirs 1",
      "common:middle",
      "marker:conflict 2: co ours, ct theirs, cb both",
      "common:tail",
    })
    expect(shape(p.ours)[4]).to_equal("none:")
    expect(p.regions[1]).to_equal({ first = 2, last = 4, resolved = true })
    -- Conflict 2's four marker lines are still in the file before tail.
    expect(p.result[7].number).to_equal(10)
  end)
end)
