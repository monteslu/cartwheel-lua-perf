-- Crawler in Lua: main.c's sounds (synth, play, shell_sound, shell_screen). Synthesised, so the repository needs
-- no audio files.
local cw = cw
local st = require "state"

local F = math.fround
local sin, exp = math.sin, math.exp

-- the sounds and the music's voice, kept across a reload (C's file-scope snd_* and music; 0 is the null sound)
st.P.sound = st.P.sound or {
  snd_call = { [0] = 0, 0, 0, 0, 0, 0, 0, 0 },
  snd_shot = { [0] = 0, 0, 0, 0 },
  snd_boom = 0, snd_kill = 0, snd_pick = 0, snd_key = 0, snd_door = 0, snd_hurt = 0, snd_magic = 0, snd_exit = 0,
  snd_move = 0, snd_select = 0, snd_back = 0, snd_music = 0,
  music = 0,
}
local M = st.P.sound

local RATE = 48000
local C012, C22 = F(0.12), F(2.2)
local pcm = {}

function M.synth(seconds, hz0, hz1, noise, gain, decay)
  seconds, hz0, hz1, noise, gain, decay = F(seconds), F(hz0), F(hz1), F(noise), F(gain), F(decay)
  local n = math.tointeger(F(seconds * RATE) // 1)
  if n > RATE * 3 then n = RATE * 3 end
  local phase = 0.0
  local r = 7
  local lp = 0.0
  local dhz, tone = F(hz1 - hz0), F(1 - noise)
  for i = 0, n - 1 do
    local t = F(i / n)
    phase = phase + 2 * 3.14159265358979 * F(hz0 + F(dhz * t)) / RATE
    r = (r * 1664525 + 1013904223) & 0xffffffff
    local nz = F(F((r >> 8) / 8388608.0) - 1.0)
    lp = F(lp + F(F(nz - lp) * C012))
    local s = F(F(F(F(F(sin(phase)) * tone) + F(F(lp * noise) * C22)) * gain) * F(exp(F(-t * decay))))
    if i < 200 then s = F(s * F(i / 200.0)) end
    pcm[i + 1] = s
  end
  return cw.sound_from_pcm(pcm, n, 1, RATE, nil)
end

local play_desc = { bus = 0, volume = 1.0 }
local function play(s, gain)
  play_desc.bus, play_desc.volume = cw.shell_sfx_bus(), gain
  cw.audio_play(s, play_desc)
end
M.play = play

function M.shell_sound(s)
  play(s == cw.SHELL_SND_MOVE and M.snd_move or s == cw.SHELL_SND_BACK and M.snd_back or M.snd_select, 1)
end

local music_desc = { bus = 0, loop = true, volume = F(0.45) }
local F03 = F(0.3)
function M.shell_screen(from, to)
  local want = to == cw.SHELL_TITLE or to == cw.SHELL_PLAY
  if want and not cw.voice_is_playing(M.music) then
    music_desc.bus = cw.shell_music_bus()
    M.music = cw.audio_play(M.snd_music, music_desc)
  end
  if not want and cw.voice_is_playing(M.music) then cw.voice_stop(M.music, F03) end
end

-- the callouts' kinds (main.c's enum; main.lua's callout takes them)
M.CALL_LOW, M.CALL_FOOD, M.CALL_STEAL, M.CALL_DREAD, M.CALL_BLAST, M.CALL_CHARM, M.CALL_ELIXIR = 0, 1, 2, 3, 4, 5, 6

-- init()'s sounds, in its order
function M.init()
  local synth = M.synth
  M.snd_boom = synth(0.9, 70, 30, 0.75, 1.0, 3.5)
  M.snd_shot[st.CL_BRUTE] = synth(0.18, 180, 90, 0.5, 0.45, 7)
  M.snd_shot[st.CL_WARDEN] = synth(0.16, 220, 110, 0.45, 0.45, 8)
  M.snd_shot[st.CL_MAGE] = synth(0.3, 140, 380, 0.65, 0.5, 5)
  M.snd_shot[st.CL_RANGER] = synth(0.1, 900, 500, 0.3, 0.3, 9)
  M.snd_kill = synth(0.12, 200, 90, 0.7, 0.35, 5)
  M.snd_pick = synth(0.12, 1100, 1700, 0, 0.25, 4)
  M.snd_key = synth(0.35, 660, 1320, 0.05, 0.4, 3)
  M.snd_door = synth(0.9, 60, 140, 0.4, 0.8, 1.5)
  M.snd_hurt = synth(0.12, 300, 120, 0.4, 0.35, 6)
  M.snd_magic = synth(1.4, 90, 900, 0.5, 0.9, 1.8)
  M.snd_exit = synth(1.0, 220, 880, 0.15, 0.6, 1.6)
  M.snd_move = synth(0.05, 660, 660, 0, 0.25, 2)
  M.snd_select = synth(0.12, 520, 1040, 0, 0.3, 3)
  M.snd_back = synth(0.12, 520, 260, 0, 0.3, 3)
  M.snd_music = synth(2.0, 55, 55, 0.05, 0.3, 0.2)
  -- each callout its own sound: low health a falling pair, the food a sour drop, a theft a quick slide, a dread a
  -- low swell, a big blast a rising chime, a charm or an elixir a bright one
  M.snd_call[M.CALL_LOW] = synth(0.45, 440, 220, 0.05, 0.45, 2.2)
  M.snd_call[M.CALL_FOOD] = synth(0.35, 320, 160, 0.3, 0.4, 3)
  M.snd_call[M.CALL_STEAL] = synth(0.25, 900, 300, 0.2, 0.35, 4)
  M.snd_call[M.CALL_DREAD] = synth(0.9, 70, 110, 0.35, 0.5, 1.4)
  M.snd_call[M.CALL_BLAST] = synth(0.6, 520, 1560, 0.05, 0.35, 2.5)
  M.snd_call[M.CALL_CHARM] = synth(0.4, 880, 1760, 0, 0.3, 3)
  M.snd_call[M.CALL_ELIXIR] = synth(0.4, 660, 1320, 0, 0.3, 3)
  pcm = {}
end

return M
