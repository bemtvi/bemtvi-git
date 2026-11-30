<!-- DO NOT EDIT doc/bemtvi-git.txt BY HAND. It is generated from this file by
panvimdoc — run `scripts/gen-vimdoc.sh` after editing. -->

Git integration for bemtvi. Its features compare against one diff base you choose.

`:GitDiffAll` shows every changed file's diff in one view in the right dock, as `git diff` prints
it, and opens the file at the line under the cursor in the editor. `:GitDiff` shows a file's diff
against that base in its own tab, unified or side by side,
`:GitDiffSplit` puts the base beside the buffer you're editing, lined up, and
`:GitConflict` lays a conflicted file's two sides over the result to choose from. `:GitBlame`
shows who last changed each line, and `:GitShow` a file as any revision has it.
`:GitChanges` opens a picker of every changed file: staged, unstaged, deleted and renamed files first, then untracked files, newest
first, so the file you just created is the first untracked row. In every buffer, added, changed
and removed lines are marked in the gutter and with a line background, as you type.

The diff base is `HEAD` unless you say otherwise, and it is a workspace option: a workspace for a
branch under review can compare against `origin/main` while every other session keeps `HEAD`.

<!-- Passed through verbatim so `:help bemtvi-git` lands on this page (panvimdoc
     derives per-section tags but no bare project tag). -->
```vimdoc
                                    *bemtvi-git* *bemtvi-git-intro*
```

# Commands

```
:GitChanges              Pick a file changed against the diff base.
:GitDiffAll              Show every changed file's diff in one view, in the right dock.
:GitDiff [file]          Show a file's diff against the diff base (default: this buffer's).
:GitDiffSplit            Edit this buffer with the file at the diff base beside it (again: close).
:GitConflict             Resolve this buffer's merge conflicts, side by side.
:GitBlame [file]         Blame a file (default: this buffer's): who last changed each line.
:GitShow [rev[:path]]    Show a file as a revision has it, read-only.
:GitNextChange           Go to the next change in this buffer (also ]c).
:GitPrevChange           Go to the previous change in this buffer (also [c).
```

Each row leads with the two porcelain status letters (`git status --short` spells them the same
way), coloured by the kind of change, then the repo-relative path:

```
 M src/app.rs            modified in the worktree
M  src/lib.rs            staged (or committed, against a base other than HEAD)
A  src/new.rs            added
 D old.rs                deleted: listed, but there is nothing to open
R  src/main.rs ← app.rs  renamed
UU src/merge.rs          a merge conflict, in git's letters (UU, AA, DD, AU, ...)
?? notes/todo.md         untracked
```

A file you stopped tracking with `git rm --cached` is two rows, as in `git status`: the staged
deletion (`D `) and the file still on disk (`??`). Either one opens it.

Untracked files are listed one by one, never as their directory, and stay below every tracked change
even while you filter. The one exception is an untracked repository inside this one, which git
does not walk into: it is one row spelled with a trailing slash (`?? vendor/lib/`), and `<CR>`
opens its directory listing. The preview pane shows the highlighted file; `<CR>` opens it in the main
editor area (`<C-t>` / `<C-x>` / `<C-v>` in a tab or split, as in every picker), and `<C-o>` opens
its diff instead (for a conflicted file, its conflict view). The picker lists
the repository that contains the editor's working directory (`:pwd`).

`:GitDiff` and `:GitBlame` take a file name as `:edit` does, so `%` is this buffer's file and `#`
the alternate one. `:GitShow` takes a revision, which may hold a `%` or `#` (a branch named
`fix#12`), so it expands neither.

# Diff view

`:GitDiff` opens the diff of the current buffer's file (or of `[file]`) in a new tab. The new side is
the buffer as it is now, unsaved edits included, and the diff follows your edits while it is open.
The old side is the file at the diff base. A file not in the base is all added lines.

```
⋯ 2 unchanged lines
 3  3  fn main() {
 4     -    println!("old");        removed line: red tint, `-` sign
    4  +    println!("new");        added line: green tint, `+` sign
 5  5  }
⋯ 40 unchanged lines
```

The gutter numbers each row in both versions. The characters that changed within a pair of
removed and added lines are marked more strongly, and the change under the cursor stands out
from the rest.

Side by side, the old version is on the left and the new one on the right, row for row: a filler
row (`╌`) stands opposite a line the other side does not have, and the two panes scroll and move
their cursors together.

Keys in a diff pane:

```
]c  [c      next / previous change ("change 2/5" on the message line)
]C  [C      last / first change
s           toggle side by side
a           toggle every line / only the changes and their context
+  -        one line more / less of context around each change
w           toggle line wrap (unified only)
R           read the diff again
<CR>        close the diff and open the file at the line under the cursor
q           close the diff (every pane, and its tab)
```

The right-click menu has the layout toggles and `<CR>` too. Each version is coloured by its
language's tree-sitter grammar when one is installed (up to 1 MB per version). The signs and
tints are the change marks' own (`+` green, `-` red), and on a changed line the tint wins over a
syntax group's own background, such as markdown's inline code, as in vim's diff mode; unchanged
lines keep it. The change marks in a buffer and the conflict view's sides do the same.

`git.diff_layout` (`"unified"` or `"side_by_side"`) and `git.diff_context` (default `3`) set how a
diff opens; the keys change only the diff on screen. A diff that compares against the diff base
opens again against the new base when `git.base` or `git.merge_base` changes. `:GitDiff` with no
argument in a diff pane diffs the same file again.

# All changes in one view

`:GitDiffAll` lists every changed file's diff in one read-only view, the way `git diff` prints it
in a terminal, against the diff base. It opens in the right dock, so the file you open from it
lands in the editor area beside it and the view stays put:

```
3 changed files against HEAD   +3 -2

M src/app.rs   +2 -1
@@ -1,3 +1,4 @@
 fn main() {
-    println!("old");
+    println!("new");
 }
+// a new last line

A src/new.rs   +1 -0
@@ -0,0 +1 @@
+pub fn new() {}

D old.rs   +0 -1
@@ -1 +0,0 @@
-gone
```

Each file is headed by a letter for its kind of change (`M` modified, `A` added, `D` deleted, `R`
renamed, `U` conflicted, `?` untracked, coloured as in the picker), its path and its line counts,
then its hunks with `git.diff_context` lines of context, hunks closer than twice that merged into
one, as `git diff` does. The files are the picker's, in its order; untracked files are left out
with `git.untracked_changes` off. A file's text is its buffer's when one is loaded, unsaved
edits included, so a file changed only in its buffer is listed too.

Keys in the view:

```
<CR>        open the file at the line under the cursor, in the editor area
            (a removed line opens the line now in its place; a heading, the first change)
]c  [c      next / previous hunk
]f  [f      next / previous file
d           the file under the cursor in its own diff tab (:GitDiff)
R           read the changes again
q           close the view
```

The view follows: an edit re-reads that buffer's file, adding it when it has just become changed
and dropping it when it no longer is, and a write, a base change or the editor getting the focus
back reads every file again. A file's diff is cut at 2000 lines and the rest are summed up in a note
(`d` shows the whole of it), as is any file past 20000 lines of view; past 300 changed files the
rest are counted, and `:GitChanges` lists them.

`git.diff_all_place` decides where it opens: `"right"` (the default), `"left"`, `"top"` or
`"bottom"` for a dock, or `"tab"` for a tab of its own. `:GitDiffAll` while it is open reads the
changes again and focuses it.

# Editing beside the base

`:GitDiffSplit` splits the current window: the buffer stays on the left, editable as always, and
the file at the diff base opens on its right, read-only and lined up row for row with it, like
vimdiff:

```
 your buffer (editable)   │ HEAD (read-only)
 1  fn main() {           │ 1  fn main() {
~2      run(safe);        │-2      run(fast);
+3      log();            │    ╌╌╌╌╌╌╌╌╌╌╌╌
 4  }                     │ 3  }
```

Where the buffer has lines the base doesn't, the base shows a filler row (`╌`); where the base
has lines the buffer doesn't, the buffer shows filler lines drawn between its own, which are
never part of its text. The base is numbered in the gutter, its removed and changed lines are
tinted red and signed `-`, and the characters that changed are marked on both sides; the buffer
keeps its change marks. The base follows your edits as you type, your writes, and a change of
`git.base` or `git.merge_base`.

The two panes scroll and move their cursors together, by the line. A removed block on the base's
side is one run of fillers in the buffer, which shows whole or not at all: scrolling the base into
it moves past it, or to its start when scrolling up. While the split is up neither window wraps
or slides (that would undo the alignment); the buffer's window gets its own settings back when it
closes.

`:GitDiffSplit` again closes it, as do `q` in the base, closing either window, and showing
another buffer in the left one. Closing leaves the buffer exactly as it was.

# Conflict view

In a buffer with git's conflict markers (a file a merge, rebase or cherry-pick stopped on),
`:GitConflict` opens a new tab: ours on the left, theirs on the right, and the result below, all
three lined up row for row and scrolling together.

```
 ours: HEAD                      │ theirs: feature
 1  fn main() {                  │ 1  fn main() {
 2  -   run(fast);               │ 2  +   run(safe);
 3  }                            │ 3  }
──────────────────────────────────────────────────────────
 result
 1  fn main() {
    conflict 1: co ours, ct theirs, cb both
 7  }
```

An open conflict is one row in the result saying so. Choosing a side writes it into the buffer in
place of the conflict's marker block, as typing it would, and the result shows it:

```
co          take ours
ct          take theirs
cb          take both, ours first
cB          take both, theirs first
u           undo the choice of the conflict under the cursor (the marker block is back in
            the buffer), or, off a resolved conflict, the last choice made
]c  [c      next / previous conflict still open
<CR>        close the view and go to this line in the file
q           close the view (every pane, and its tab)
```

A resolved conflict can only be undone, and an open one only chosen; the right-click menu has the
same choices, greyed out where they don't apply. The conflict under the cursor stands out across
the panes. When the last one is resolved, the message line says so. Nothing is saved or staged:
write the file and `git add` it yourself. If you edit the buffer some other way while the view is
open, its conflicts are read from the buffer again once the edits settle.

The diff3 style's base section (`|||||||`) is read and left out of the panes. git writes all of a
file's markers one length: seven characters, or the file's `conflict-marker-size` attribute. The
markers are read at the shortest length the file opens a conflict with that reads as whole
conflicts, and marker-like lines of any other length are text: a stray `<<<<<<<<<<` line leaves the
real conflicts be, and so do the longer inner markers of a recursive merge. A marker that is
nested, unterminated or out of order is an error naming its line, rather than a guess.

# Blame

`:GitBlame` opens the file as `HEAD` has it in a new tab, coloured by its filetype, with each run of
lines from one commit headed in the gutter by the commit's short hash, author and date:

```
3f2a91c0 Ana Autora  2026-01-02  fn main() {
                                     let x = compute();
a8e0d114 Bruno       2026-03-14      println!("{}", x);
3f2a91c0 Ana Autora  2026-01-02  }
```

The commit under the cursor lights up every line it wrote, and its summary shows on the message
line. Renames are followed: lines older than a `git mv` name the commit that wrote them.

```
<CR>        show what this line's commit changed in the file (a diff from its parent)
gb          blame the file as it was just before this line's commit
q           close the blame
```

Only committed lines are blamed: unsaved edits and uncommitted changes in the file are not part of
it. `gb` follows a rename: on a line of the commit that renamed the file, it blames the file under
the name it had before. On a line of the commit that created the file (or of the first commit) it
says there is nothing before it.

# Show a file at a revision

`:GitShow` opens a file as a revision has it, read-only, in a new tab with the file's filetype:

```
:GitShow                     this buffer's file at the diff base (git.base)
:GitShow HEAD~3              this buffer's file at HEAD~3
:GitShow v1.2:src/main.rs    src/main.rs (repo-relative, as git spells it) at v1.2
:GitShow main:./util.rs      util.rs, relative to the working directory, at main
:GitShow :src/main.rs        the staged version of src/main.rs
```

With no argument it is the version the change marks compare against: at the merge base of
`git.base` and `HEAD` when `git.merge_base` is on. The path is after the first colon outside braces,
as git reads it, so `HEAD^{/fix: it}:a:b.txt` is `a:b.txt` at that commit.

`q` closes it. Where you left each file at each revision is kept while the editor runs, so showing
it again puts you back there.

# Change marks

Every file buffer in a repository shows how it differs from the diff base, line by line:

```
+  an added line      green sign, green line background
~  a changed line     blue sign, blue line background
-  removed lines      red sign on the line below the removal (a removal at the
                      end of the file marks the line above it)
```

The marks follow the buffer as you type: what is compared is the buffer as a write would save it,
unsaved edits included (in its own line endings and encoding), against the file at the diff base.
They refresh when you read, enter, show, edit or write a buffer, when you change one of the
options that decide what a write saves (`'fileformat'`, `'fileencoding'`, `'bomb'`,
`'endofline'`, `'fixendofline'`), and the buffers on screen refresh when the editor gets the focus back, so a
commit or checkout made in another terminal shows up when you return (a hidden buffer catches up
when you show it again). A commit made from bemtvi's own `:terminal` does not move the focus; the
marks catch up on the next edit, write or buffer switch.

A file that is not in the base (a new or untracked file) is all added lines; with
`git.untracked_changes` off, an untracked file gets no marks (a staged new file is tracked and still
does). A git-ignored file (build output, a local `.env`) gets no marks, nor do a buffer with no
file, a special buffer, a file outside any repository, and a file inside a `.git` directory (a
commit message being written, `.git/config`), which git does not count as part of the worktree. A file with old Mac line endings (`'fileformat'` is `mac`) gets none
either, and the plugin says so once: git splits lines on LF only, so to git the whole file is one
line, and its changes would not land on the editor's rows. A file in another encoding (latin1, a
BOM) is compared in that encoding, so only the lines you changed are marked.

Move between the changes of a buffer with `]c` and `[c` in Normal mode (they take a count), or with
`:GitNextChange` and `:GitPrevChange`. The cursor lands on the change's first line, or for removed
lines on the line the removal is marked on, and the message says which change it is
(`change 2/5`). At either end it stays put and says there is no next or previous change. The diff
and conflict views keep their own `]c` / `[c`. To keep `]c` / `[c` free for something else, pass
`change_keys = false` to `setup()` and map the commands yourself.

Turn either half off with an option, or leave untracked files unmarked:

```lua
btv.o["git.change_signs"] = false        -- no gutter signs
btv.o["git.change_lines"] = false        -- no line backgrounds
btv.o["git.untracked_changes"] = false   -- untracked files not marked as all added
```

# Diff base

Two options decide what "changed" means, for the picker and the change marks alike:

```
git.base         the revision to compare against           default "HEAD"
git.merge_base   compare against the merge base of          default false
                        git.base and HEAD instead
```

Set them like any option, for every session or for one workspace:

```lua
btv.o["git.base"] = "main"                -- everywhere
btv.wso["git.base"] = "origin/main"       -- this workspace only, saved with it
btv.wso["git.merge_base"] = true
```

Against a base other than `HEAD`, a file you committed on your branch counts as changed, as do
staged and worktree edits. With `merge_base`, the base is where your branch forked from
`git.base` (what `git diff origin/main...` compares against), so commits that landed on
`origin/main` after you branched do not show up as changes of yours. A base that does not resolve is
reported by name.

# Configuration

The plugin sets itself up when it loads, unless your config has already called `setup()`. Call
`setup()` to change the options' defaults, from your `init.lua` or a `btv.plugins` `config`:

```lua
require("bemtvi-git").setup({
  base = "HEAD",          -- default for git.base
  merge_base = false,     -- default for git.merge_base
  change_signs = true,    -- default for git.change_signs
  change_lines = true,    -- default for git.change_lines
  untracked_changes = true, -- default for git.untracked_changes
  change_keys = true,     -- map ]c / [c to the next / previous change
  diff_all_place = "right", -- default for git.diff_all_place
  keymaps = false,        -- map the recommended <leader>g… keys (below)
  diff_layout = "unified",  -- default for git.diff_layout ("unified" or "side_by_side")
  diff_context = 3,       -- default for git.diff_context
})
```

A value set with `btv.o` or `btv.wso` wins over these defaults. An unknown or mistyped key is an
error.

`]c` / `[c` are mapped unless `change_keys = false`. The commands have no keys of their own unless
you pass `keymaps = true`, which maps these in Normal mode:

```
<leader>gc    :GitChanges      the changed files
<leader>ga    :GitDiffAll      every changed file's diff
<leader>gd    :GitDiff         this file's diff
<leader>gs    :GitDiffSplit    edit beside the base
<leader>gx    :GitConflict     resolve this file's conflicts
<leader>gl    :GitBlame        blame this file
```

`<leader>` is read when `setup()` runs, so set `btv.g.mapleader` before it. To pick your own keys
instead, map the commands to a function or to `:Command<CR>` (bemtvi has no `<Cmd>` key):

```lua
btv.keymap.set("n", "<leader>ga", function()
  btv.cmd("GitDiffAll")
end, { desc = "git: all changes" })
```

Loaded lazily (a `btv.plugins` spec with `cmd = "GitChanges"`, say), the plugin marks the buffers
already on screen as soon as it loads; the others get their marks when you show them.

# Highlights

Every group defaults to a colour of the active theme and yields to a colorscheme or a user
definition:

```
GitChangesAdded       picker row of an added file
GitChangesModified    picker row of a modified file
GitChangesDeleted     picker row of a deleted file
GitChangesRenamed     picker row of a renamed file
GitChangesConflict    picker row of a conflicted file
GitChangesUntracked   picker row of an untracked file
GitChangesAddSign     gutter sign of an added line
GitChangesChangeSign  gutter sign of a changed line
GitChangesDeleteSign  gutter sign of removed lines
GitChangesAddLine     line background of an added line
GitChangesChangeLine  line background of a changed line
GitDiffAdd            diff view: an added line
GitDiffDelete         diff view: a removed line
GitDiffAddCurrent     diff view: an added line of the change under the cursor
GitDiffDeleteCurrent  diff view: a removed line of the change under the cursor
GitDiffFillerCurrent  diff view: a filler row of the change under the cursor
GitDiffAddText        diff view: the added characters within a changed line
GitDiffDeleteText     diff view: the removed characters within a changed line
GitConflictOurs       conflict view: an ours line
GitConflictTheirs     conflict view: a theirs line
GitConflictOursActive     conflict view: an ours line of the conflict under the cursor
GitConflictTheirsActive   conflict view: a theirs line of the conflict under the cursor
GitConflictActive     conflict view: the other rows of the conflict under the cursor
GitConflictMarker     conflict view: an open conflict's row in the result
GitBlameHash          blame: a commit's short hash in the gutter
GitBlameAuthor        blame: the author's name in the gutter
GitBlameDate          blame: the date in the gutter
GitBlameActive        blame: the lines of the commit under the cursor
GitDiffAllTitle       all-changes view: its heading line
GitDiffAllFile        all-changes view: a file's heading
GitDiffAllHunk        all-changes view: a hunk's `@@` line
GitDiffAllNote        all-changes view: a note standing in for a diff (binary, cut short)
```

The diff view's gutter signs use `GitChangesAddSign` and `GitChangesDeleteSign`.

The line backgrounds are each accent faded into the theme's background, so text stays legible.

# Lua API

```lua
local gc = require("bemtvi-git")
gc.pick(opts)     -- open the picker; opts are btv.picker.open overrides
gc.list(dir)      -- promise of { root, files }: the rows the picker shows
gc.diff(spec)     -- promise: open a diff (what :GitDiff runs)
gc.conflict(buf)  -- promise: open the conflict view on a buffer (what :GitConflict runs)
gc.blame(spec)    -- promise: blame { file, rev? } in a new tab (what :GitBlame runs)
require("bemtvi-git.split").toggle()  -- promise: what :GitDiffSplit runs
```

`diff(spec)` takes:

```
file        the file (an absolute path), required
buf         diff this buffer's text (default: the file's buffer when one is loaded,
            else the file on disk)
rev         the old side's revision (default: the diff base)
merge_base  compare against the merge base of rev and HEAD
new_rev     diff the file at this revision instead of the working copy; the old
            side then defaults to its first parent (new_rev^)
old_file    with new_rev: the old side is this file (an absolute path), for a
            commit that renamed it
```

Each file in `list()` is `{ rel, path, index, worktree, orig, kind, mtime, dir }`: `path` is
absolute and `nil` for a file gone from the worktree, `kind` is one of `added`, `modified`, `deleted`, `renamed`,
`conflict` or `untracked`, `mtime` is set on untracked files, and `dir` is `true` on an untracked
nested repository. The picker source is registered as
`git_changed`, so `btv.picker.open("git_changed")` works too.
