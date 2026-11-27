-- bemtvi-git.sync — keeps panes that line up row for row together: a scroll or a cursor
-- move in one is copied to the others. The diff view's side-by-side panes and the
-- conflict view's three use it.
--
-- A scroll set here fires `WinScrolled` again a tick later, with what it was set to.
-- Another wheel notch may have come in between, and copying that late echo back would
-- undo it, so each pane remembers the scroll it was just given and drops the matching
-- echo. A cursor copied to a pane that isn't focused fires nothing.

local M = {}

-- `M.new(views, on_error)` -> a sync for the panes `views()` returns (a list of
-- `btv.view` handles, read on every event so the list can change). `on_error(msg)` hears
-- a failure inside a handler. `:start()` / `:stop()` install and remove the handlers.
function M.new(views, on_error)
  local s = { ids = {}, syncing = false, echoes = {} }

  local function ours(win)
    for _, view in ipairs(views()) do
      if view:winid() == win then
        return true
      end
    end
    return false
  end

  local function others(win)
    local out = {}
    for _, view in ipairs(views()) do
      local other = view:winid()
      if other and other ~= win then
        out[#out + 1] = other
      end
    end
    return out
  end

  -- A move set here fires these again: comparing first ends it there.
  local function guarded(body)
    s.syncing = true
    local ok, err = pcall(body)
    s.syncing = false
    if not ok then
      on_error(tostring(err))
    end
  end

  function s.stop()
    for _, id in ipairs(s.ids) do
      btv.autocmd.del(id)
    end
    s.ids = {}
  end

  function s.start()
    s.stop()
    s.echoes = {}
    s.ids[1] = btv.autocmd.create("WinScrolled", {
      callback = function(args)
        local win = tonumber(args.match)
        if s.syncing or not win or not ours(win) then
          return
        end
        guarded(function()
          local from = btv.win.call(win, btv.win.saveview)
          local echo = s.echoes[win]
          if echo then
            s.echoes[win] = nil
            if echo.topline == from.topline and echo.leftcol == from.leftcol then
              return
            end
          end
          for _, other in ipairs(others(win)) do
            local at = btv.win.call(other, btv.win.saveview)
            if at.topline ~= from.topline or at.leftcol ~= from.leftcol then
              s.echoes[other] = { topline = from.topline, leftcol = from.leftcol }
              btv.win.set_topline(other, from.topline)
              btv.win.set_leftcol(other, from.leftcol)
            end
          end
        end)
      end,
    })
    -- A modeless session rests in Insert, which has an event of its own.
    s.ids[2] = btv.autocmd.create({ "CursorMoved", "CursorMovedI" }, {
      callback = function()
        local win = btv.win.current()
        if s.syncing or not ours(win) then
          return
        end
        guarded(function()
          -- With its column too: a pane's cursor out of its view scrolls the view back
          -- to it, and a sideways scroll moves the cursor.
          local at = btv.win.call(win, btv.win.saveview)
          for _, other in ipairs(others(win)) do
            local there = btv.win.call(other, btv.win.saveview)
            if there.lnum ~= at.lnum or there.col ~= at.col then
              btv.win.set_cursor(other, at.lnum, at.col)
            end
          end
        end)
      end,
    })
  end

  return s
end

return M
