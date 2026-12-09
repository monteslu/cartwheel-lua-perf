-- Pirates in Lua: the generated sounds (../pirates-c/src/sound.h): noise bursts, wood resonance and metal chimes,
-- and the sea's ambience. An independent noise state keeps sound generation out of the game's RNG. Every sample is
-- made with the C game's float arithmetic (each operation rounded to 32 bits, C's sinf and expf), once, at init.
local cw = cw
local F = math.fround
local floor = math.floor

local M = { S_CANNON = 0, S_HIT = 1, S_CARGO = 2, S_BANK = 3, S_UPGRADE = 4, S_COUNT = 5 }
local S_CANNON, S_HIT, S_CARGO, S_BANK, S_COUNT = 0, 1, 2, 3, 5

-- what a reload keeps: the sounds, the voice of the sea, the counts the checks read
local P = persist.pirates_sound
if not P then
  P = { sounds = {}, events = { [0] = 0, 0, 0, 0, 0 }, cell = nil, sea_sound = 0, sea_voice = 0, ready = false }
  persist.pirates_sound = P
end
M.events = P.events

local TAU = F(6.2831853)
local sinf, expf = cw.sinf, cw.expf -- C's own (a double sine rounded to 32 bits is now and then one step off)

function M.init()
  if not cw.audio_init(nil) then cw.warn("pirates: audio initialization failed"); return end
  local pcm = {}
  local noise_state = 0x918ba31
  local RATE = F(48000.0)
  for kind = 0, S_COUNT - 1 do
    local duration = kind == S_CANNON and F(.85) or kind == S_HIT and F(.36) or kind == S_CARGO and F(.22) or F(.65)
    local count = floor(F(duration * 48000))
    local low = 0.0
    local hz = kind == S_CARGO and 790.0 or kind == S_BANK and 1046.0 or 660.0
    for i = 0, count - 1 do
      local t = F(i / RATE)
      noise_state = noise_state ~ ((noise_state << 13) & 0xffffffff)
      noise_state = noise_state ~ (noise_state >> 17)
      noise_state = noise_state ~ ((noise_state << 5) & 0xffffffff)
      local noise = F(F((noise_state & 65535) / F(32767.5)) - 1)
      low = F(low + F(F(.055) * F(noise - low)))
      local sample
      if kind == S_CANNON then
        local boom = F(sinf(F(TAU * F(F(65 * t) - F(F(22 * t) * t)))) * expf(F(-t * 8)))
        sample = F(F(F(F(.58) * boom) + F(F(F(.8) * low) * expf(F(-t * 4)))) + F(F(F(.22) * noise) * expf(F(-t * 65))))
      elseif kind == S_HIT then
        sample = F(F(F(F(.32) * noise) * expf(F(-t * 35))) + F(F(F(.3) * sinf(F(F(TAU * 173) * t))) * expf(F(-t * 22))))
      else
        local base = F(TAU * hz)
        sample = F(F(F(.18) * F(sinf(F(base * t)) + F(F(.4) * sinf(F(F(base * F(2.71)) * t))))) * expf(F(-t * 13)))
        if kind ~= S_CARGO and t > F(.11) then
          local u = F(t - F(.11))
          sample = F(sample + F(F(F(.16) * sinf(F(F(base * F(1.5)) * u))) * expf(F(-u * 10))))
        end
      end
      local fade = F(F(duration - t) * 100)
      if fade > 1 then fade = 1 end
      local attack = F(t * 1800)
      if attack > 1 then attack = 1 end
      pcm[i + 1] = F(F(sample * attack) * fade)
    end
    P.sounds[kind] = cw.sound_from_pcm(pcm, count, 1, 48000, nil)
  end
  P.cell = cw.debug_field("pirates.sound_events", "i32", S_COUNT)
  for i = 0, S_COUNT - 1 do cw.debug_set(P.cell, P.events[i], i) end
  P.sea_sound = cw.sound_load("audio/sea.wav", { mode = cw.SOUND_SAMPLE, max_voices = 1 })
  P.sea_voice = cw.audio_play(P.sea_sound, { volume = .23, loop = true, fade_in = 2.0, priority = 1 })
  P.ready = true
end

local play_desc = { volume = .65, pan = 0.0, pitch = 1 }
function M.play(kind, x)
  local events = P.events
  events[kind] = events[kind] + 1
  if P.cell then cw.debug_set(P.cell, events[kind], kind) end
  if not P.ready then return end
  local pan = x / 50
  if pan > .8 then pan = .8 elseif pan < -.8 then pan = -.8 end
  play_desc.pan = pan
  cw.audio_play(P.sounds[kind], play_desc)
end

return M
