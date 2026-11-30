-- bemtvi-git — git integration for bemtvi. Its features share one diff base.
--
--   :GitChanges       a picker of every changed file, untracked ones last and newest
--                     first
--   change marks      every buffer's added / changed / removed lines, as a gutter sign
--                     and a line background, following unsaved edits
--   :GitDiff [file]   a file's diff against the diff base, unified or side by side
--   :GitDiffSplit     this buffer beside the file at the diff base, lined up, as you edit
--   :GitConflict      a conflicted buffer's sides over the result, to choose from
--   :GitBlame [file]  who last changed each line, a commit's run headed in the gutter
--   :GitShow [rev[:path]]  a file as a revision has it, read-only
--
-- The diff base is two options, so a workspace can override them like any other:
--
--   btv.o["git.base"]         revision to compare against        (default "HEAD")
--   btv.o["git.merge_base"]   compare against the merge base of that revision
--                             and HEAD instead                    (default false)
--
--   btv.wso["git.base"] = "origin/main"   -- this workspace only, persisted
--
--   btv.o["git.change_signs"]   show change marks in the gutter     (default true)
--   btv.o["git.change_lines"]   show them as line backgrounds        (default true)
--   btv.o["git.diff_layout"]    how a diff opens: "unified" or "side_by_side"
--   btv.o["git.diff_context"]   lines shown around each change in a diff (default 3)
--
-- Module map:
--   status.lua      the changed-file list (btv.git.status + mtimes)
--   picker.lua      the `git_changed` picker source
--   hunks.lua       the per-buffer change marks (btv.git.diff_file + a decor provider)
--   diff/           the diff view: model.lua (lines and layouts), inline.lua (changed
--                   characters), init.lua (the panes)
--   conflict/       the conflict view: model.lua (markers, panes), init.lua (the panes)
--   sync.lua        keeps panes that line up row for row scrolled together
--   split.lua       the editing split (:GitDiffSplit)
--   blame.lua       the blame view
--   show.lua        a file at a revision
--   highlights.lua  theme-derived colours

local highlights = require("bemtvi-git.highlights")
local picker = require("bemtvi-git.picker")
local hunks = require("bemtvi-git.hunks")
local diff = require("bemtvi-git.diff")
local split = require("bemtvi-git.split")
local diffall = require("bemtvi-git.diffall")

local M = {}

local OPTS = {
  base = "string",
  merge_base = "boolean",
  change_signs = "boolean",
  change_lines = "boolean",
  untracked_changes = "boolean",
  change_keys = "boolean",
  keymaps = "boolean",
  diff_all_place = "string",
  diff_layout = "string",
  diff_context = "number",
}

local installed = false

-- A command's failure, already said by the function it ran: handled, so the promise
-- doesn't also report it as an unhandled rejection.
local function said() end

-- A failure's text: `btv.git` and `btv.wait_for` reject with a `{ message }` table.
local function message(e)
  return type(e) == "table" and (e.message or e.code) or tostring(e)
end
local configured = false
-- Whether `]c` / `[c` are mapped by us (so a later `setup{ change_keys = false }` can
-- take them back).
local keys_mapped = false

-- `]c` / `[c` in Normal mode, with a count; the diff views' own maps win in their panes.
local CHANGE_KEYS = {
  { "]c", "next", "next git change" },
  { "[c", "prev", "previous git change" },
}
local function map_change_keys(on)
  if on == keys_mapped then
    return
  end
  for _, k in ipairs(CHANGE_KEYS) do
    if on then
      btv.keymap.set("n", k[1], function()
        hunks.go(k[2], btv.v.count1)
      end, { desc = k[3] })
    else
      pcall(btv.keymap.del, "n", k[1])
    end
  end
  keys_mapped = on
end

-- The recommended keys `setup{ keymaps = true }` maps in Normal mode: `{ lhs, command,
-- description }`. `<leader>` is read when they are mapped, so set `mapleader` first.
M.KEYMAPS = {
  { "<leader>gc", "GitChanges", "changed files" },
  { "<leader>ga", "GitDiffAll", "every changed file's diff" },
  { "<leader>gd", "GitDiff", "this file's diff" },
  { "<leader>gs", "GitDiffSplit", "edit beside the base" },
  { "<leader>gx", "GitConflict", "resolve this file's conflicts" },
  { "<leader>gl", "GitBlame", "blame this file" },
}

-- The `<leader>` keys as mapped (expanded with the leader of that moment), to take back.
local leader_mapped = nil

local function map_leader_keys(on)
  if leader_mapped then
    for _, lhs in ipairs(leader_mapped) do
      pcall(btv.keymap.del, "n", lhs)
    end
    leader_mapped = nil
  end
  if not on then
    return
  end
  leader_mapped = {}
  local leader = btv.g.mapleader or "\\"
  for _, k in ipairs(M.KEYMAPS) do
    local lhs = k[1]:gsub("<[Ll]eader>", function()
      return leader
    end)
    btv.keymap.set("n", lhs, function()
      btv.cmd(k[2])
    end, { desc = "git: " .. k[3] })
    leader_mapped[#leader_mapped + 1] = lhs
  end
end

-- The base moved: the change marks and an open diff follow it.
local function base_changed()
  hunks.refresh_all()
  diff.base_changed()
  split.base_changed()
  diffall.base_changed()
end

-- `setup(opts)`: install the options, the picker and `:GitChanges`. Idempotent.
--
-- ```
-- opts.base           default for git.base           (default "HEAD")
-- opts.merge_base     default for git.merge_base     (default false)
-- opts.change_signs   default for git.change_signs   (default true)
-- opts.change_lines   default for git.change_lines   (default true)
-- opts.untracked_changes  default for git.untracked_changes  (default true)
-- opts.change_keys    map ]c / [c to the next / previous change (default true)
-- opts.keymaps        map the recommended <leader>g… keys (default false; see M.KEYMAPS)
-- opts.diff_all_place default for git.diff_all_place (default "right")
-- opts.diff_layout    default for git.diff_layout    (default "unified")
-- opts.diff_context   default for git.diff_context   (default 3)
-- ```
--
-- These set the options' defaults; a value set through `btv.o` or `btv.wso` still wins.
function M.setup(opts)
  opts = opts or {}
  for k, v in pairs(opts) do
    if not OPTS[k] then
      error("bemtvi-git.setup: unknown option '" .. tostring(k) .. "'", 2)
    end
    if type(v) ~= OPTS[k] then
      error("bemtvi-git.setup: " .. k .. " must be a " .. OPTS[k] .. ", got " .. type(v), 2)
    end
  end
  if opts.base == "" then
    error("bemtvi-git.setup: base must name a revision, got an empty string", 2)
  end
  if
    opts.diff_layout ~= nil
    and opts.diff_layout ~= "unified"
    and opts.diff_layout ~= "side_by_side"
  then
    error(
      "bemtvi-git.setup: diff_layout must be 'unified' or 'side_by_side', got " .. opts.diff_layout,
      2
    )
  end
  if opts.diff_context ~= nil and (opts.diff_context < 0 or opts.diff_context % 1 ~= 0) then
    error(
      "bemtvi-git.setup: diff_context must be a whole number of lines, got " .. opts.diff_context,
      2
    )
  end
  -- Only a setup() that got past its validation counts: after a mistyped one, the
  -- auto-setup still installs the plugin with its defaults.
  configured = true

  btv.option.define("git.base", {
    type = "string",
    default = opts.base or "HEAD",
    desc = "revision the changed files and change marks compare against",
    on_change = base_changed,
  })
  btv.option.define("git.merge_base", {
    type = "boolean",
    default = opts.merge_base == true,
    desc = "compare against the merge base of git.base and HEAD",
    on_change = base_changed,
  })
  btv.option.define("git.change_signs", {
    type = "boolean",
    default = opts.change_signs ~= false,
    desc = "show change marks in the gutter",
    on_change = hunks.repaint,
  })
  btv.option.define("git.change_lines", {
    type = "boolean",
    default = opts.change_lines ~= false,
    desc = "show change marks as line backgrounds",
    on_change = hunks.repaint,
  })
  btv.option.define("git.untracked_changes", {
    type = "boolean",
    default = opts.untracked_changes ~= false,
    desc = "mark an untracked file's lines as added",
    on_change = hunks.repaint,
  })

  btv.option.define("git.diff_layout", {
    type = "string",
    default = opts.diff_layout or "unified",
    desc = "how a diff opens: unified or side_by_side",
  })
  btv.option.define("git.diff_all_place", {
    type = "string",
    default = opts.diff_all_place or "right",
    desc = "where :GitDiffAll opens: right, left, top, bottom or tab",
  })
  btv.option.define("git.diff_context", {
    type = "number",
    default = opts.diff_context or 3,
    desc = "lines shown around each change in a diff",
  })

  highlights.apply()
  picker.register()
  hunks.install()
  btv.command("GitChanges", function()
    picker.open()
  end, { desc = "Pick a file changed against the git diff base" })
  btv.command("GitDiffAll", function()
    diffall.open():catch(function(e)
      btv.notify(message(e), btv.log.levels.ERROR)
    end)
  end, { desc = "Every changed file's diff in one view, as git diff prints it" })
  btv.command("GitNextChange", function()
    hunks.go("next")
  end, { desc = "Go to the next changed line against the git diff base" })
  btv.command("GitPrevChange", function()
    hunks.go("prev")
  end, { desc = "Go to the previous changed line against the git diff base" })
  map_change_keys(opts.change_keys ~= false)
  map_leader_keys(opts.keymaps == true)
  btv.command("GitDiff", function(args)
    -- In a diff pane, no argument is the diffed file again (against the current base).
    local file = args.args ~= "" and args.args
      or diff.file_here()
      or btv.buf.name(btv.buf.current())
    if file == nil or file == "" then
      btv.notify("bemtvi-git: this buffer has no file to diff", btv.log.levels.WARN)
      return
    end
    M.diff({ file = btv.utils.normalize(btv.fname.modify(file, ":p")) }):catch(said)
  end, { nargs = "?", complete = "file", desc = "Diff a file against the git diff base" })
  btv.command("GitDiffSplit", function()
    split.toggle():catch(function(e)
      btv.notify(message(e), btv.log.levels.ERROR)
    end)
  end, { desc = "Edit this buffer beside the file at the git diff base, lined up" })
  btv.command("GitConflict", function()
    M.conflict():catch(said)
  end, { desc = "Resolve this buffer's merge conflicts side by side" })
  btv.command("GitBlame", function(args)
    local file = args.args ~= "" and args.args or btv.buf.name(btv.buf.current())
    if file == nil or file == "" then
      btv.notify("bemtvi-git: this buffer has no file to blame", btv.log.levels.WARN)
      return
    end
    M.blame({ file = btv.utils.normalize(btv.fname.modify(file, ":p")) }):catch(said)
  end, { nargs = "?", complete = "file", desc = "Blame a file: who last changed each line" })
  btv.command("GitShow", function(args)
    local show = require("bemtvi-git.show")
    local current = btv.buf.name(btv.buf.current())
    btv
      .async(function()
        local from = (current and current ~= "") and current or btv.cwd()
        local root = btv.await(btv.git.discover(from)).root
        local spec =
          show.parse(args.args, current, root, btv.o["git.base"], btv.o["git.merge_base"])
        btv.await(show.open(spec))
      end)()
      :catch(function(e)
        btv.notify(message(e), btv.log.levels.ERROR)
      end)
  end, { nargs = "?", desc = "Show a file as a revision has it: [rev[:path]]" })

  if not installed then
    installed = true
    btv.on("ColorScheme", {}, highlights.apply)
  end
end

-- The `plugin/` script's auto-setup: `setup({})` unless a setup() already ran. An
-- unmanaged plugin's `plugin/` scripts run after `init.lua`, so re-applying the empty
-- options there would reset the defaults the user's own setup() just gave.
function M._autoload()
  if not configured then
    M.setup({})
  end
end

-- Open the changed-files picker (what `:GitChanges` runs). `opts` are
-- `btv.picker.open` overrides.
function M.pick(opts)
  return picker.open(opts)
end

-- `diff(spec)` -> promise: open a file's diff in a new tab (what `:GitDiff` runs). See
-- `bemtvi-git.diff`'s `open` for `spec`; failures are also said with `btv.notify`.
function M.diff(spec)
  return diff.open(spec):catch(function(e)
    btv.notify(message(e), btv.log.levels.ERROR)
    error(e, 0)
  end)
end

-- `conflict(buf)` -> promise: open the conflict view on buffer `buf` (default: the
-- current one), what `:GitConflict` runs. Failures are also said with `btv.notify`.
function M.conflict(buf)
  return require("bemtvi-git.conflict").open(buf):catch(function(e)
    btv.notify(message(e), btv.log.levels.ERROR)
    error(e, 0)
  end)
end

-- `blame(spec)` -> promise: blame `spec.file` at `spec.rev` (default `HEAD`) in a new
-- tab, what `:GitBlame` runs. Failures are also said with `btv.notify`.
function M.blame(spec)
  return require("bemtvi-git.blame").open(spec):catch(function(e)
    btv.notify(message(e), btv.log.levels.ERROR)
    error(e, 0)
  end)
end

-- `list(dir)` -> promise of `{ root, files }`: the changed files the picker shows, for
-- the repository containing `dir`. See `bemtvi-git.status`.
function M.list(dir)
  return require("bemtvi-git.status").list(dir)
end

return M
