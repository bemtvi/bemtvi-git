# bemtvi-git

Git integration for [bemtvi](https://github.com/bemtvi/bemtvi). Its features share one diff base
you choose, per workspace if you like.

- **`:GitChanges`** — a picker of every changed file: tracked changes first, then untracked files,
  newest first.
- **`:GitDiffAll`** — every changed file's diff in one view in the right dock, as `git diff` prints
  it; `<CR>` opens the file at that line in the editor beside it.
- **`:GitDiff`** — a file's diff against the base in its own tab, unified or side by side, with
  collapsed context, the changed characters marked, and syntax colours for both versions.
- **`:GitDiffSplit`** — edit the buffer with the file at the base beside it, lined up row for
  row like vimdiff, following your edits.
- **`:GitConflict`** — a conflicted file's two sides over the result; `co` / `ct` / `cb` write a
  choice into the buffer, `u` takes it back.
- **`:GitBlame`** and **`:GitShow`** — who last changed each line, headed by commit in the gutter;
  a file as any revision has it.
- **Change marks** — every buffer's added, changed and removed lines in the gutter and as a line
  background, following unsaved edits; `]c` / `[c` (or `:GitNextChange` / `:GitPrevChange`) move
  between them.
- **A per-workspace diff base** — `HEAD` by default; set `git.base` to `origin/main` (and
  `git.merge_base` to compare against where you branched) for one workspace with `btv.wso`.

Built on the native `btv.*` API: `btv.git` for status and diffs, `btv.picker` for the list, a
`btv.decor` provider for the marks, plugin options for the base. Status and file reads go through `btv.git` and `btv.fs`, which run where
the files are in a remote (daemon) session.

## Install

```lua
btv.plugins({
  { "bemtvi/bemtvi-git" },
})
```

then `:PluginSync`. It sets itself up on load; `require("bemtvi-git").setup({ base = "main" })`
changes the defaults, and `setup({ keymaps = true })` maps the recommended `<leader>g…` keys
(`gc` changed files, `ga` all diffs, `gd` diff, `gs` split, `gx` conflicts, `gl` blame).

## Documentation

- In the editor: `:help bemtvi-git`
- On GitHub: [doc/bemtvi-git.md](./doc/bemtvi-git.md) (the help source)
