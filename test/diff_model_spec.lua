-- The diff model, pure: lines from two versions and git's hunks, context, layouts.

local model = require("bemtvi-git.diff.model")
local inline = require("bemtvi-git.diff.inline")

local expect = btv.test.expect

-- "<kind letter><old>,<new>:<text>" per line, for compact comparison.
local function shape(lines)
  local out = {}
  for _, l in ipairs(lines) do
    if l.gap then
      out[#out + 1] = "gap " .. l.gap
    elseif l.filler then
      out[#out + 1] = "filler"
    else
      out[#out + 1] = l.kind:sub(1, 1) .. l.old .. "," .. l.new .. ":" .. l.text
    end
  end
  return out
end

local function h(os, oc, ns, nc)
  return { old_start = os, old_count = oc, new_start = ns, new_count = nc }
end

btv.test.describe("diff model", function()
  btv.test.it("splits text into lines without a trailing empty one or CRs", function()
    expect(model.lines_of("a\r\nb\n")).to_equal({ "a", "b" })
    expect(model.lines_of("a\nb")).to_equal({ "a", "b" })
    expect(model.lines_of("")).to_equal({})
  end)

  btv.test.it(
    "builds every line from a change, an insertion at the top and a removal at the end",
    function()
      local old = { "a", "b", "c", "d" }
      local new = { "top", "a", "B", "c" }
      -- git -U0: +1 at the top (after line 0), b -> B, d removed at the end (before line 4).
      local lines = model.build(old, new, { h(0, 0, 1, 1), h(2, 1, 3, 1), h(4, 1, 4, 0) })
      expect(shape(lines)).to_equal({
        "a0,1:top",
        "n1,2:a",
        "d2,0:b",
        "a0,3:B",
        "n3,4:c",
        "d4,0:d",
      })
    end
  )

  btv.test.it("marks the changed characters of a removed and added pair", function()
    local lines = model.build({ "let x = 1" }, { "let y = 1" }, { h(1, 1, 1, 1) })
    expect(lines[1].spans).to_equal({ { 4, 5 } })
    expect(lines[2].spans).to_equal({ { 4, 5 } })
  end)

  btv.test.it("refuses hunks that don't fit the text", function()
    local ok, err = pcall(model.build, { "a", "b" }, { "a", "b" }, { h(1, 1, 2, 1) })
    expect(ok).to_equal(false)
    expect(tostring(err):find("doesn't match", 1, true) ~= nil).to_equal(true)
  end)

  btv.test.it("keeps context lines around changes and counts the rest as gaps", function()
    local old, new = {}, {}
    for i = 1, 10 do
      old[i] = "l" .. i
      new[i] = i == 5 and "L5" or "l" .. i
    end
    local lines = model.build(old, new, { h(5, 1, 5, 1) })
    expect(shape(model.visible(lines, 1))).to_equal({
      "gap 3",
      "n4,4:l4",
      "d5,0:l5",
      "a0,5:L5",
      "n6,6:l6",
      "gap 4",
    })
    expect(#model.visible(lines, nil)).to_equal(11)
  end)

  btv.test.it("lays a run of changes side by side with fillers on the shorter side", function()
    local lines = model.build({ "a", "b", "z" }, { "A", "B", "C", "z" }, { h(1, 2, 1, 3) })
    local panes = model.side_by_side(model.visible(lines, nil))
    expect(shape(panes[1])).to_equal({ "d1,0:a", "d2,0:b", "filler", "n3,4:z" })
    expect(shape(panes[2])).to_equal({ "a0,1:A", "a0,2:B", "a0,3:C", "n3,4:z" })
    expect(model.hunks(panes)).to_equal({ 1 })
    local first, last = model.run(panes, 2)
    expect({ first, last }).to_equal({ 1, 3 })
    expect(model.run(panes, 4)).to_equal(nil)
  end)

  btv.test.it("finds runs of changes as hunk starts", function()
    local old = { "a", "b", "c", "d", "e" }
    local new = { "A", "b", "c", "D", "e" }
    local lines = model.build(old, new, { h(1, 1, 1, 1), h(4, 1, 4, 1) })
    local panes = model.unified(model.visible(lines, nil))
    expect(model.hunks(panes)).to_equal({ 1, 5 })
    expect(model.row_of(panes[1], 0, 5)).to_equal(7)
  end)

  btv.test.it("bounds the character diff of huge lines", function()
    local was = inline.INLINE_CELL_LIMIT
    inline.INLINE_CELL_LIMIT = 4
    local spans = inline.inline("aXYZb", "aQRSb")
    inline.INLINE_CELL_LIMIT = was
    expect(spans.a).to_equal({ { 1, 4 } })
    expect(spans.b).to_equal({ { 1, 4 } })
  end)
end)
