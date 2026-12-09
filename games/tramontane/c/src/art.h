/* Tramontane: ship, chart and marker geometry, built in code from our own designs (art.c). */
#ifndef TRAMONTANE_ART_H
#define TRAMONTANE_ART_H

#include "three.h"

/* the fleets' enamel (rgb 0..1): 0 Crimson, 1 Cobalt */
const float *art_fleet_color(int side);
/* a ship model of that fleet on its round plinth, base at y 0, bow toward -z, vertex colours; lead: the lead boat */
t3_geometry *art_ship_geometry(int side, bool lead);
/* the chart: a five by five sea of squares (one metre each) centred at the origin, facing up at y 0, with both
 * harbours marked */
t3_geometry *art_chart_geometry(void);
/* a flat outline of a rectangle (half sizes, line width) and a flat disc, at y 0 facing up, white */
t3_geometry *art_rect_ring_geometry(float hw, float hd, float line);
t3_geometry *art_disc_geometry(float r);
/* the table top: walnut planks along x (centred, facing up at y 0, vertex colours) */
t3_geometry *art_wood_top_geometry(float half_x, float half_z, float plank);

#endif
