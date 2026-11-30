-- ~~~ Runnable demo for bemtvi-git ~~~
--
-- From the repository root (it is a git repo, so there is something to compare against),
-- point bemtvi at this folder as its config and open a tracked file:
--
--     BEMTVI_CONFIG=examples bemtvi README.md
--
-- TRY IT:
--
-- 1. Change marks follow your edits.
--      type `ggOhello<Esc>`   see: a green `+` in the gutter and a green line behind
--                             `hello` (an added line)
--      type `jx`              see: a blue `~` and a blue line on the next one (changed)
--      type `jjdd`            see: a red `-` on the line below the removed one (a removal
--                             right next to a change is part of that change instead)
--      type `gg]c`            see: the cursor on the `-` line, `change 2/2` below (the added
--                             and changed lines at the top are one change); `[c` goes back
--                             to it
--    Nothing is saved; the marks diff what is in the buffer.
--
-- 2. The changed files.
--      type `<Space>gc`       see: `:GitChanges` lists README.md as ` M` (save first with
--                             `:w` for the picker to see it: it lists the files on disk),
--                             then any untracked files, newest first
--
-- 3. Another base, for this workspace only.
--      type `<Space>gb`       see: the marks and the picker compare against the previous
--                             commit (`HEAD~1`), so its changes show up too
--      type `<Space>gB`       see: back to HEAD
--
-- 4. The diff.
--      type `<Space>gd`       see: a new tab with README.md's diff against the base: your
--                             edits from step 1, with a few lines of context around them
--      type `s`               see: side by side, the old version on the left
--      type `]c`              see: the cursor on the next change, `change 2/2` below
--      type `a`               see: every line of the file, not only the changes
--      type `q`               see: the diff closes, back where you were
--    In the `<Space>gc` picker, `<C-o>` opens the highlighted file's diff the same way.
--
-- 4b. Editing beside the base.
--      type `<Space>gs`       see: README.md stays on the left, editable; HEAD's version opens
--                             on the right, lined up, a `╌` filler opposite your added line
--      type `ggOmore<Esc>`    see: the base follows: another filler at its top
--      type `<Space>gs`       see: the base closes; your edits are still in the buffer
--
-- 4c. Every change at once.
--      type `<Space>ga`       see: the right dock opens with every changed file's diff, as
--                             `git diff` prints it: README.md's heading, its `@@` hunk with
--                             your edits from step 1 (unsaved, too)
--      type `]c` then `<CR>`  see: README.md, in the editor area, at that hunk's first line;
--                             the view stays open on the right
--      type `<Space>ga`, `q`  see: back in the view, then it closes
--
-- 5. Merge conflicts, on a sample left mid-merge (examples/conflict.py: five conflicts,
--    one diff3-style, empty sides, two a line apart, marker look-alikes).
--      type `:e examples/conflict.py`, then `<Space>gx`
--                             see: ours and theirs side by side over the result, the
--                             cursor on conflict 1 (diff3: its base section left out)
--      type `co`              see: ours written into the buffer in place of the markers,
--                             `conflict 1 resolved, 4 open` below
--      type `]c`              see: conflict 2, where ours is empty and theirs adds a class
--      type `ct`              see: theirs written in; its `========` line is text, kept
--      type `u`               see: conflict 2's markers back
--      type `q`               see: the view closes; `:e!` to drop the choices (in a real
--                             merge you'd `:w` and `git add` instead)
--
-- 6. Blame and history.
--      type `<Space>gl`       see: README.md as HEAD has it, each commit's lines headed by
--                             its hash, author and date; the line's commit summary below
--      type `<CR>`            see: what that line's commit changed in README.md
--      type `q` twice         see: back where you were
--      type `:GitShow HEAD~1` see: README.md as the previous commit had it
--
-- Undo your edits with `u` (or `:e!`) when done.

btv.g.mapleader = " "

-- Load the plugin straight from this repo (a local-dev spec: `dir` is never cloned).
-- A real config would instead use `{ "bemtvi/bemtvi-git" }`.
btv.plugins({
  {
    name = "bemtvi-git",
    dir = btv.expand("<sfile>:p:h:h"), -- the repo root (this file's grandparent dir)
    config = function()
      require("bemtvi-git").setup({})
    end,
  },
})

btv.keymap.set("n", "<leader>gc", function()
  require("bemtvi-git").pick()
end, { desc = "bemtvi-git: changed files" })
btv.keymap.set("n", "<leader>gd", function()
  btv.cmd("GitDiff")
end, { desc = "bemtvi-git: this file's diff" })
btv.keymap.set("n", "<leader>ga", function()
  btv.cmd("GitDiffAll")
end, { desc = "bemtvi-git: every changed file's diff" })
btv.keymap.set("n", "<leader>gs", function()
  btv.cmd("GitDiffSplit")
end, { desc = "bemtvi-git: edit beside the base" })
btv.keymap.set("n", "<leader>gx", function()
  btv.cmd("GitConflict")
end, { desc = "bemtvi-git: resolve this file's conflicts" })
btv.keymap.set("n", "<leader>gl", function()
  btv.cmd("GitBlame")
end, { desc = "bemtvi-git: blame this file" })
btv.keymap.set("n", "<leader>gb", function()
  btv.wso["git.base"] = "HEAD~1"
  btv.notify("bemtvi-git: comparing against HEAD~1")
end, { desc = "bemtvi-git: compare against the previous commit" })
btv.keymap.set("n", "<leader>gB", function()
  btv.wso["git.base"] = nil
  btv.notify("bemtvi-git: comparing against " .. btv.o["git.base"])
end, { desc = "bemtvi-git: back to the default base" })
