-- bemtvi-git.fg_only — a syntax group without its background, for the rows a diff or
-- conflict view tints.
--
-- A highlight span takes its whole cell, background included, and the line tint is the
-- layer under every span. So a capture whose group sets a background (`@markup.raw` for
-- markdown's inline code and fenced blocks, in many themes) hid the diff tint on exactly
-- the code a change touched. On a tinted row the views paint the capture's colours from
-- a copy of its group with the background taken out, and the tint shows through, as a
-- diff's background covers the syntax's in vim. A group with no background is used as
-- it is.

local M = {}

-- capture group -> the group to paint it with on a tinted row, for the paint under way
-- (see `M.begin`).
local cache = {}
local listening = false

-- The concrete definition a capture resolves to: the group itself, or, like the
-- highlighter, the nearest defined parent (`@markup.raw.inline` -> `@markup.raw`).
local function resolve(group)
  local name = group
  while name do
    local def = btv.hl.get(0, { name = name, link = false })
    if def and next(def) ~= nil then
      return def
    end
    name = name:match("^(.+)%.[^.]+$")
  end
  return nil
end

local function derived_name(capture)
  return "GitFgOnly_" .. capture:gsub("[^%w]", "_")
end

-- Define the copy of `capture` without its background, if it has one. Returns the group
-- to paint with.
local function derive(capture)
  local def = resolve(capture)
  if not (def and def.bg ~= nil) then
    return capture
  end
  local spec = {}
  for k, v in pairs(def) do
    if k ~= "bg" and k ~= "link" and k ~= "reverse" then
      spec[k] = v
    end
  end
  local name = derived_name(capture)
  btv.hl.define(0, name, spec)
  return name
end

-- `M.begin()`: a paint starts. The copies are made again from the groups as they are
-- now, so one changed by `:hi` or `btv.hl.define` (with no `ColorScheme`) is followed.
-- A paint asks for each capture once.
function M.begin()
  cache = {}
end

-- `M.group(capture)` -> the group to paint `capture` (a name like `@markup.raw.inline`)
-- with on a tinted row.
function M.group(capture)
  local hit = cache[capture]
  if hit then
    return hit
  end
  if not listening then
    listening = true
    -- A new theme: the copies follow it at once, so marks already painted with them
    -- take the new colours. A copy whose group lost its background goes back to the
    -- group itself on the next paint.
    btv.on("ColorScheme", {}, function()
      for c in pairs(cache) do
        cache[c] = derive(c)
      end
    end)
  end
  cache[capture] = derive(capture)
  return cache[capture]
end

return M
