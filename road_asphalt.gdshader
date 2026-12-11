shader_type spatial;
render_mode cull_disabled, diffuse_burley, specular_schlick_ggx;

// Genuine asphalt for top-down road ribbons.
// UV2 = vec2(lateral_px, along_px): lateral spans the built asphalt
// (-(w/2+shoulder)..+(w/2+shoulder), see the `shoulder` uniform) and drives
// the painted markings from the authored `road_width`; along_px (cumulative
// center-line distance) spaces the dashes.
// Grain lives in WORLD space (world_xz) so overlapping ribbons at
// junctions share one continuous surface instead of showing seams.
// Multi-octave detail from ~900px tonal patches down to ~3px sand, plus
// micro normal perturbation, so close-ups read as crisp aggregate.
// All detail is smooth value noise (never per-pixel hash), so nothing
// aliases or reads as blocky pixels when minified.
// EXTREME (detail_level 3) switches to the rougher reference pour: broad
// gradient-noise patchwork (no axis-aligned value-noise squares), stronger
// tonal break-up, dense exposed aggregate with pits, darker tar-sealed
// cracks with real relief, and a height-derived world-space NORMAL via
// screen derivatives so the rough pile catches directional light.
// Bare asphalt keeps a subtle, broad rough-specular lobe (compacted fines
// and dust, not wet gloss): a low-frequency sheen mask lets the sun and
// headlights ruffle across the road instead of the surface reading dead
// flat, strongest in rain-washed/compacted patches and on the fine stone
// picks.
// The double-yellow centre line is the deliberate exception to the matte
// road: near-mirror roughness plus full specular, so oncoming car
// headlights throw a hard bright streak down it while white dashes and
// edge lines keep their rougher bead-sheen.
// Per-lane rear-wheel tracks are burnished lighter and glossier than the
// surrounding asphalt, catch a broad rough-specular sheen under headlights
// at night, and fade out across junction boxes (COLOR.g mask).
// Aged stretches are netted with tar-sealed cracks: a warped cell-border
// network (long tar snakes with Y-branches) plus a patchy fine alligator
// mesh, sampled in world space so the network is continuous across ribbon,
// fillet and underlay seams. The matte tar is drawn after the paint at a
// faint 15% opacity (TAR_OPACITY), so a crack crosses a marking as a soft
// stain instead of stopping at it or reading as a solid black snake.
// median_half > 0 clears paint and wheel tracks from the center band of
// divided avenues, including the gaps where a raised median island gives
// way to intersections and crossings. The median's lane exists in the road
// geometry but no traffic drives it, so it must not read as a painted,
// burnished center lane.

varying vec2 world_xz;

// NOTE: uniforms below are LINEAR-space values (no source_color hint),
// so what is written is what the lighting math uses. (An sRGB-hinted
// 0.225 would convert to ~0.04 linear and render near-black.)

// Asphalt tone: #a1a1a1 sRGB picked in the preview picker, converted to
// linear (0.3564). dark/light keep the shipped 0.44x / 1.53x relationship
// that shapes the aggregate grain.
uniform vec3 asphalt_base = vec3(0.3564, 0.3564, 0.3564);
uniform vec3 asphalt_dark = vec3(0.1568, 0.1568, 0.1568);
uniform vec3 asphalt_light = vec3(0.5453, 0.5453, 0.5453);

uniform vec3 edge_paint = vec3(0.60, 0.60, 0.585);
uniform vec3 center_paint = vec3(0.55, 0.38, 0.07);

// Tire wear: rear-wheel half-track and polished-band half-width, in world
// px. 82 matches TrafficCar's wheel spacing (car.gd _emit_skids derives
// half.y * 0.75 from the ~275px-wide car sprite, ~81px); 27 was a little
// wider than the 20px skid strip because the burnished zone spreads.
// Bumped 20% then 10% wider (35.64) and 15% further apart (94.3); a 48px
// edge roll-off keeps them reading as diffuse burnished rubber rather
// than painted stripes. Widened another 20% (42.77) so the core plus its
// roll-off nearly meet at the lane centre, reading as one broad worn band.
const float TIRE_TRACK_PX = 82.0 * 1.15;
const float TIRE_HALF_PX = 27.0 * 1.20 * 1.10 * 1.20;
const float TIRE_EDGE_PX = 48.0; // soft fade either side of the core
const float TIRE_RIM_PX = 30.0; // rubber fringe fades out this far from the core

// Aged tar/crack network strength. 0.15 keeps the sealed cracks as a faint
// stain on the asphalt: they still cross the markings and catch a little
// light, but never dominate the surface read.
const float TAR_OPACITY = 0.15;

// MUTCD lane-line rhythm: 10 ft painted / 30 ft gap (25% duty). At the
// project's 1x world (~132 px per metre) that is a 12 m period, so a lane
// divider reads as a proper long dash instead of a dotted texture. Keep this
// in world px: UV2.y is cumulative center-line distance in world px.
const float LANE_DASH_PERIOD = 1560.0;

uniform float road_width = 1520.0;
uniform int lane_count = 2; // 1..6 interior dividers derive from this
uniform int center_style = 1; // 0 = double yellow, 1 = dashed white, 2 = none
// Parallel-parking bay per curb, inside the authored road width (px). The
// travel carriageway is `road_width - 2 * parking_w`; lane paint, edge lines
// and tire wear are laid out inside that band, leaving the bay as plain
// asphalt for parked cars. 0 = ordinary curbside travel lane.
uniform float parking_w = 0.0;
// 0 on helper patches (junction fillets, crosswalk underlays) that reuse
// this material but have no lane geometry for the tracks to follow.
uniform float tire_wear = 1.0;
// Half-width of the center median band on divided avenues (px); 0 = none.
// Covers the island top plus its sloped skirt (see city_3d.gd
// MEDIAN_PAINT_HALF) so nothing peeks out from under the raised island.
uniform float median_half = 0.0;
// Unpainted asphalt shoulder grown OUTSIDE the authored road width, per
// side (city_3d.gd ROAD_SHOULDER). Lane/edge paint and tire tracks stay on
// `road_width`; only the gutter band follows the real asphalt edge, which
// sits `shoulder` past the paint half-width. 0 on helper patches.
uniform float shoulder = 0.0;

// Procedural detail budget (quality.gd `shader_detail`):
//   3 = extreme rougher pour (gradient-noise patchwork, dense exposed
//       aggregate + pits, darker tar cracks with relief, height-derived
//       normal; the warm grade stays on every tier, not gated here).
//   2 = full authored look (~200 hash samples/px: fbm octaves, tar crack
//       network, chip wear),
//   1 = mid: keeps the tar network and the tonal break-up but drops the
//       finest octaves and the alligator mesh,
//   0 = low: cheapest path (~30 hash samples/px). No crack network, one
//       noise field reused across the grain terms. The road still reads as
//       asphalt (tone, markings, tire wear) which is what a fill-rate-bound
//       Chromebook-class GPU needs: the asphalt shader covers most of the
//       screen, so its per-pixel cost dominates the whole frame.
uniform int detail_level = 2;

void vertex() {
	world_xz = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xz;
}

float hash21(vec2 p) {
	// Precision-safe for large world coords: the small multiply first
	// keeps every intermediate tiny, so fine (~3px) octaves stay clean
	// even 13000px from the origin (a big-multiply-first hash
	// quantizes out there and the grain goes flat/blotchy).
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	float a = hash21(i);
	float b = hash21(i + vec2(1.0, 0.0));
	float c = hash21(i + vec2(0.0, 1.0));
	float d = hash21(i + vec2(1.0, 1.0));
	return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

float fbm(vec2 p) {
	float v = 0.0;
	float a = 0.5;
	for (int i = 0; i < 4; i++) {
		v += a * vnoise(p);
		p = p * 2.03 + vec2(17.3, 9.1);
		a *= 0.5;
	}
	return v;
}

float fbm3(vec2 p) {
	float v = 0.0;
	float a = 0.5;
	for (int i = 0; i < 3; i++) {
		v += a * vnoise(p);
		p = p * 2.11 + vec2(11.7, 5.3);
		a *= 0.5;
	}
	return v;
}

float fbm2(vec2 p) {
	float v = 0.0;
	float a = 0.5;
	for (int i = 0; i < 2; i++) {
		v += a * vnoise(p);
		p = p * 2.11 + vec2(11.7, 5.3);
		a *= 0.5;
	}
	return v;
}

vec2 grad22(vec2 p) {
	vec2 g = vec2(hash21(p), hash21(p + vec2(31.73, 17.19))) * 2.0 - 1.0;
	return g * inversesqrt(max(dot(g, g), 1.0e-4));
}

float gnoise(vec2 p, float gain) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	// Quintic fade: the value-noise cubic still leaves a faint straight
	// crease where two cells meet, readable as a grid once the aggregate
	// fades at driving/editor zoom.
	vec2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
	float a = dot(grad22(i), f);
	float b = dot(grad22(i + vec2(1.0, 0.0)), f - vec2(1.0, 0.0));
	float c = dot(grad22(i + vec2(0.0, 1.0)), f - vec2(1.0, 1.0));
	float d = dot(grad22(i + vec2(1.0, 1.0)), f - vec2(1.0, 1.0));
	float n = mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
	n = clamp(n * 1.4142136, -1.0, 1.0) * 0.5 + 0.5;
	return clamp((n - 0.5) * gain + 0.5, 0.0, 1.0);
}

float gfbm2(vec2 p, float gain) {
	mat2 rot = mat2(vec2(0.8, 0.6), vec2(-0.6, 0.8));
	float a = gnoise(p, gain);
	float b = gnoise(rot * p * 2.07 + vec2(19.7, 7.3), gain);
	return a * 0.64 + b * 0.36;
}

// Distance to the nearest border of a jittered cell lattice, in cell units:
// ~0 on a border, growing toward a cell's middle. Cracks follow the borders,
// so this gives a branching (Y-junction) network with no texture and no UV
// seams, stretched by whatever warp the caller adds. 3x3 search is exact for
// one point per cell.
float cell_border(vec2 p) {
	vec2 n = floor(p);
	vec2 f = fract(p);
	float d1 = 8.0;
	float d2 = 8.0;
	for (int j = -1; j <= 1; j++) {
		for (int i = -1; i <= 1; i++) {
			vec2 g = vec2(float(i), float(j));
			vec2 o = vec2(hash21(n + g + vec2(3.7, 1.3)),
				hash21(n + g + vec2(11.9, 7.1)));
			vec2 r = g + o - f;
			float d = dot(r, r);
			if (d < d1) {
				d2 = d1;
				d1 = d;
			} else if (d < d2) {
				d2 = d;
			}
		}
	}
	return sqrt(d2) - sqrt(d1);
}

void fragment() {
	vec2 w = world_xz; // pixels == world units: seamless across ribbons
	float lateral = UV2.x;
	float along = UV2.y;
	float half_w = road_width * 0.5;
	// The parking bay is part of the asphalt but outside the carriageway.
	float drive_half = max(half_w - parking_w, 1.0);

	// Divided-avenue center band: the raised island hides the asphalt for
	// most of its run, but its gaps at junctions/crossings would otherwise
	// expose a center line and burnished center-lane tracks. Keep them off
	// the whole band. Soft edge avoids a hard lateral seam.
	float median_keep = 1.0;
	if (median_half > 0.5) {
		median_keep = smoothstep(median_half, median_half + 12.0, abs(lateral));
	}

	// --- broad tonal patches: repairs, sun-bleaching, patchy wear ---
	// The density of this noise stack is the single largest per-pixel cost in
	// the game (asphalt fills most of a top-down frame), so `detail_level`
	// trades octaves for frame rate instead of switching the look off.
	float patch;
	float mottle;
	float grain;
	float grain2;
	float stone;
	float stone_b;
	float sand;
	float sand_b;
	bool is_extreme = detail_level >= 3;
	if (is_extreme) {
		// Rougher reference pour: broad fields on gradient noise so the
		// sun-bleached patchwork stays organic (no axis-aligned squares)
		// once the aggregate fades at driving/editor zoom.
		vec2 ewarp = vec2(gnoise(w * 0.006 + vec2(1.3, 9.7), 1.6),
			gnoise(w * 0.006 + vec2(14.9, 2.1), 1.6)) - 0.5;
		vec2 fw = w + ewarp * 34.0;
		patch = gfbm2(w * 0.0011 + vec2(2.7, 8.3), 1.9);
		mottle = gfbm2(fw * 0.011 + vec2(9.4, 3.3), 1.9);
		grain = vnoise(w * 0.038 + vec2(7.7, 3.1));
		grain2 = vnoise(w * 0.085 + vec2(1.3, 9.7));
		stone = vnoise(w * 0.16 + vec2(3.1, 8.7));
		stone_b = vnoise(w * 0.16 + vec2(13.3, 1.1));
		sand = vnoise(w * 0.31 + vec2(9.2, 1.7));
		sand_b = vnoise(w * 0.31 + vec2(4.4, 11.9));
	} else if (detail_level >= 2) {
		patch = fbm(w * 0.0011);
		// --- medium aggregate mottling, ~90px blobs ---
		mottle = vnoise(w * 0.011);
		// --- coarse grain, ~26px soft blobs ---
		grain = vnoise(w * 0.038 + vec2(7.7, 3.1));
		grain2 = vnoise(w * 0.085 + vec2(1.3, 9.7));
		// --- fine aggregate stones, ~6px ---
		stone = vnoise(w * 0.16 + vec2(3.1, 8.7));
		stone_b = vnoise(w * 0.16 + vec2(13.3, 1.1));
		// --- very fine sand, ~3px ---
		sand = vnoise(w * 0.31 + vec2(9.2, 1.7));
		sand_b = vnoise(w * 0.31 + vec2(4.4, 11.9));
	} else {
		// Low/mid: three samples serve every grain term. At gameplay zoom the
		// 3px/6px octaves are below a pixel anyway, and the tonal + mottling
		// pair is what actually reads.
		patch = vnoise(w * 0.0011);
		mottle = vnoise(w * 0.011);
		grain = vnoise(w * 0.038 + vec2(7.7, 3.1));
		grain2 = grain;
		stone = vnoise(w * 0.16 + vec2(3.1, 8.7));
		stone_b = stone;
		sand = stone;
		sand_b = grain;
	}

	vec3 col = asphalt_base;
	float footprint = length(fwidth(w));
	if (is_extreme) {
		// Stronger tonal break-up: sun-bleached repairs against worn dark
		// stretches, like the reference photo.
		col *= 0.90 + (patch - 0.5) * 0.26;
		col *= 0.94 + (mottle - 0.5) * 0.18;
		col *= 0.96 + (grain - 0.5) * 0.12;
		col *= 0.97 + (grain2 - 0.5) * 0.08;
		col *= 0.975 + (stone - 0.5) * 0.12;
		col *= 0.985 + (sand - 0.5) * 0.08;
	} else {
		col *= 0.94 + (patch - 0.5) * 0.14;
		col *= 0.96 + (mottle - 0.5) * 0.10;
		col *= 0.97 + (grain - 0.5) * 0.09;
		col *= 0.98 + (grain2 - 0.5) * 0.05;
		col *= 0.985 + (stone - 0.5) * 0.07;
		col *= 0.99 + (sand - 0.5) * 0.05;
	}
	// Warm-realistic grade on every tier: sun-baked brown tint in the broad
	// patch field plus a touch more micro contrast, like the reference's
	// golden asphalt.
	col *= vec3(1.035, 1.0, 0.93);
	col *= vec3(1.03, 0.99, 0.94) + (patch - 0.5) * vec3(0.10, 0.02, -0.08);
	col *= 0.985 + (stone - 0.5) * 0.06 + (sand - 0.5) * 0.04;

	// soft light/dark flecks: smoothstepped blobs, capped low so the
	// surface stays even instead of speckling into pixels
	float light_fleck = smoothstep(0.68, 0.92, grain2 * 0.6 + grain * 0.4);
	float dark_fleck = smoothstep(0.32, 0.08, grain * 0.6 + grain2 * 0.4);
	float fleck_gain = is_extreme ? 0.30 : 0.16;
	col = mix(col, asphalt_light, light_fleck * fleck_gain);
	col = mix(col, asphalt_dark, dark_fleck * fleck_gain);

	// individual aggregate stones glinting: high-frequency picks kept
	// small so they read as texture, not noise
	float bright_speck;
	float dark_speck;
	float speck_gain;
	if (is_extreme) {
		// Dense exposed aggregate like the reference: lower thresholds so
		// many more stones resolve, higher gain so they read as rough pile.
		bright_speck = smoothstep(0.62, 0.88, sand * 0.55 + stone * 0.45);
		dark_speck = smoothstep(0.38, 0.12, sand_b * 0.55 + stone * 0.45);
		speck_gain = 0.48;
	} else {
		bright_speck = smoothstep(0.78, 0.95, sand * 0.55 + stone * 0.45);
		dark_speck = smoothstep(0.22, 0.05, sand_b * 0.55 + stone * 0.45);
		speck_gain = 0.28;
	}
	col = mix(col, asphalt_light, bright_speck * speck_gain);
	col = mix(col, asphalt_dark, dark_speck * speck_gain);
	// Small ravelled pits: sparse dark pocks that only resolve up close,
	// faded by pixel footprint so distant roads never shimmer.
	float pit = 0.0;
	if (is_extreme) {
		float pit_n = vnoise(w * 0.21 + vec2(11.3, 6.7)) * 0.65 + stone * 0.35;
		float pit_fade = 1.0 - smoothstep(6.0, 14.0, footprint);
		pit = smoothstep(0.80, 0.93, pit_n) * pit_fade;
		col *= 1.0 - pit * 0.38;
	}

	// --- tire wear: two polished wheel tracks per lane ---
	// Traffic rides lane centres (traffic.gd _pick_lane_offset), leaving a
	// pair of rear-wheel paths either side of every lane centre. Years of
	// rubber burnish the aggregate and work oils into it, so the tracks
	// read lighter and glossier than the surrounding asphalt, ringed by a
	// faint dark rubber fringe. Drawn from lane geometry (not fixed road
	// fractions) so the stripes stay under the wheels on every width.
	float lane_w = (road_width - 2.0 * parking_w)
		/ max(float(lane_count), 1.0);
	float wear = 0.0;      // polished core (0..1)
	float wear_rim = 0.0;  // rubber fringe just outside the core
	for (int i = 0; i < 6; i++) {
		if (i >= lane_count) {
			break;
		}
		float lane_c = -drive_half + (float(i) + 0.5) * lane_w;
		for (int t = 0; t < 2; t++) {
			float side = (t == 0) ? -1.0 : 1.0;
			float d = abs(lateral - (lane_c + side * TIRE_TRACK_PX));
			wear = max(wear, 1.0 - smoothstep(TIRE_HALF_PX - TIRE_EDGE_PX,
				TIRE_HALF_PX + TIRE_EDGE_PX, d));
			wear_rim = max(wear_rim, 1.0 - smoothstep(TIRE_HALF_PX + 6.0,
				TIRE_HALF_PX + TIRE_RIM_PX, d));
		}
	}
	// Junction boxes have no consistent wheel paths: use the per-row
	// junction keep mask (COLOR.g) to fade every road's tracks out across
	// the box instead of striping straight through it.
	wear *= COLOR.g * tire_wear * median_keep;
	wear_rim *= COLOR.g * tire_wear * median_keep;
	// Long uneven stretches: repaved lanes and clean rain-washed patches
	// lose the polish, so modulate with broad + fine noise instead of a
	// clean vector band (which would read as painted stripes).
	float wear_patch = 0.45 + 0.55 * smoothstep(0.28, 0.72,
		detail_level >= 2 ? fbm3(w * 0.0014 + vec2(5.1, 17.9)) : patch);
	float wear_scuff = 0.78 + 0.22 * smoothstep(0.25, 0.75, stone * 0.55 + sand * 0.45);
	wear *= wear_patch * wear_scuff;
	float rim = clamp(wear_rim - wear, 0.0, 1.0) * wear_patch;
	col *= 1.0 - rim * 0.06;
	// Polished track: lift the aggregate and gloss it up. Kept subtle so
	// it reads as wear rather than freshly painted lanes.
	wear = clamp(wear, 0.0, 1.0);
	col = mix(col, col * 1.26 + vec3(0.018), wear * 0.72);
	// Burnished rubber keeps a broad, rough specular lobe: headlight spots
	// smear along the tracks at night instead of being swallowed by the
	// matte aggregate. Keep the lobe rough (0.40, not mirror-smooth) so it
	// reads as worn rubber sheen, and push SPECULAR well above raw asphalt.
	// The drop is deeper than the first pass (0.55 vs 0.40) so the band
	// returns roughly twice the specular energy, per the "twice as
	// reflective" tire-wear pass; combine with the full SPECULAR target at
	// the end of the shader if the tracks need another step up.
	float rough = 0.95 - wear * 0.55 - (mottle - 0.5) * 0.04;
	// micro surface variation: stones polish / pits dull the finish
	rough += (stone - 0.5) * 0.10 + (sand - 0.5) * 0.08;

	// --- subtle rough specular on the bare aggregate ---
	// Even dry asphalt is not a pure diffuse surface: the compacted film of
	// fines and dust on top keeps a faint broad lobe. Drive it from
	// low-frequency noise (rain-washed and compacted patches) plus the fine
	// stone picks, so sunlight and night headlights ruffle across the road
	// in soft bands instead of the surface reading dead flat. The lobe stays
	// high-roughness (above ~0.75) so it reads as a diffuse sheen, not wet
	// gloss, and the world-space noise keeps ribbon seams invisible.
	float sheen = smoothstep(0.34, 0.82,
		detail_level >= 2 ? fbm3(w * 0.00055 + vec2(41.3, 8.7)) : patch);
	float sheen_pick = smoothstep(0.55, 0.95, stone * 0.55 + sand * 0.45);
	float asphalt_spec = 0.32 + sheen * 0.10 + sheen_pick * 0.05;
	rough -= sheen * 0.07 + sheen_pick * 0.03;
	// Compressed/damp patches read a hair darker, so the added sheen lifts
	// their highlights without lightening the overall road tone.
	col *= 1.0 - sheen * 0.04;

	// --- faint dusty film toward the gutters (kept subtle) ---
	// Bands at the real asphalt edge (paint half + outward shoulder), not
	// at the painted lane width.
	float edge_d = half_w + shoulder - abs(lateral);
	float gutter = 1.0 - smoothstep(0.0, 70.0, edge_d);
	col *= 1.0 - gutter * 0.07;
	rough += gutter * 0.015;

	// --- tar-sealed cracks (aged, sun-baked pavement) ---
	// The look being matched: bleached asphalt netted with long, wandering
	// hairline cracks that a maintenance crew has flooded with hot tar. The
	// tar reads as a near-black matte snake a few px wide with a dull
	// squeegee halo, it branches in Ys, and it runs straight over the
	// painted markings (sealing is done on top of the paint) instead of
	// stopping at them.
	// Two scales:
	//  - cell_border() on a strongly warped lattice at ~1.2 road widths
	//    gives the long tar snakes and their branches (the dominant read).
	//  - a fine noise level set gives the small alligator mesh between
	//    them, gated to patches so most of the surface stays intact.
	// Both are sampled in WORLD space, so ribbons, junction fillets and
	// crosswalk underlays share one continuous network: a crack must not
	// stop at a mesh seam. A low-frequency condition field thins the tar on
	// freshly repaved stretches so the whole map is not equally broken.
	// The whole crack stack (warped cell lattice + alligator mesh, ~20 noise
	// samples) is skipped on the low preset; there it would cost more than
	// the rest of the shader for a 15%-opacity stain on distant pavement.
	float tar_mask = 0.0;
	float tar_halo = 0.0;
	float tar_fresh = 0.0;
	float tar_grit = 0.5;
	float tar_grit2 = 0.5;
	float bead_burst = 0.0;
	// Extreme shows the rougher reference pour: cracks read as dark sealed
	// snakes, not a faint stain. LOW-HIGH keep the subtle 15% stain.
	float tar_opacity = is_extreme ? 0.55 : TAR_OPACITY;
	float crack_aa = max(footprint * 0.70, 0.30);
	if (detail_level >= 1) {
	float crack_zone = smoothstep(0.36, 0.64, fbm2(w * 0.0008 + vec2(43.1, 71.9)));
	vec2 crack_warp = (vec2(fbm2(w * 0.0016 + vec2(5.3, 19.7)),
		fbm2(w * 0.0016 + vec2(31.1, 7.9))) - vec2(0.44)) * 480.0;
	// A higher-frequency jag: real cracks open in short steps and kinks, not
	// clean arcs. ~20px of jitter per ~125px keeps the run wandering.
	crack_warp += (vec2(vnoise(w * 0.0080 + vec2(3.3, 7.7)),
		vnoise(w * 0.0080 + vec2(9.9, 1.1))) - vec2(0.5)) * 40.0;
	// Cell-unit distance * (cell_px / 2) = px from the crack line (F2-F1
	// grows at ~2x the distance from the bisector).
	float border_px = cell_border((w + crack_warp) * (1.0 / 760.0)) * 380.0;
	// Not every border is open along its whole length: a real crack tapers
	// out, stops, and picks up again down the line. Letting stretches fade
	// to nothing breaks the lattice into dead-ending branches; a closed web
	// of cells reads as cracked mud, not tar snakes.
	float crack_life = smoothstep(0.32, 0.61, fbm2(w * 0.0024 + vec2(53.1, 23.7)));
	// Bead width varies along a run: tight where the pavement still
	// grips, wider where the crack opened and took more tar.
	float bead_noise = detail_level >= 2 ? vnoise(w * 0.0068 + vec2(61.3, 8.7))
		: crack_life;
	// Occasionally a crew floods the crack and the bead widens into a long
	// smear. Keeping it on the same border (instead of a separate blob)
	// makes it hug the line like poured pitch rather than read as a stain.
	bead_burst = smoothstep(0.60, 0.74,
		vnoise(w * 0.0110 + vec2(23.9, 71.3))) * crack_life;
	float bead_w = (1.9 + 1.35 * smoothstep(0.24, 0.76, bead_noise))
		* (0.85 + 0.15 * crack_zone) * (0.75 + 0.25 * crack_life)
		+ bead_burst * 11.0;
	// Ragged the line edges: tar edges are never airbrushed-smooth. The
	// jitter grows with the smear so a wide patch has a torn outline, and
	// its samples double as the pitch's surface grain below.
	tar_grit = vnoise(w * 0.045 + vec2(37.1, 8.3));
	tar_grit2 = vnoise(w * 0.045 + vec2(8.3, 37.1));
	border_px += (tar_grit - 0.5) * (3.0 + bead_burst * 9.0);
	// AA from the real world-per-pixel footprint. A 5px line aliases badly
	// once minified; widening the smoothstep (and fading the peak below)
	// keeps distant roads from shimmering.
	// (crack_aa is computed once before the branch; see tar_opacity above.)
	float crack_keep = clamp(bead_w / (crack_aa * 1.6), 0.25, 1.0);
	float tar_core = 1.0 - smoothstep(bead_w - crack_aa * 0.75,
		bead_w + crack_aa * 0.75, border_px);
	tar_halo = 1.0 - smoothstep(bead_w * 1.7 + 1.2 - crack_aa * 1.5,
		bead_w * 1.7 + 1.2 + crack_aa * 1.5, border_px);
	// Fine alligator mesh: a level set of low-passed noise. Width is
	// threshold / gradient, so keep the threshold tiny (~2px) and scale
	// it with the pixel footprint for minification. Capped at 0.70: the
	// web should support the tar snakes, not read as a second network.
	float crack_fine = 0.0;
	if (detail_level >= 2) {
		float fine_zone = smoothstep(0.31, 0.56, fbm2(w * 0.0031 + vec2(88.1, 15.7)));
		float fine_d = abs(fbm2(w * 0.0075 + vec2(3.7, 91.3)) - 0.36);
		float fine_hi = 0.046 + crack_aa * 0.012;
		crack_fine = (1.0 - smoothstep(0.004, fine_hi, fine_d))
			* fine_zone * (0.45 + 0.55 * crack_zone) * (0.55 + 0.45 * crack_life) * 0.70
			* clamp(1.0 / (1.0 + crack_aa * 0.20), 0.30, 1.0);
	}
	// Tar is not uniformly fresh: weathered runs read grey-brown, recently
	// sealed ones stay pitch dark.
	tar_fresh = smoothstep(0.30, 0.58, fbm2(w * 0.0052 + vec2(17.3, 41.9)));
	tar_mask = clamp((tar_core * (0.90 + 0.10 * tar_fresh) * (0.85 + 0.15 * crack_life)
		+ crack_fine * 1.00) * crack_keep, 0.0, 1.0);
	}

	// --- painted markings, gently worn ---
	float edge_inset = 60.0;
	float edge_w = 18.0; // ~5.5 in at 1x: MUTCD edge line 4-6 in
	float edge_band = abs(abs(lateral) - (drive_half - edge_inset));
	float edge_line = 1.0 - smoothstep(edge_w * 0.5 - 2.0, edge_w * 0.5 + 5.0, edge_band);

	// --- lane + center paint (procedural from lane_count) ---
	// Interior dividers sit at -half + i * lane_w. On even lane counts
	// one divider lands exactly at 0 and is styled as the center line;
	// all other dividers are dashed white lane lines.
	float lane_line = 0.0;
	float lane_hw = 8.0;
	for (int i = 1; i < 6; i++) {
		if (i >= lane_count) {
			break;
		}
		float div_pos = -drive_half + float(i) * lane_w;
		if (abs(div_pos) < 1.0) {
			continue; // center divider: painted below as center_style
		}
		if (abs(lateral) > drive_half - edge_inset - 24.0) {
			continue; // keep lane dashes clear of the edge lines
		}
		float b = abs(abs(lateral) - abs(div_pos));
		float ln = 1.0 - smoothstep(lane_hw - 1.0, lane_hw + 3.0, b);
		// MUTCD lane-line rhythm: a 10 ft stroke / 30 ft gap (25% duty),
		// i.e. a 12 m period. The old 480 px (~3.6 m) period read as a
		// dotted texture instead of a lane divider.
		float ph = fract(along / LANE_DASH_PERIOD);
		float dash = smoothstep(0.0, 0.03, ph) * (1.0 - smoothstep(0.24, 0.30, ph));
		lane_line = max(lane_line, ln * dash);
	}
	float center_line = 0.0;
	vec3 center_col = center_paint;
	if (center_style == 0) {
		// double yellow: two 4 in beads straddling the center (MUTCD: each
		// line 4-6 in wide with a 4 in gap, not the old wide 60 px split)
		float b = abs(abs(lateral) - 14.0);
		center_line = 1.0 - smoothstep(5.0, 8.0, b);
		center_col = center_paint;
	} else if (center_style == 1) {
		float b = abs(lateral);
		float ln = 1.0 - smoothstep(9.0, 14.0, b);
		float ph = fract(along / LANE_DASH_PERIOD);
		float dash = smoothstep(0.0, 0.03, ph) * (1.0 - smoothstep(0.27, 0.33, ph));
		center_line = ln * dash;
		center_col = vec3(0.62, 0.62, 0.60); // worn white, not yellow
	}
	if (lane_count <= 1) {
		lane_line = 0.0;
	}

	// wear: paint stays bright, thinned in soft patches (never eaten to stubs)
	float chip_e = fbm3(w * 0.006 + vec2(13.7, 5.2));
	float chip_c = fbm3(w * 0.006 + vec2(4.1, 29.9));
	// fine nibbling along paint edges so markings resolve crisply up close
	float chip_fine_e = vnoise(w * 0.05 + vec2(7.9, 21.3));
	float chip_fine_c = vnoise(w * 0.05 + vec2(29.1, 3.7));
	// Junction-aware marking masks from vertex COLOR (see city_3d.gd _ribbon):
	// COLOR.r = outer edge-line keep factor for this side of the strip
	// (left verts carry the left paint-line mask, right verts the right one,
	// interpolated across so each paint line fades with its own side),
	// COLOR.g = center-dash keep factor. 1 = open road, 0 = inside another
	// road's asphalt so markings stop at intersection borders instead of
	// running through the junction. Meshes without COLOR default to white.
	// Extreme wears the paint harder, like the reference: chipped yellow
	// beads and nibbled edge lines that expose the aggregate beneath.
	float paint_keep_lo = is_extreme ? 0.35 : 0.62;
	float paint_nib_lo = is_extreme ? 0.55 : 0.75;
	float edge_worn = edge_line * COLOR.r * mix(paint_keep_lo, 1.0, smoothstep(0.25, 0.75, chip_e + 0.18));
	float center_worn = center_line * COLOR.g * median_keep * mix(paint_keep_lo, 1.0, smoothstep(0.25, 0.75, chip_c + 0.18));
	float lane_worn = lane_line * COLOR.g * median_keep * mix(paint_keep_lo, 1.0, smoothstep(0.25, 0.75, chip_c + 0.18));
	edge_worn *= mix(paint_nib_lo, 1.0, smoothstep(0.3, 0.7, chip_fine_e + 0.15));
	center_worn *= mix(paint_nib_lo, 1.0, smoothstep(0.3, 0.7, chip_fine_c + 0.15));
	lane_worn *= mix(paint_nib_lo, 1.0, smoothstep(0.3, 0.7, chip_fine_c + 0.15));

	vec3 edge_col = edge_paint * (0.92 + 0.16 * mottle);
	center_col = center_col * (0.92 + 0.16 * mottle);
	vec3 lane_col = edge_paint * (0.92 + 0.16 * mottle);
	col = mix(col, edge_col, clamp(edge_worn, 0.0, 1.0) * 0.92);
	col = mix(col, center_col, clamp(center_worn, 0.0, 1.0) * 0.92);
	col = mix(col, lane_col, clamp(lane_worn, 0.0, 1.0) * 0.92);
	float paint_mask = max(clamp(edge_worn, 0.0, 1.0), max(clamp(center_worn, 0.0, 1.0), clamp(lane_worn, 0.0, 1.0)));

	// Double-yellow centre line, tracked separately from paint_mask: it is
	// the one marking that gets a near-mirror finish (see the roughness and
	// SPECULAR blocks below). White dashes/edge lines keep the rougher
	// bead-sheen so the road does not turn into a sheet of glass.
	float yellow_mask = 0.0;
	if (center_style == 0) {
		yellow_mask = clamp(center_worn, 0.0, 1.0);
	}

	// Tar tint: near-neutral black when fresh, grey-brown once sun-weathered,
	// with a dull squeegee halo on the asphalt beside the bead.
	vec3 tar_col = mix(vec3(0.046, 0.041, 0.036), vec3(0.016, 0.015, 0.014), tar_fresh);
	// Faint pitch mottling: without it a wide smear is a flat black cut-out
	// when the camera gets close.
	tar_col *= 0.78 + 0.44 * (tar_grit * 0.6 + tar_grit2 * 0.4);
	// LOW-HIGH: 15% opacity (TAR_OPACITY), a faint stain instead of a solid
	// black snake. Extreme uses tar_opacity so the sealed network reads as
	// dark snakes with relief, like the reference.
	col = mix(col, tar_col, tar_mask * tar_opacity);
	col *= 1.0 - tar_halo * (1.0 - tar_mask) * 0.03;

	// Paint finish: road paint is thermoplastic loaded with glass beads, so
	// it returns a broad, rough specular lobe instead of a mirror finish.
	// Fresh paint is semi-gloss; aged/chipped patches expose the matte
	// substrate, and tire-polished paint gets a touch glossier. The beads
	// make the markings much shinier than the asphalt around them, so the
	// lobe sits lower (0.24..0.70) than the bare aggregate: headlights and
	// the sun lay a bright streak along the marking, but the clamp keeps
	// white paint reading as sheen rather than a mirror. Yellow is the
	// deliberate exception, handled just below.
	float paint_age = clamp(chip_e * 0.45 + chip_c * 0.35 + chip_fine_e * 0.20, 0.0, 1.0);
	float paint_rough = 0.44;
	paint_rough += (paint_age - 0.5) * 0.14; // cure/wear patches
	paint_rough += (mottle - 0.5) * 0.06;
	paint_rough += (stone - 0.5) * 0.09; // aggregate showing through thin paint
	paint_rough -= wear * 0.12; // tire-polished paint is glossier
	paint_rough = clamp(paint_rough, 0.24, 0.70);
	// The yellow centre line is the exception: wet-looking, glass-bead
	// heavy thermoplastic in two solid beads, tuned to a near-mirror so
	// oncoming headlights throw a hard bright streak down the line instead
	// of a soft matte sheen. Kept just above 0.05 so the highlight stays a
	// readable streak rather than a single aliasing-hot pixel.
	float yellow_rough = 0.11;
	yellow_rough += (paint_age - 0.5) * 0.05;
	yellow_rough += (stone - 0.5) * 0.04;
	yellow_rough -= wear * 0.03; // tire-polished yellow is glossier still
	yellow_rough = clamp(yellow_rough, 0.05, 0.20);
	paint_rough = mix(paint_rough, yellow_rough, yellow_mask);
	rough = mix(rough, paint_rough, paint_mask);

	// Tar is a soft, matte seal: barely any specular in flat daylight, so
	// the bead stays black like the reference instead of catching a broad
	// grey sun glint (a high gloss lobe read as an embossed pale line).
	// A little roughness variation keeps headlights from missing it.
	float tar_rough = 0.80 - 0.10 * tar_fresh + (stone - 0.5) * 0.06;
	rough = mix(rough, tar_rough, tar_mask * tar_opacity);

	if (is_extreme) {
		// Height-derived normal: aggregate pile undulation minus the
		// recessed cracks/pits, recovered from screen derivatives so the
		// rough surface catches real directional light instead of painted
		// shading. The tar bead sits a few mm proud, so it adds relief
		// while the crack core cuts in.
		rough += pit * 0.10 + tar_mask * 0.08;
		rough -= wear * 0.02;
		float height = (mottle - 0.5) * 0.10 + (grain - 0.5) * 0.05
			+ (stone - 0.5) * 0.045 + (sand - 0.5) * 0.030
			+ (tar_grit - 0.5) * 0.05 * tar_mask
			- tar_mask * 0.35 - pit * 0.40 + wear * 0.02;
		vec2 edx = dFdx(w);
		vec2 edy = dFdy(w);
		float ehx = dFdx(height);
		float ehy = dFdy(height);
		float edet = edx.x * edy.y - edx.y * edy.x;
		vec2 egrad = vec2(0.0);
		if (abs(edet) > 0.00001) {
			egrad = vec2((ehx * edy.y - ehy * edx.y) / edet,
				(edx.x * ehy - edy.x * ehx) / edet);
		}
		vec3 n_world = normalize(vec3(-egrad.x * 3.0, 1.0, -egrad.y * 3.0));
		NORMAL = normalize((VIEW_MATRIX * vec4(n_world, 0.0)).xyz);
	} else {
		// micro normal perturbation: fine aggregate relief catches the sun.
		// NOTE: NORMAL is view-space. The CityCam3D is fixed top-down
		// (pitch -90: world +X -> view +X, world +Z -> view -Y,
		// world +Y -> view +Z), so world tilt (nx, 1, nz) is written
		// here as view-space (nx, -nz, 1).
		float nx = (stone - 0.5) * 0.16 + (sand - sand_b) * 0.12;
		float nz = (stone_b - 0.5) * 0.16 + (sand_b - stone) * 0.10;
		// The bead sits a few mm proud of the surface; a little relief so low
		// sun and headlights pick the tar out of the flat asphalt (reuses the
		// edge-grit samples so the bead has coherent bumps).
		nx += (tar_grit - 0.5) * 0.10 * tar_mask * TAR_OPACITY;
		nz += (tar_grit2 - 0.5) * 0.10 * tar_mask * TAR_OPACITY;
		NORMAL = normalize(vec3(nx, -nz, 1.0));
	}

	ALBEDO = col;
	ROUGHNESS = clamp(rough, 0.0, 1.0);
	// Polished tracks catch headlight/sun glare much more than the matte
	// asphalt around them; the rough lobe above keeps the highlight broad
	// while the tracks now reach full dielectric specular (1.0, up from
	// 0.85) so their sheen is twice as strong as the first pass. Paint
	// bounces more still (bead-loaded paint has a higher specular
	// albedo than bare aggregate) while staying rough enough to read as
	// sheen. Glass beads push it near a dielectric's full 0.5+ response,
	// so the markings visibly gleam when the sun or a headlight rakes them
	// without washing out the colour. Blend by coverage so chipped paint
	// keeps the asphalt response. Bare asphalt uses the noise-driven
	// asphalt_spec so the base surface keeps its own faint sheen.
	float paint_spec = mix(0.60, 0.96, 1.0 - paint_rough);
	// Yellow paint carries the full dielectric response (and its low
	// roughness above does the heavy lifting): headlights get a hot,
	// mirror-like gleam along the double line, while the sun still only
	// catches it at a grazing angle.
	paint_spec = mix(paint_spec, 1.0, yellow_mask);
	SPECULAR = mix(mix(asphalt_spec, 1.0, wear), paint_spec, paint_mask);
	// Sealed tar is darker and flatter than the aggregate, with just enough
	// sheen to glint faintly under headlights at night.
	SPECULAR = mix(SPECULAR, 0.30, tar_mask * tar_opacity);
}
