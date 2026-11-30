-- bemtvi-git.highlights — the plugin's colours, derived from the active theme.
--
-- Every group is installed with `btv.hl.fallback`, so a colorscheme (or the user) that
-- defines one keeps it, and the defaults are re-derived from `btv.hl.palette()` on every
-- `ColorScheme` so they follow a theme switch.

local M = {}

-- defaults() -> `name -> spec` for the active theme.
function M.defaults()
  local p = btv.hl.palette()
  -- One tint for a changed line, wherever it shows (a buffer's change marks, the diff
  -- view, a conflict's sides), and a stronger one for the change the cursor is in.
  local function tint(colour)
    return { bg = btv.hl.blend(colour, p.bg, 0.15) }
  end
  local function strong(colour)
    return { bg = btv.hl.blend(colour, p.bg, 0.3) }
  end
  return {
    -- Picker rows, one per kind of change.
    GitChangesAdded = { fg = p.green },
    GitChangesModified = { fg = p.blue },
    GitChangesDeleted = { fg = p.red },
    GitChangesRenamed = { fg = p.purple },
    GitChangesConflict = { fg = p.orange, bold = true },
    GitChangesUntracked = { fg = p.yellow },
    -- Change marks in a buffer: the gutter signs, and the full-width line backgrounds
    -- (each accent faded into the theme's background, dim enough to keep text legible).
    GitChangesAddSign = { fg = p.green },
    GitChangesChangeSign = { fg = p.blue },
    GitChangesDeleteSign = { fg = p.red },
    GitChangesAddLine = tint(p.green),
    GitChangesChangeLine = tint(p.blue),
    -- The diff view: every change a faint tint, the one the cursor is in a stronger one
    -- (with a very subtle grey on its filler rows), and its changed characters stronger
    -- still.
    GitDiffAdd = tint(p.green),
    GitDiffDelete = tint(p.red),
    GitDiffAddCurrent = strong(p.green),
    GitDiffDeleteCurrent = strong(p.red),
    GitDiffFillerCurrent = { bg = btv.hl.blend(p.fg, p.bg, 0.04) },
    GitDiffAddText = { bg = btv.hl.blend(p.green, p.bg, 0.4) },
    GitDiffDeleteText = { bg = btv.hl.blend(p.red, p.bg, 0.4) },
    -- The conflict view: each side's faint tint as a diff's, stronger on the conflict the
    -- cursor is in, and the unresolved placeholder row.
    GitConflictOurs = tint(p.red),
    GitConflictTheirs = tint(p.green),
    GitConflictOursActive = strong(p.red),
    GitConflictTheirsActive = strong(p.green),
    GitConflictActive = { bg = btv.hl.blend(p.fg, p.bg, 0.05) },
    -- Blame: the gutter heading of each run of a commit's lines, and the lines of the
    -- commit under the cursor.
    GitBlameHash = { fg = p.orange },
    GitBlameAuthor = { fg = p.fg },
    GitBlameDate = { fg = p.muted },
    GitBlameActive = { bg = btv.hl.blend(p.fg, p.bg, 0.08) },
    GitConflictMarker = { fg = p.orange, bg = btv.hl.blend(p.orange, p.bg, 0.12), italic = true },
    -- The all-files diff view: its heading, each file's heading, each hunk's `@@` line, and
    -- the notes standing in for a diff (binary files, a cut-off file).
    GitDiffAllTitle = { fg = p.fg, bold = true },
    GitDiffAllFile = { fg = p.fg, bold = true },
    GitDiffAllHunk = { fg = p.cyan },
    GitDiffAllNote = { fg = p.muted, italic = true },
  }
end

function M.apply()
  for name, spec in pairs(M.defaults()) do
    btv.hl.fallback(name, spec)
  end
end

-- The picker row group for a kind.
local ROW = {
  added = "GitChangesAdded",
  modified = "GitChangesModified",
  deleted = "GitChangesDeleted",
  renamed = "GitChangesRenamed",
  conflict = "GitChangesConflict",
  untracked = "GitChangesUntracked",
}

function M.row(kind)
  return ROW[kind]
end

return M
