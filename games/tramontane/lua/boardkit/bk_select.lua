-- boardkit in Lua: choosing among things on the table, built on the engine's cursors (the C kit's bk_select.h).
--
-- What Tramontane uses of it, and so what is here: a set of targets on the engine's cursors (cw.cursors_*), switched
-- on and off per moment, and a cursor per player placed on one. Tramontane's cursor is its own (match.lua's picks);
-- the kit's select only mirrors it for the tooltips (boardkit/bk_tip.lua), which read the cursor's target and where
-- each target is on screen. The pad and pointer events of the C kit (bk_select_tick, _feed, _pointer, the eased
-- glow) are not carried over: nothing here would call them.
local cw = cw
local M = {}
M.MAX_TARGETS = 1023

-- d: cursor (the cursors' settings; nil fields: the engine's defaults), left, right, up, down, confirm, back (the
-- game's actions), pick_radius. Also switches the engine's pointer channel on: make it in init, before a recording
-- begins.
function M.new(d)
  cw.input_pointer_channel(true) -- clicks and taps go into the recording, the replay and the input hash
  local s = { d = d, enabled = {}, pick_radius = d.pick_radius and d.pick_radius > 0 and d.pick_radius or 56 }
  s.cur = cw.cursors_new(d.cursor or {})
  for i = 0, M.MAX_TARGETS - 1 do s.enabled[i] = true end
  cw.cursors_set_allow(s.cur, function(_, target) return target >= 0 and target < M.MAX_TARGETS and s.enabled[target] end)
  return s
end

function M.free(s)
  if s and s.cur then
    cw.cursors_free(s.cur)
    s.cur = nil
  end
end

-- the engine cursors underneath: set targets (cw.cursors_set_points) and views here
function M.cursors(s) return s.cur end

local function keep_on_enabled(s)
  local n = cw.cursors_count(s.cur)
  for p = 0, 3 do
    local t = cw.cursors_target(s.cur, p)
    if t >= 0 and not (t < n and s.enabled[t]) then
      -- the nearest enabled target on this player's screen
      local ax, ay = cw.cursors_screen(s.cur, p, t)
      local best, bd = -1, math.huge
      for i = 0, math.min(n, M.MAX_TARGETS) - 1 do
        if s.enabled[i] then
          local qx, qy = cw.cursors_screen(s.cur, p, i)
          local dd = (qx - ax) * (qx - ax) + (qy - ay) * (qy - ay)
          if dd < bd then bd, best = dd, i end
        end
      end
      if best >= 0 then cw.cursors_place(s.cur, p, best) end
    end
  end
end

function M.enable_all(s, on)
  for i = 0, M.MAX_TARGETS - 1 do s.enabled[i] = on end
  keep_on_enabled(s)
end
function M.set_enabled(s, target, on)
  if target < 0 or target >= M.MAX_TARGETS then error("bk_select.set_enabled: target " .. target) end
  s.enabled[target] = on
  if not on then keep_on_enabled(s) end
end
function M.enabled(s, target) return target >= 0 and target < M.MAX_TARGETS and s.enabled[target] end

function M.target(s, player) return cw.cursors_target(s.cur, player) end
function M.place(s, player, target) cw.cursors_place(s.cur, player, target) end

return M
