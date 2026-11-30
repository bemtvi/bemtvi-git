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

  btv.test.it("bounds the diff of huge lines", function()
    local was = inline.INLINE_CELL_LIMIT
    inline.INLINE_CELL_LIMIT = 4
    local spans = inline.inline("a x y z b", "a q r s b")
    inline.INLINE_CELL_LIMIT = was
    -- Past the cap the whole differing middle is one change.
    expect(spans.a).to_equal({ { 2, 7 } })
    expect(spans.b).to_equal({ { 2, 7 } })
  end)

  btv.test.it("marks changed words whole, not stray matching letters", function()
    -- A character LCS kept `r`, `e`, `t` of `return` inside `result`.
    local spans = inline.inline("  return count", "  result total")
    expect(spans.a).to_equal({ { 2, 14 } })
    expect(spans.b).to_equal({ { 2, 14 } })
  end)

  btv.test.it("refines a word replaced by a near twin to its characters", function()
    local spans = inline.inline("local count = 1", "local counts = 1")
    expect(spans.a).to_equal({})
    expect(spans.b).to_equal({ { 11, 12 } })
    -- Different words are marked whole.
    spans = inline.inline("x = count", "x = total")
    expect(spans.a).to_equal({ { 4, 9 } })
  end)

  btv.test.it("joins marks with only a space or one punctuation character between", function()
    local spans = inline.inline("call(a, b)", "call(x, y)")
    -- `a` and `b` changed with `, ` (two characters) between: two marks.
    expect(spans.a).to_equal({ { 5, 6 }, { 8, 9 } })
    spans = inline.inline("one two three", "ONE TWO three")
    -- `ONE` and `TWO` with one space between: one mark.
    expect(spans.b).to_equal({ { 0, 7 } })
    -- Far apart, they stay apart.
    spans = inline.inline("foo bar baz", "FOO bar BAZ")
    expect(spans.b).to_equal({ { 0, 3 }, { 8, 11 } })
  end)

  btv.test.it("keeps non-ASCII words whole", function()
    local spans = inline.inline("olá mundo", "olá gente")
    expect(spans.b).to_equal({ { 5, 10 } })
  end)

  btv.test.it("sees an edit within a word as alike, different words as not", function()
    -- No whole word in common, but most character pairs.
    expect(inline.similarity("one", "ne") >= model.PAIR_SIMILARITY).to_be(true)
    expect(inline.similarity("hello", "one") < model.PAIR_SIMILARITY).to_be(true)
    expect(inline.similarity("let x = 1", "let y = 1") >= model.PAIR_SIMILARITY).to_be(true)
    expect(inline.similarity("", "")).to_be(1)
    -- `pair`: an edited line and a line added after it.
    expect(model.pair({ "one" }, { "hello", "ne" })).to_equal({ nil, 1 })
  end)

  btv.test.it("pairs lines by likeness, so an inserted line doesn't shift the pairs", function()
    local old = { "alpha one", "beta two" }
    local new = { "a brand new line", "alpha one!", "beta two!" }
    local lines = model.build(old, new, { h(1, 2, 1, 3) })
    local panes = model.side_by_side(model.visible(lines, nil))
    expect(shape(panes[1])).to_equal({ "filler", "d1,0:alpha one", "d2,0:beta two" })
    expect(shape(panes[2])).to_equal({
      "a0,1:a brand new line",
      "a0,2:alpha one!",
      "a0,3:beta two!",
    })
    -- Each pair marks only its `!`; the inserted line, paired with nothing, has no marks.
    expect(lines[4].spans).to_equal({ { 9, 10 } })
    expect(lines[3].spans).to_equal(nil)
  end)

  btv.test.it("marks nothing on a rewritten line, but keeps it beside its old one", function()
    local lines = model.build(
      { "completely different" },
      { "nothing alike here" },
      { h(1, 1, 1, 1) }
    )
    expect(lines[1].spans).to_equal(nil)
    expect(lines[2].spans).to_equal(nil)
    local panes = model.side_by_side(model.visible(lines, nil))
    expect(#panes[1]).to_equal(1)
  end)

  -- The editor must never freeze: a change to every line of a big file (a reindent, a
  -- formatter run) is one huge hunk, and pairing and marking each of its lines in Lua
  -- would take seconds on every refresh. Past a budget of changed text, lines pair by
  -- position with no marks.
  btv.test.it("builds a whole-file change of a big file quickly", function()
    local old, new = {}, {}
    for i = 1, 50000 do
      old[i] = "    local x" .. i .. " = foo(bar, baz) + " .. i
      new[i] = "  local x" .. i .. " = foo(bar, baz) + " .. i
    end
    local started = os.clock()
    local lines = model.build(old, new, { h(1, 50000, 1, 50000) })
    expect(os.clock() - started < 1).to_equal(true)
    expect(#lines).to_equal(100000)
    -- Still side by side: each removed line beside the added one in its place.
    expect(lines[1].pair).to_equal(lines[50001])
    expect(model.pair({ "a", "b", "c" }, { "a!", "b!" })).to_equal({ 1, 2 })
  end)

  btv.test.it("builds many changed long lines quickly", function()
    local old, new = {}, {}
    for i = 1, 300 do
      local words = {}
      for k = 1, 300 do
        words[k] = "w" .. ((i * 7 + k) % 97)
      end
      local s = table.concat(words, " ")
      old[i] = "a" .. s .. " x"
      new[i] = "b" .. s:gsub("w1 ", "q1 ") .. " y"
    end
    local started = os.clock()
    model.build(old, new, { h(1, 300, 1, 300) })
    expect(os.clock() - started < 1).to_equal(true)
  end)

  -- The changed-text budget bounds bytes, but marking a pair costs its LCS tables: two
  -- 400-character words (a hash, a minified line) cost two 160k-cell tables, so 64 such
  -- pairs, well inside the byte budget, cost the editor seconds per refresh.
  btv.test.it("marks many long changed words quickly, the first ones still finely", function()
    local old, new = {}, {}
    for i = 1, 64 do
      local b = {}
      for k = 1, 400 do
        b[k] = string.char(97 + (k * 7 + i) % 26)
      end
      local s = table.concat(b)
      old[i] = s
      new[i] = "X" .. s:sub(2, 200) .. "Y" .. s:sub(202, 399) .. "Z"
    end
    local best = math.huge
    local lines
    for _ = 1, 3 do
      local started = os.clock()
      lines = model.build(old, new, { h(1, 64, 1, 64) })
      best = math.min(best, os.clock() - started)
      if best < 0.3 then
        break
      end
    end
    expect(best < 0.3).to_equal(true)
    -- Within the budget, a pair still gets its three changed characters.
    expect(#lines[65].spans).to_equal(3)
    -- Past it, a pair still gets marks: its whole differing middle.
    expect(lines[128].spans).to_equal({ { 0, 400 } })
  end)

  btv.test.it("pairs a hunk of many long lines quickly", function()
    local chars = "abcdefghijklmnopqrstuvwxyz0123456789 .,;(){}"
    local seed = 1
    local function line()
      local b = {}
      for k = 1, 320 do
        seed = (seed * 1103515245 + 12345) % 2147483648
        local c = seed % #chars + 1
        b[k] = chars:sub(c, c)
      end
      return table.concat(b)
    end
    local old, new = {}, {}
    for i = 1, 100 do
      old[i] = line()
    end
    for i = 1, 99 do
      new[i] = line()
    end
    local started = os.clock()
    model.pair(old, new)
    expect(os.clock() - started < 0.25).to_equal(true)
  end)
end)

-- The change marks' kinds (`model.classify`) and the views' pairing (`model.build`) of
-- the same hunks: `{ [hunk index] = "c" / "a" per new line }`, "c" for a line paired with
-- a removed one.
local function both_kinds(old, new, hunks)
  local from_build = {}
  local lines = model.build(old, new, hunks)
  for k, hk in ipairs(hunks) do
    local kinds = {}
    for _, l in ipairs(lines) do
      if l.kind == "added" and l.new >= hk.new_start and l.new < hk.new_start + hk.new_count then
        kinds[#kinds + 1] = l.pair and "c" or "a"
      end
    end
    from_build[k] = table.concat(kinds)
  end
  local copies = {}
  for k, hk in ipairs(hunks) do
    copies[k] = h(hk.old_start, hk.old_count, hk.new_start, hk.new_count)
  end
  local function reader(lines_)
    return function(first, last)
      return { table.unpack(lines_, first, math.min(last, #lines_)) }
    end
  end
  model.classify(copies, reader(old), reader(new))
  local from_classify = {}
  for k, hk in ipairs(copies) do
    local kinds = {}
    for j = 1, hk.new_count do
      -- No kinds: by position, as many changed lines as were removed.
      local kind = hk.kinds and hk.kinds[j] or (j <= hk.old_count and "changed" or "added")
      kinds[j] = kind == "changed" and "c" or "a"
    end
    from_classify[k] = table.concat(kinds)
  end
  return from_build, from_classify
end

btv.test.describe("diff.model.classify", function()
  btv.test.it("agrees with the views on a hunk adding as many lines as it removed", function()
    local b, c = both_kinds(
      { "a", "b", "c", "d" },
      { "a", "Brand new", "b!", "d" },
      { h(2, 2, 2, 2) }
    )
    expect(b).to_equal({ "ac" })
    expect(c).to_equal(b)
  end)

  btv.test.it("agrees with the views past the changed-text budget", function()
    local budget = model.DETAIL_BYTES
    model.DETAIL_BYTES = 100
    local ok, err = pcall(function()
      local old = { "k", string.rep("q", 60), "k", "edited line here", "k", "zz", "k" }
      local new = {
        "k",
        string.rep("r", 60),
        "k",
        "new one aaaa",
        "new two bbbb",
        "edited line here!",
        "k",
        "top",
        "zz!",
        "k",
      }
      local hunks = { h(2, 1, 2, 1), h(4, 1, 4, 3), h(6, 1, 8, 2) }
      local b, c = both_kinds(old, new, hunks)
      expect(c).to_equal(b)
    end)
    model.DETAIL_BYTES = budget
    assert(ok, err)
  end)
end)

btv.test.describe("diff.model.reader", function()
  btv.test.it("reads the lines lines_of would, a range at a time, in order", function()
    for _, text in ipairs({
      "a\nb\r\nc\n",
      "a\n\nc",
      "a\r\n\r\nlast\r",
      "",
      "\n",
      "one",
    }) do
      local all = model.lines_of(text)
      local read = model.reader(text)
      local got = {}
      for _, range in ipairs({ { 1, 1 }, { 2, 2 }, { 3, 5 } }) do
        for _, l in ipairs(read(range[1], range[2])) do
          got[#got + 1] = l
        end
      end
      expect(got).to_equal(all)
    end
    local read = model.reader("l1\nl2\nl3\nl4\nl5\n")
    expect(read(2, 3)).to_equal({ "l2", "l3" })
    expect(read(5, 6)).to_equal({ "l5" })
  end)

  btv.test.it("splits as git does every mix of CRs and newlines", function()
    -- The split by definition: CRLF is a line end, a lone CR is text, and an ending
    -- newline is no line of its own.
    local function reference(text)
      local out = {}
      if text == "" then
        return out
      end
      for line in (text:gsub("\r\n", "\n"):gsub("\n$", "") .. "\n"):gmatch("(.-)\n") do
        out[#out + 1] = line
      end
      return out
    end
    local alphabet = { "a", "\r", "\n" }
    -- Every text of up to six of them.
    local function each(prefix, depth)
      expect(model.lines_of(prefix)).to_equal(reference(prefix))
      if depth == 0 then
        return
      end
      for _, c in ipairs(alphabet) do
        each(prefix .. c, depth - 1)
      end
    end
    each("", 6)
  end)

  btv.test.it("splits a big file quickly", function()
    -- The split views split the whole base on every settled edit.
    local lines = {}
    for i = 1, 200000 do
      lines[i] = ("line %06d some words to make it longer ok"):format(i)
    end
    local text = table.concat(lines, "\n") .. "\n"
    local started = os.clock()
    local got = model.lines_of(text)
    expect(os.clock() - started < 0.25).to_equal(true)
    expect(#got).to_equal(200000)
    expect(got[200000]).to_equal(lines[200000])
  end)
end)
