/* Tramontane's sound (sound.c): made in code at load, no audio files. Wood, canvas, wind and a ship's bell. */
#ifndef TRAMONTANE_SOUND_H
#define TRAMONTANE_SOUND_H

#include <stdint.h>

typedef enum {
  TS_MOVE,    /* the cursor hops: a small wooden tick */
  TS_PICK,    /* a wind, a ship or a square chosen: a soft bell note */
  TS_BACK,    /* a pick stepped back: a soft falling note */
  TS_CONFIRM, /* a move made: two notes rising */
  TS_SAIL,    /* a ship sets out: a breath of wind */
  TS_LAND,    /* a ship comes to its square: a hollow knock */
  TS_CAPTURE, /* a ship taken: a low thump and two notes rising */
  TS_CARD,    /* the winds change hands: a paper slide */
  TS_TURN,    /* the turn comes round: two strokes of a ship's bell */
  TS_END,     /* the game ends: a rising arpeggio and a held chord */
  TS_COUNT
} ts_sound;

void ts_sound_init(void);
/* play now (vol 0..1 of the sound's level; pitch 1 = as made) */
void ts_sound_play(ts_sound s, float vol, float pitch);
/* play after `delay` seconds (ts_sound_update counts it down) */
void ts_sound_later(ts_sound s, float vol, float pitch, float delay);
void ts_sound_update(float dt);
/* every play since load: a bit per sound kind, and how many (the game.snd_* debug fields) */
int32_t ts_sound_kinds(void);
int32_t ts_sound_plays(void);

#endif
