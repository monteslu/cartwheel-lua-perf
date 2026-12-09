-- Tramontane's sound, made in code at load (no audio files): wood, canvas, wind and a ship's bell on a chart table
-- (the C game's sound.h and sound.c).
--   move     a small wooden tick as the cursor hops
--   pick     a soft bell note (a wind, a ship or a square chosen)
--   back     a soft note falling a step (a pick stepped back)
--   confirm  two bell notes rising a fourth (a move made)
--   sail     a breath of wind as a ship sets out
--   land     a hollow wooden knock as a ship comes to its square
--   capture  a low thump and two notes rising as a ship is taken
--   card     a soft paper slide as the winds change hands
--   turn     two strokes of a ship's bell as the turn comes round
--   end      a rising arpeggio and a held chord (the game ends)
-- Every sound starts with a short attack (no click), is normalised to a modest peak, and plays on the shell's
-- effects bus. TRAMONTANE_TEST_MUTE=1 (a test switch) plays nothing: the sound check's control.
local cw = cw
local sin, exp, floor, abs = math.sin, math.exp, math.floor, math.abs

local M = {}
M.MOVE, M.PICK, M.BACK, M.CONFIRM, M.SAIL, M.LAND, M.CAPTURE, M.CARD, M.TURN, M.END, M.COUNT = 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10

local RATE, TAU = 44100, 6.2831853

local S = persist.tm_sound
if not S then
  S = { snd = {}, kinds = 0, plays = 0, later = {} }
  for k = 1, 16 do S.later[k] = { s = 0, vol = 0, pitch = 0, t = 0 } end
  persist.tm_sound = S
end

local buf, buf_n = {}, 0
local rng = 0x5eed
local function nz()
  rng = (rng * 1664525 + 1013904223) & 0xffffffff
  return (rng >> 8) / 8388608.0 - 1.0
end

-- partials of a struck glass or bell: frequency ratio, level, decay (1/s)
local WOOD = { { 1, 1, 8 }, { 2.57, 0.3, 20 }, { 4.6, 0.1, 40 } }
local BELL = { { 1, 1, 2.6 }, { 2.0, 0.4, 3.6 }, { 2.76, 0.22, 5.5 }, { 5.4, 0.08, 9 } }

local function begin(secs)
  buf_n = floor(secs * RATE)
  for i = 1, buf_n do buf[i] = 0.0 end
end

-- one struck note at `at` seconds: its partials over f0, a `attack`-second rise
local function strike(at, f0, p, np, gain, attack, decay_k)
  local i0 = floor(at * RATE)
  for k = 1, np do -- a partial at a time: the same sum as a sample at a time
    local w, amp, decay = TAU * f0 * p[k][1], p[k][2] * gain, p[k][3] * decay_k
    for i = i0, buf_n - 1 do
      local t = (i - i0) / RATE
      local e = t < attack and t / attack or 1
      buf[i + 1] = buf[i + 1] + sin(w * t) * amp * exp(-t * decay) * e
    end
  end
end

-- soft noise through two one-pole low-passes (k: lower is darker), swelling over `rise` and dying at `decay`
local function brush(at, len, k, gain, rise, decay)
  local i0, i1 = floor(at * RATE), floor((at + len) * RATE)
  local lp, lp2, hp = 0.0, 0.0, 0.0
  for i = i0, math.min(i1, buf_n) - 1 do
    local t = (i - i0) / RATE
    lp = lp + (nz() - lp) * k
    lp2 = lp2 + (lp - lp2) * k
    local v = lp2 - hp
    hp = hp + (lp2 - hp) * 0.01 -- a gentle high-pass: no rumble
    local e = t < rise and t / rise or exp(-(t - rise) * decay)
    buf[i + 1] = buf[i + 1] + v * e * gain
  end
end

-- normalise to `peak`, fade the last 10 ms, and make it a sound
local sound_desc = { max_voices = 4, bus = 0 }
local function finish(peak)
  local m = 0
  for i = 1, buf_n do
    local a = abs(buf[i])
    if a > m then m = a end
  end
  if m <= 0 then error("tramontane: a silent sound was made") end
  local g = peak / m
  local fade = RATE // 100
  for i = 0, buf_n - 1 do
    local v = buf[i + 1] * g
    if i >= buf_n - fade then v = v * (buf_n - 1 - i) / fade end
    buf[i + 1] = v
  end
  for i = buf_n + 1, #buf do buf[i] = nil end -- the engine takes the whole table
  sound_desc.bus = cw.shell_sfx_bus()
  local s = cw.sound_from_pcm(buf, buf_n, 1, RATE, sound_desc)
  if not s or s == 0 then error("tramontane: a sound did not load") end
  return s
end

function M.init()
  local snd = S.snd
  -- the cursor: a tiny wooden tick
  begin(0.06) strike(0, 1568, WOOD, 2, 1, 0.0015, 3) brush(0, 0.012, 0.3, 0.25, 0.001, 300)
  snd[M.MOVE] = finish(0.2)
  -- pick: a soft bell note (G5)
  begin(0.6) strike(0, 783.99, BELL, 4, 1, 0.003, 2.2)
  snd[M.PICK] = finish(0.36)
  -- back: D5 falling to C5, softer
  begin(0.45) strike(0, 587.33, BELL, 3, 0.7, 0.003, 2.6) strike(0.07, 523.25, BELL, 3, 0.8, 0.003, 2.6)
  snd[M.BACK] = finish(0.28)
  -- confirm: D5 then G5
  begin(0.8) strike(0, 587.33, BELL, 4, 0.8, 0.003, 1.8) strike(0.09, 783.99, BELL, 4, 1, 0.003, 1.8)
  snd[M.CONFIRM] = finish(0.4)
  -- sail: a breath of wind, dark noise swelling and dying away
  begin(0.9) brush(0, 0.9, 0.03, 1, 0.3, 6)
  snd[M.SAIL] = finish(0.28)
  -- land: a hollow wooden knock
  begin(0.25) strike(0, 220, WOOD, 3, 1, 0.002, 2) brush(0, 0.03, 0.2, 0.4, 0.002, 120)
  snd[M.LAND] = finish(0.38)
  -- capture: a low thump, then two notes rising a fifth (G4, D5)
  begin(1.1)
  for i = 0, buf_n - 1 do
    local t = i / RATE
    buf[i + 1] = buf[i + 1] + sin(TAU * (110 - 40 * t) * t) * exp(-t * 9) * (t < 0.005 and t / 0.005 or 1) * 1.2
  end
  brush(0, 0.35, 0.05, 0.9, 0.01, 10)
  strike(0.16, 392, BELL, 4, 0.6, 0.004, 1.6) strike(0.28, 587.33, BELL, 4, 0.7, 0.004, 1.6)
  snd[M.CAPTURE] = finish(0.45)
  -- card: a soft paper slide
  begin(0.3) brush(0, 0.3, 0.1, 1, 0.07, 14)
  snd[M.CARD] = finish(0.2)
  -- the turn: two strokes of a ship's bell (A5), slow attack
  begin(1.6) strike(0, 880, BELL, 4, 1, 0.008, 1.2) strike(0.32, 880, BELL, 4, 0.85, 0.008, 1.2)
  snd[M.TURN] = finish(0.28)
  -- the end: G4 B4 D5 G5 on the bell, then the chord held and fading
  begin(2.8)
  local notes = { 392, 493.88, 587.33, 783.99 }
  for k = 0, 3 do strike(0.18 * k, notes[k + 1], BELL, 4, 0.7, 0.006, 0.6) end
  snd[M.END] = finish(0.45)
  buf, buf_n = {}, 0
end

local play_desc = { volume = 1, pitch = 1, bus = 0 }
-- play now (vol 0..1 of the sound's level; pitch 1 = as made)
function M.play(s, vol, pitch)
  local mute = cw.test_env("TRAMONTANE_TEST_MUTE") -- read at every play: a switch arrives from frame 2 on
  if (mute and mute ~= "") or s < 0 or s >= M.COUNT or not S.snd[s] or S.snd[s] == 0 then return end
  play_desc.volume, play_desc.pitch, play_desc.bus = vol > 0 and vol or 1, pitch > 0 and pitch or 1, cw.shell_sfx_bus()
  cw.audio_play(S.snd[s], play_desc)
  S.kinds, S.plays = S.kinds | 1 << s, S.plays + 1
end

-- play after `delay` seconds (M.update counts it down)
function M.later(s, vol, pitch, delay)
  for k = 1, 16 do
    local l = S.later[k]
    if l.t <= 0 then
      l.s, l.vol, l.pitch, l.t = s, vol, pitch, delay > 0 and delay or 1e-4
      return
    end
  end
  M.play(s, vol, pitch) -- a full queue plays it now rather than losing it
end

function M.update(dt)
  for k = 1, 16 do
    local l = S.later[k]
    if l.t > 0 then
      l.t = l.t - dt
      if l.t <= 0 then
        l.t = 0
        M.play(l.s, l.vol, l.pitch)
      end
    end
  end
end

-- every play since load: a bit per sound kind, and how many (the game.snd_* debug fields)
function M.kinds() return S.kinds end
function M.plays() return S.plays end

return M
