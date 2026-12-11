extends AudioStreamPlayer
## Natural background wind: a seamlessly looping ambience bed played under the
## whole game. Like the traffic pass-by and crash banks in vehicle_audio.gd it
## is synthesized at runtime, so the single-file web export needs no extra
## recording; nothing is preloaded or imported.
##
## The buffer is built once, staged across a few frames so the boot frame never
## stalls (the city build is staged for the same reason):
##   * a shared, two-pole lowpassed noise rumble (the body of the wind),
##   * two decorrelated mid bands (leaves / grit) that stay wide because each
##     channel filters its own noise, and
##   * two thin high bands that only open up on the peaks of the gusts.
## A handful of incommensurate LFOs plus a smoothed noise "turbulence" term
## shape the gust envelope, so the bed breathes instead of hissing steadily.
##
## The seam is handled by generating CROSSFADE_S of extra audio *past* the
## loop and equal-power blending it into the head: sample 0 continues the raw
## signal that followed the last loop frame, and by the end of the fade the
## buffer is back on its own head. That avoids the audible click/tick a raw
## filtered-noise loop point would produce, without needing a periodic source.
##
## Pause: pause_menu.gd parks every AudioStreamPlayer via `stream_paused`, so
## this bed freezes with the rest of the world. Keep it a plain (non-2D/3D)
## player: the wind is environmental, not a point source.

const LOOP_S := 16.0 # long enough that the repeating gust pattern is not obvious
const MIX_RATE := 16000 # wind is low-dominated; 16 kHz is plenty and cheap to build
const CROSSFADE_S := 2.6 # extra tail generated and blended into the loop head
const TARGET_PEAK := 0.62 # pre-normalization ceiling of the final buffer
const VOLUME_DB := -12.0 # audible under gameplay, still well below engine/gunfire

# Gust LFOs (Hz). Deliberately incommensurate so the pattern never reads as a
# 4-bar loop; their amplitude sum is normalized to 1.0 by the weights below.
const GUST_HZ := [0.053, 0.117, 0.023]
const GUST_WEIGHTS := [0.55, 0.30, 0.15]

const RUMBLE_HZ := 125.0 # two-pole cutoff of the low body
const MID_HZ := 480.0 # leaf/grit band centre
const MID_Q := 0.90 # Chamberlin SVF damping (higher = less resonant)
const HIGH_HZ := 2300.0 # thin airy top, gust-gated
const HIGH_Q := 0.70

# Staged build: roughly 3-4 ms of synthesis per rendered frame (1024 frames at
# the reference speed), so the loading screen keeps animating while the buffer
# fills in. The build finishes well inside the city load.
const FRAME_BUDGET_US := 4500
const GEN_CHUNK := 1024
const SEAM_CHUNK := 4096
const ENCODE_CHUNK := 16384

enum Phase { GENERATE, SEAM, ENCODE, DONE }

var _phase := Phase.DONE
var _left := PackedFloat32Array()
var _right := PackedFloat32Array()
var _bytes := PackedByteArray()
var _total := 0
var _loop_n := 0
var _fade_n := 0
var _gen_i := 0
var _seam_i := 0
var _encode_i := 0
var _gain := 1.0
var _rng := RandomNumberGenerator.new()

# Filter / envelope state carried across chunks.
var _a_low := 0.0
var _low1 := 0.0
var _low2 := 0.0
var _f_mid := 0.0
var _f_high := 0.0
var _mid_low_l := 0.0
var _mid_band_l := 0.0
var _mid_low_r := 0.0
var _mid_band_r := 0.0
var _high_low_l := 0.0
var _high_band_l := 0.0
var _high_low_r := 0.0
var _high_band_r := 0.0
var _ph1 := 0.0
var _ph2 := 0.0
var _ph3 := 0.0
var _d1 := 0.0
var _d2 := 0.0
var _d3 := 0.0
var _turb := 0.0
var _turb_a := 0.0
var _dc_l := 0.0
var _prev_l := 0.0
var _dc_r := 0.0
var _prev_r := 0.0
var _peak := 0.0001


func _ready() -> void:
	name = "WindAmbience"
	bus = "Master"
	volume_db = VOLUME_DB
	_begin_build()


func _process(_delta: float) -> void:
	var started := Time.get_ticks_usec()
	while _phase != Phase.DONE \
			and Time.get_ticks_usec() - started < FRAME_BUDGET_US:
		match _phase:
			Phase.GENERATE:
				_step_generate()
			Phase.SEAM:
				_step_seam()
			Phase.ENCODE:
				_step_encode()
	if _phase == Phase.DONE:
		set_process(false)


func _begin_build() -> void:
	_loop_n = int(LOOP_S * float(MIX_RATE))
	_fade_n = int(CROSSFADE_S * float(MIX_RATE))
	_total = _loop_n + _fade_n
	_left.resize(_total)
	_right.resize(_total)
	_bytes.resize(_loop_n * 4)
	_rng.seed = 0x57494E44 # "WIND": deterministic across runs/devices
	var inv_sr := 1.0 / float(MIX_RATE)
	_a_low = 1.0 - exp(-TAU * RUMBLE_HZ * inv_sr)
	_f_mid = 2.0 * sin(PI * MID_HZ * inv_sr)
	_f_high = 2.0 * sin(PI * HIGH_HZ * inv_sr)
	_ph1 = _rng.randf_range(0.0, TAU)
	_ph2 = _rng.randf_range(0.0, TAU)
	_ph3 = _rng.randf_range(0.0, TAU)
	_d1 = TAU * float(GUST_HZ[0]) * inv_sr
	_d2 = TAU * float(GUST_HZ[1]) * inv_sr
	_d3 = TAU * float(GUST_HZ[2]) * inv_sr
	_turb_a = 1.0 - exp(-TAU * 0.35 * inv_sr) # slow random walk
	_gen_i = 0
	_seam_i = 0
	_encode_i = 0
	_phase = Phase.GENERATE
	set_process(true)


func _step_generate() -> void:
	var end := mini(_gen_i + GEN_CHUNK, _total)
	for i in range(_gen_i, end):
		var n_common := _rng.randf() * 2.0 - 1.0
		var n_l := _rng.randf() * 2.0 - 1.0
		var n_r := _rng.randf() * 2.0 - 1.0

		# Gust envelope: slow swell + turbulence wobble.
		_ph1 += _d1
		_ph2 += _d2
		_ph3 += _d3
		var g := 0.5 + 0.5 * (float(GUST_WEIGHTS[0]) * sin(_ph1) \
			+ float(GUST_WEIGHTS[1]) * sin(_ph2) \
			+ float(GUST_WEIGHTS[2]) * sin(_ph3))
		g = pow(clampf(g, 0.0, 1.0), 1.25)
		_turb += (n_common - _turb) * _turb_a
		var gust_l := clampf(g * (1.0 + _turb * 0.45), 0.0, 1.5)
		var gust_r := clampf(g * (1.0 - _turb * 0.35), 0.0, 1.5)
		var breath := 0.30 + 0.70 * g

		# Rumble: steep lowpass, only gently modulated (the body is constant).
		_low1 += (n_common - _low1) * _a_low
		_low2 += (_low1 - _low2) * _a_low
		var rumble := _low2 * (0.65 + 0.35 * g)

		# Mid band (leaf rustle / grit in the air).
		_mid_low_l += _f_mid * _mid_band_l
		var mid_high_l := n_l - _mid_low_l - MID_Q * _mid_band_l
		_mid_band_l += _f_mid * mid_high_l
		_mid_low_r += _f_mid * _mid_band_r
		var mid_high_r := n_r - _mid_low_r - MID_Q * _mid_band_r
		_mid_band_r += _f_mid * mid_high_r

		# High band: quiet, and only really present on gust peaks.
		_high_low_l += _f_high * _high_band_l
		var high_high_l := n_l - _high_low_l - HIGH_Q * _high_band_l
		_high_band_l += _f_high * high_high_l
		_high_low_r += _f_high * _high_band_r
		var high_high_r := n_r - _high_low_r - HIGH_Q * _high_band_r
		_high_band_r += _f_high * high_high_r

		var l := rumble * breath + _mid_band_l * 0.42 * gust_l \
			+ _high_band_l * 0.13 * gust_l * gust_l
		var r := rumble * breath + _mid_band_r * 0.42 * gust_r \
			+ _high_band_r * 0.13 * gust_r * gust_r

		# DC block, then keep the buffer levels known for the crossfade.
		_dc_l = l - _prev_l + 0.997 * _dc_l
		_prev_l = l
		l = _dc_l
		_dc_r = r - _prev_r + 0.997 * _dc_r
		_prev_r = r
		r = _dc_r
		_left[i] = l
		_right[i] = r
		_peak = maxf(_peak, maxf(absf(l), absf(r)))
	_gen_i = end
	if _gen_i >= _total:
		_phase = Phase.SEAM


func _step_seam() -> void:
	# Equal-power wrap: blend the generated tail into the head so the loop
	# boundary continues the raw signal instead of cutting it.
	var end := mini(_seam_i + SEAM_CHUNK, _fade_n)
	var denom := float(maxi(_fade_n - 1, 1))
	for i in range(_seam_i, end):
		var u := float(i) / denom
		var head_gain := sin(u * PI * 0.5)
		var tail_gain := cos(u * PI * 0.5)
		var l := _left[i] * head_gain + _left[_loop_n + i] * tail_gain
		var r := _right[i] * head_gain + _right[_loop_n + i] * tail_gain
		_left[i] = l
		_right[i] = r
		_peak = maxf(_peak, maxf(absf(l), absf(r)))
	_seam_i = end
	if _seam_i >= _fade_n:
		_gain = TARGET_PEAK / _peak
		_phase = Phase.ENCODE


func _step_encode() -> void:
	var end := mini(_encode_i + ENCODE_CHUNK, _loop_n)
	for i in range(_encode_i, end):
		var lv := int(clampf(_left[i] * _gain, -1.0, 1.0) * 32767.0)
		var rv := int(clampf(_right[i] * _gain, -1.0, 1.0) * 32767.0)
		_bytes[i * 4] = lv & 0xFF
		_bytes[i * 4 + 1] = (lv >> 8) & 0xFF
		_bytes[i * 4 + 2] = rv & 0xFF
		_bytes[i * 4 + 3] = (rv >> 8) & 0xFF
	_encode_i = end
	if _encode_i >= _loop_n:
		_finish(_bytes)


func _finish(bytes: PackedByteArray) -> void:
	var w := AudioStreamWAV.new()
	w.format = AudioStreamWAV.FORMAT_16_BITS
	w.mix_rate = MIX_RATE
	w.stereo = true
	w.data = bytes
	w.loop_mode = AudioStreamWAV.LOOP_FORWARD
	w.loop_begin = 0
	w.loop_end = _loop_n
	stream = w
	play()
	_phase = Phase.DONE
	_left = PackedFloat32Array()
	_right = PackedFloat32Array()
	_bytes = PackedByteArray()
