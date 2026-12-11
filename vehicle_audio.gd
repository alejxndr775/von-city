extends RefCounted
## Vehicle audio: real recorded engine loops plus procedurally synthesized
## pass-by and collision sounds. The engine recordings are cached, seamlessly
## looping AudioStreamWAVs; player.gd equal-power crossfades their six RPM
## layers instead of stretching one synthetic oscillator across the rev range.
##
##   engine_streams()  idle-to-high-RPM recorded loops (CC0, domasx2; see
##                     assets/audio/engine/CREDITS.md). All six loops share the
##                     same playback pitch and only adjacent layers are audible.
##   whoosh_stream()   one-shot air rush used by traffic cars on approach
##                     (see car.gd _tick_whoosh): a long swell that starts
##                     off-screen and peaks as the car sweeps past.
##   impact_stream()   layered collision one-shot (see car.gd _play_impact).
##                     Four continuous-severity layers are crossfaded at playback;
##                     each layer contains a chassis hit, staggered structural
##                     buckles, inharmonic panel modes and individual debris hits.
##                     Car, masonry, metal-pole and wooden-pole variants put the
##                     emphasis on the material that was actually struck.
##
## The procedural generators are deterministic and their buffers are built once
## at runtime, so whooshes/impacts still need no imported recordings. Engine WAVs
## are ordinary exported resources and therefore work in single-file web builds.

const MIX_RATE := 22050
const ENGINE_LOOP_RESOURCES := [
	preload("res://assets/audio/engine/loop_0.wav"),
	preload("res://assets/audio/engine/loop_1.wav"),
	preload("res://assets/audio/engine/loop_2.wav"),
	preload("res://assets/audio/engine/loop_3.wav"),
	preload("res://assets/audio/engine/loop_4.wav"),
	preload("res://assets/audio/engine/loop_5.wav"),
]
const WHOOSH_S := 2.4 # long enough to build from off-screen and trail off
const WHOOSH_PEAK_POS := 0.56 # swell peak as a fraction of the sample
## Crash one-shots. Adjacent weight classes are crossfaded by car.gd, so
## closing speed is continuous even though synthesis is cached. Three seeded
## variants per class and surface prevent immediate repetition; the event
## times, resonances and debris are different in every variant, not just the
## playback pitch.
const IMPACT_CLASSES := 4
const IMPACT_VARIANTS := 3
const IMPACT_SURFACE_CAR := 0
const IMPACT_SURFACE_MASONRY := 1
const IMPACT_SURFACE_POLE := 2
const IMPACT_SURFACE_WOOD := 3
const IMPACT_SURFACES := 4
## A short, quiet early-reflection tail puts the hit outside rather than in a
## dry synth void. It is deliberately subtle: the direct positional sound
## must still dominate and a pile-up must not turn into a wash of reverb.
const IMPACT_REVERB_WET := 0.075
## Dedicated bus for engine + pass-by sounds. A gentle lowpass tames the
## extreme fizz without dulling the air rush or the engine's harmonics.
const BUS_NAME := "Vehicle"
const BUS_LOWPASS_HZ := 6500.0
const BUS_LOWPASS_RESONANCE := 0.15
## The driven engine gets its own bus feeding the shared vehicle bus. A gentle
## cutoff takes the edge off the close-miked recordings without throwing away
## the mechanical/exhaust detail that the old synthetic loop lacked. Traffic
## pass-by whooshes use BUS_NAME directly and are untouched by this filter.
const ENGINE_BUS_NAME := "VehicleEngine"
const ENGINE_LOWPASS_HZ := 4800.0
const ENGINE_LOWPASS_RESONANCE := 0.15
## Impacts get their own bus: the shared vehicle bus is tuned for engine
## fizz at 6.5 kHz and would dull the glass/trim debris that sells a crash,
## so keep a much higher cutoff here.
const IMPACT_BUS_NAME := "VehicleImpact"
const IMPACT_LOWPASS_HZ := 10000.0
const IMPACT_LOWPASS_RESONANCE := 0.1

static var _engine_streams: Array[AudioStreamWAV] = []
static var _whoosh_stream: AudioStreamWAV = null
static var _impact_streams: Array[AudioStreamWAV] = []
static var _bus_ready := false
static var _engine_bus_ready := false
static var _impact_bus_ready := false


static func ensure_bus() -> String:
	# Create (once) the shared vehicle bus with a lowpass effect. Callers
	# assign AudioStreamPlayer.bus = BUS_NAME after this returns.
	if _bus_ready:
		return BUS_NAME
	_bus_ready = true
	_add_lowpass_bus(BUS_NAME, "Master", BUS_LOWPASS_HZ, BUS_LOWPASS_RESONANCE)
	return BUS_NAME


static func ensure_engine_bus() -> String:
	# Driven-engine bus. Sent through the shared vehicle bus so it keeps
	# that bus's gentle top-end rolloff on top of the stronger one here.
	if _engine_bus_ready:
		return ENGINE_BUS_NAME
	_engine_bus_ready = true
	ensure_bus() # the send target must exist before we point at it
	_add_lowpass_bus(ENGINE_BUS_NAME, BUS_NAME, ENGINE_LOWPASS_HZ,
		ENGINE_LOWPASS_RESONANCE)
	return ENGINE_BUS_NAME


static func ensure_impact_bus() -> String:
	# Crash bus sends straight to Master: only a very high cutoff so the
	# debris keeps its edge without adding fizz on top of the sample. A tiny
	# short reverb supplies outdoor reflections without flattening the hit.
	if _impact_bus_ready:
		return IMPACT_BUS_NAME
	_impact_bus_ready = true
	_add_lowpass_bus(IMPACT_BUS_NAME, "Master", IMPACT_LOWPASS_HZ,
		IMPACT_LOWPASS_RESONANCE)
	var idx := AudioServer.get_bus_index(IMPACT_BUS_NAME)
	var has_reverb := false
	for i in range(AudioServer.get_bus_effect_count(idx)):
		if AudioServer.get_bus_effect(idx, i) is AudioEffectReverb:
			has_reverb = true
			break
	if not has_reverb:
		var reverb := AudioEffectReverb.new()
		reverb.room_size = 0.28
		reverb.damping = 0.72
		reverb.spread = 1.0
		reverb.hipass = 0.22
		reverb.predelay_msec = 14.0
		reverb.predelay_feedback = 0.0
		reverb.dry = 1.0
		reverb.wet = IMPACT_REVERB_WET
		AudioServer.add_bus_effect(idx, reverb)
	return IMPACT_BUS_NAME


static func _add_lowpass_bus(name: String, send: String, cutoff_hz: float,
		resonance: float) -> void:
	# Idempotent: an existing bus keeps its existing lowpass so repeated
	# calls across scenes do not stack filters or double the rolloff.
	var idx := AudioServer.get_bus_index(name)
	if idx < 0:
		idx = AudioServer.bus_count
		AudioServer.add_bus(idx)
		AudioServer.set_bus_name(idx, name)
		AudioServer.set_bus_send(idx, send)
	for i in range(AudioServer.get_bus_effect_count(idx)):
		if AudioServer.get_bus_effect(idx, i) is AudioEffectLowPassFilter:
			return
	var lp := AudioEffectLowPassFilter.new()
	lp.cutoff_hz = cutoff_hz
	lp.resonance = resonance
	AudioServer.add_bus_effect(idx, lp)


static func engine_streams() -> Array[AudioStreamWAV]:
	if not _engine_streams.is_empty():
		return _engine_streams
	for resource: AudioStreamWAV in ENGINE_LOOP_RESOURCES:
		# Duplicate the imported resource before enabling looping: this keeps the
		# loop configuration local to vehicle audio instead of mutating the asset
		# for any future non-looping use. loop_end is a frame count, not a byte
		# offset; all source recordings are mono 44.1 kHz / 16-bit WAVs.
		var stream := resource.duplicate() as AudioStreamWAV
		stream.loop_mode = AudioStreamWAV.LOOP_FORWARD
		stream.loop_begin = 0
		stream.loop_end = int(round(stream.get_length() * stream.mix_rate))
		_engine_streams.append(stream)
	return _engine_streams


static func whoosh_stream() -> AudioStreamWAV:
	if _whoosh_stream == null:
		_whoosh_stream = _make_whoosh()
	return _whoosh_stream


static func impact_class_count() -> int:
	return IMPACT_CLASSES


static func impact_variant_count() -> int:
	return IMPACT_VARIANTS


static func impact_surface_count() -> int:
	return IMPACT_SURFACES


static func impact_stream(weight_class: int = 0, variant: int = 0,
		surface: int = IMPACT_SURFACE_CAR) -> AudioStreamWAV:
	# Weight class picks the structural scale, variant changes the actual
	# impact events, and surface selects the struck material. Each is built
	# once during the first car's _ready and shared by the whole fleet.
	if _impact_streams.is_empty():
		_impact_streams.resize(IMPACT_SURFACES * IMPACT_CLASSES * IMPACT_VARIANTS)
	var s := clampi(surface, 0, IMPACT_SURFACES - 1)
	var w := clampi(weight_class, 0, IMPACT_CLASSES - 1)
	var v := posmod(variant, IMPACT_VARIANTS)
	var idx := (s * IMPACT_CLASSES + w) * IMPACT_VARIANTS + v
	if _impact_streams[idx] == null:
		_impact_streams[idx] = _make_impact(w, v, s)
	return _impact_streams[idx]


static func whoosh_peak_time() -> float:
	# Seconds into the stream where the air rush is loudest. car.gd starts
	# the rush this far before the predicted pass (or seeks into the
	# stream if the car is already close), so the swell lands on the pass.
	return WHOOSH_S * WHOOSH_PEAK_POS


static func _make_whoosh() -> AudioStreamWAV:
	var n := int(MIX_RATE * WHOOSH_S)
	var out := PackedFloat32Array()
	out.resize(n)
	var rng := RandomNumberGenerator.new()
	rng.seed = 0x5EED
	# Everything here is filtered noise: a low, wide band for the pressure
	# of the displaced air and a broader band above it for the rush. No
	# oscillators or narrow resonance, so the pass reads as air being
	# shoved aside instead of a motor winding up.
	var body_low := 0.0
	var body_band := 0.0
	var air_low := 0.0
	var air_band := 0.0
	var sub := 0.0
	var flutter := 0.0
	var flutter_ph := 0.0
	var prev := 0.0
	var dc := 0.0
	var a_sub := 1.0 - exp(-TAU * 90.0 / float(MIX_RATE))
	var peak := 0.0001
	for i in range(n):
		var u := float(i) / float(n - 1)
		# Long swell over the approach, peak at the predicted pass, then a
		# long airy trail as the car draws away.
		var env := 0.0
		if u < WHOOSH_PEAK_POS:
			env = pow(smoothstep(0.0, WHOOSH_PEAK_POS, u), 1.35)
		else:
			env = pow(1.0 - smoothstep(WHOOSH_PEAK_POS, 1.0, u), 1.55)
		# Uneven gusts: slow turbulence riding on the envelope.
		flutter_ph += TAU * 3.7 / float(MIX_RATE)
		var fl := sin(flutter_ph) * 0.5 + sin(flutter_ph * 0.47 + 1.3) * 0.5
		flutter += (fl - flutter) * 0.0015
		# Both bands open up as the car closes, then dull as it draws away.
		var body_cf := lerpf(180.0, 450.0, env)
		var air_cf := lerpf(700.0, 2400.0, env)
		var f_body := 2.0 * sin(PI * body_cf / float(MIX_RATE))
		var f_air := 2.0 * sin(PI * air_cf / float(MIX_RATE))
		var n1 := rng.randf_range(-1.0, 1.0)
		body_low += f_body * body_band
		body_band += f_body * (n1 - body_low - 1.10 * body_band)
		var n2 := rng.randf_range(-1.0, 1.0)
		air_low += f_air * air_band
		air_band += f_air * (n2 - air_low - 1.10 * air_band)
		sub += (n1 - sub) * a_sub
		# The pass itself: a brief low-mid swell of air being shoved aside.
		var slap := exp(-pow((u - WHOOSH_PEAK_POS) / 0.055, 2.0))
		var s := body_low * 0.90 + body_band * 0.20 + sub * 1.00
		s += air_low * 0.27 + air_band * 0.06
		s += slap * (body_low * 0.45 + sub * 0.70 + air_low * 0.20)
		s *= env * (1.0 + flutter * 0.35)
		# DC block, then pin the very edges so playback can never click.
		dc = s - prev + 0.995 * dc
		prev = s
		s = dc
		var edge := minf(1.0, minf(u / 0.02, (1.0 - u) / 0.08))
		s *= clampf(edge, 0.0, 1.0)
		out[i] = s
		peak = maxf(peak, absf(s))
	var gain := 0.9 / peak
	for i in range(n):
		out[i] *= gain
	return _to_stream(out, n, false)


static func _make_impact(weight_class: int, variant: int,
		surface: int) -> AudioStreamWAV:
	# h is structural scale, not loudness (playback owns loudness). A light
	# hit is a bumper/contact event with one or two buckles; a heavy hit keeps
	# folding metal for hundreds of milliseconds and sheds a debris tail.
	var h := float(weight_class) / float(maxi(IMPACT_CLASSES - 1, 1))
	var dur := lerpf(0.58, 1.70, h)
	if surface == IMPACT_SURFACE_POLE:
		dur += 0.18 # the struck pole rings after the bumper has stopped
	elif surface == IMPACT_SURFACE_WOOD:
		dur *= 0.82 # a trunk hit is a dull knock plus short splinters
	var n := int(MIX_RATE * dur)
	var out := PackedFloat32Array()
	out.resize(n)
	var rng := RandomNumberGenerator.new()
	rng.seed = 0x11AC + variant * 7919 + weight_class * 104729 + surface * 8191
	var body_gain := lerpf(0.62, 1.05, h)
	var contact_gain := lerpf(0.32, 0.52, h)
	var crunch_gain := lerpf(0.34, 0.62, h)
	var ring_gain := lerpf(0.20, 0.32, h)
	var debris_gain := lerpf(0.035, 0.10, h)
	var burst_count := int(round(lerpf(3.0, 10.0, h)))
	var debris_count := int(round(lerpf(2.0, 22.0, h)))
	match surface:
		IMPACT_SURFACE_MASONRY:
			# Concrete takes the sharp ring out of the hit and leaves a blunt
			# chassis thud, low crushed-body noise and a little falling grit.
			body_gain *= 1.18
			contact_gain *= 0.72
			crunch_gain *= 0.78
			ring_gain *= 0.20
			debris_gain *= 0.52
			burst_count = int(round(lerpf(2.0, 7.0, h)))
			debris_count = int(round(lerpf(1.0, 7.0, h)))
		IMPACT_SURFACE_POLE:
			# A lamp/sign post localizes the damage, but its ring must not
			# dominate a full car impact: the body/crush carries the hit and
			# the short pole modes stay a quiet material cue (car.gd also
			# applies a lower material playback gain).
			body_gain *= 0.72
			contact_gain *= 0.90
			crunch_gain *= 0.86
			ring_gain *= 0.55
			debris_gain *= 0.60
			burst_count = int(round(lerpf(2.0, 6.0, h)))
			debris_count = int(round(lerpf(1.0, 7.0, h)))
		IMPACT_SURFACE_WOOD:
			# Palms do not clang or shatter glass: low fibrous cracks and a
			# short wooden knock dominate, even at high closing speed.
			body_gain *= 0.90
			contact_gain *= 0.60
			crunch_gain *= 0.72
			ring_gain *= 0.12
			debris_gain *= 0.42
			burst_count = int(round(lerpf(2.0, 6.0, h)))
			debris_count = int(round(lerpf(1.0, 5.0, h)))

	# The initial chassis/contact pair is common to every material; their
	# internal filters and modes are surface-dependent.
	_add_chassis_hit(out, rng, 0.0, h, surface, body_gain)
	_add_contact_transient(out, rng, h, surface, contact_gain)
	_add_panel_modes(out, rng, 0.0, h, surface, ring_gain)

	# Structural failure is a sequence, not a single looping noise envelope.
	# Early events cluster around contact; later ones are weaker and farther
	# apart, like sheet metal and brackets giving way one after another.
	var spread := lerpf(0.055, 0.48, h)
	for _j in range(burst_count):
		var start := 0.006 + pow(rng.randf(), 1.55) * spread
		var event_dur := rng.randf_range(0.028, 0.072) * lerpf(1.0, 1.65, h)
		var cf := rng.randf_range(620.0, 1900.0)
		var panel := 0.24
		if surface == IMPACT_SURFACE_MASONRY:
			cf *= 0.58
			panel = 0.06
		elif surface == IMPACT_SURFACE_POLE:
			cf *= 1.12
			panel = 0.18
		elif surface == IMPACT_SURFACE_WOOD:
			cf *= 0.72
			panel = 0.04
		var late := 1.0 - 0.45 * clampf(start / maxf(spread, 0.001), 0.0, 1.0)
		_add_crumple_burst(out, rng, start, event_dur, cf,
			crunch_gain * rng.randf_range(0.55, 1.0) * late, panel)

	# A hard collision often has a second, quieter mass hit as the suspension
	# and body rebound. Keeping it independent avoids the "single bass drop"
	# sound that made the old heavy samples read as synthetic explosions.
	if h > 0.42 and surface != IMPACT_SURFACE_WOOD:
		_add_chassis_hit(out, rng, rng.randf_range(0.085, 0.19), h * 0.72,
			surface, body_gain * h * 0.24)
	if surface == IMPACT_SURFACE_POLE:
		# Loose hardware rattles back against the post after the main clang.
		_add_panel_modes(out, rng, rng.randf_range(0.10, 0.20), h * 0.65,
			surface, ring_gain * 0.20)

	# Individually placed shards/grit are much less musical than a continuous
	# highpassed hiss with a sine "tinkle" running through it. The distribution
	# is clustered near the impact, with a few late pieces falling to the road.
	for j in range(debris_count):
		var start := 0.018 + pow(rng.randf(), 1.35) * dur * 0.76
		if j > 0 and j % 5 == 0:
			start = rng.randf_range(dur * 0.48, dur * 0.88)
		_add_debris_hit(out, rng, start,
			debris_gain * rng.randf_range(0.45, 1.0), surface)

	# Remove subsonic DC, gently saturate coincident modes, and normalize to a
	# safe direct-sound peak. car.gd supplies the actual severity gain and the
	# positional attenuation; every cached variant therefore behaves alike.
	var dc := 0.0
	var prev := 0.0
	var peak := 0.0001
	for i in range(n):
		var raw := out[i]
		dc = raw - prev + 0.995 * dc
		prev = raw
		var s := dc / (1.0 + absf(dc) * 0.16)
		out[i] = s
		peak = maxf(peak, absf(s))
	var gain := 0.91 / peak
	var fade := int(MIX_RATE * 0.075)
	for i in range(n):
		var v := out[i] * gain
		var left := n - i
		if left < fade:
			v *= float(left) / float(fade)
		out[i] = v
	return _to_stream(out, n, false)


static func _add_chassis_hit(out: PackedFloat32Array,
		rng: RandomNumberGenerator, start_s: float, h: float, surface: int,
		gain: float) -> void:
	# Sprung mass + firewall/body response. The downward pitch bend is small;
	# the lowpassed mechanical noise is what stops this becoming a subwoofer
	# sweep. All envelopes reach zero inside their own slice.
	var first := int(start_s * MIX_RATE)
	if first >= out.size():
		return
	var dur := lerpf(0.20, 0.43, h)
	var hz := lerpf(108.0, 70.0, h) * rng.randf_range(0.92, 1.08)
	var tone_gain := 0.82
	var noise_gain := 0.52
	var noise_cf := lerpf(260.0, 175.0, h)
	match surface:
		IMPACT_SURFACE_MASONRY:
			hz *= 0.82
			tone_gain = 0.58
			noise_gain = 0.95
			noise_cf *= 0.78
		IMPACT_SURFACE_POLE:
			hz *= 1.28
			tone_gain = 0.46
			noise_gain = 0.62
			dur *= 0.82
		IMPACT_SURFACE_WOOD:
			hz *= 0.94
			tone_gain = 0.54
			noise_gain = 0.84
			noise_cf *= 0.70
			dur *= 0.70
	var count := mini(int(dur * MIX_RATE), out.size() - first)
	var inv_sr := 1.0 / float(MIX_RATE)
	var phase := 0.0
	var env := 1.0
	var bend := 1.0
	var lp := 0.0
	var decay_step := exp(-lerpf(13.0, 6.5, h) * inv_sr)
	var bend_step := exp(-17.0 * inv_sr)
	var a_lp := 1.0 - exp(-TAU * noise_cf * inv_sr)
	for i in range(count):
		var t := float(i) * inv_sr
		var attack := 1.0 - exp(-t / 0.0014)
		var tail := clampf((dur - t) / 0.055, 0.0, 1.0)
		phase += TAU * hz * (0.72 + 0.28 * bend) * inv_sr
		var tone := sin(phase) + 0.15 * sin(phase * 2.03 + 0.2)
		var nz := rng.randf_range(-1.0, 1.0)
		lp += (nz - lp) * a_lp
		out[first + i] += (tone * tone_gain + lp * noise_gain) \
			* env * attack * tail * gain
		env *= decay_step
		bend *= bend_step


static func _add_contact_transient(out: PackedFloat32Array,
		rng: RandomNumberGenerator, h: float, surface: int, gain: float) -> void:
	# A short, band-limited contact slap. The low component supplies the chest;
	# only a small high component remains, avoiding a digital white-noise tick.
	var dur := lerpf(0.026, 0.052, h)
	var count := mini(int(dur * MIX_RATE), out.size())
	var inv_sr := 1.0 / float(MIX_RATE)
	var lp := 0.0
	var env := 1.0
	var cf := lerpf(1050.0, 720.0, h)
	var high_gain := 0.28
	if surface == IMPACT_SURFACE_POLE:
		cf *= 1.45
		high_gain = 0.48
	elif surface == IMPACT_SURFACE_MASONRY:
		cf *= 0.66
		high_gain = 0.14
	elif surface == IMPACT_SURFACE_WOOD:
		cf *= 0.74
		high_gain = 0.18
	var a_lp := 1.0 - exp(-TAU * cf * inv_sr)
	var decay_step := exp(-lerpf(104.0, 66.0, h) * inv_sr)
	for i in range(count):
		var t := float(i) * inv_sr
		var nz := rng.randf_range(-1.0, 1.0)
		lp += (nz - lp) * a_lp
		var attack := 1.0 - exp(-t / 0.00032)
		var tail := clampf((dur - t) / 0.010, 0.0, 1.0)
		out[i] += (lp * 0.95 + (nz - lp) * high_gain) \
			* env * attack * tail * gain
		env *= decay_step


static func _add_crumple_burst(out: PackedFloat32Array,
		rng: RandomNumberGenerator, start_s: float, dur: float, center_hz: float,
		gain: float, panel: float) -> void:
	# One buckling/tearing event. A state-variable band gives the noise a
	# physical body, while a rapidly damped low mode supplies the little
	# "tok" of a panel folding. Its frequency sags as the structure yields.
	var first := int(start_s * MIX_RATE)
	if first >= out.size():
		return
	var count := mini(int(dur * MIX_RATE), out.size() - first)
	var inv_sr := 1.0 / float(MIX_RATE)
	var low := 0.0
	var band := 0.0
	var env := 1.0
	var decay_step := exp(-5.8 / maxf(dur, 0.01) * inv_sr)
	var mode_hz := center_hz * rng.randf_range(0.18, 0.42)
	var phase := 0.0
	var rough := 0.0
	for i in range(count):
		var t := float(i) * inv_sr
		var u := t / maxf(dur, inv_sr)
		var nz := rng.randf_range(-1.0, 1.0)
		var cf := center_hz * lerpf(1.0, 0.58, u)
		var f := minf(2.0 * sin(PI * cf * inv_sr), 0.95)
		low += f * band
		band += f * (nz - low - 0.82 * band)
		rough += (rng.randf_range(-1.0, 1.0) - rough) * 0.018
		phase += TAU * mode_hz * (1.0 - 0.10 * u) * inv_sr
		var attack := 1.0 - exp(-t / 0.00065)
		var tail := clampf((dur - t) / (dur * 0.22), 0.0, 1.0)
		var s := band * (0.92 + rough * 0.36) + low * 0.22
		s += (sin(phase) + 0.26 * sin(phase * 1.47)) * panel
		out[first + i] += s * env * attack * tail * gain
		env *= decay_step


static func _add_panel_modes(out: PackedFloat32Array,
		rng: RandomNumberGenerator, start_s: float, h: float, surface: int,
		gain: float) -> void:
	# Inharmonic, independently damped modes of the struck body/post. Each
	# mode gets its own frequency and decay; no shared looping oscillator or
	# harmonic musical chord. High modes die first, as in a real panel strike.
	var first := int(start_s * MIX_RATE)
	if first >= out.size():
		return
	var count_modes := 5
	var base_hz := rng.randf_range(155.0, 225.0)
	var decay := lerpf(19.0, 8.5, h)
	match surface:
		IMPACT_SURFACE_MASONRY:
			count_modes = 2
			base_hz = rng.randf_range(95.0, 155.0)
			decay = lerpf(25.0, 15.0, h)
		IMPACT_SURFACE_POLE:
			count_modes = 4
			base_hz = rng.randf_range(285.0, 430.0)
			decay = lerpf(18.0, 8.0, h)
		IMPACT_SURFACE_WOOD:
			count_modes = 2
			base_hz = rng.randf_range(90.0, 145.0)
			decay = lerpf(30.0, 20.0, h)
	var ratios := [1.0, 1.47, 2.13, 2.89, 3.76]
	var inv_sr := 1.0 / float(MIX_RATE)
	for m in range(count_modes):
		var hz := base_hz * float(ratios[m]) * rng.randf_range(0.91, 1.09)
		var rate := decay * (1.0 + 0.52 * float(m))
		var dur := 5.2 / rate
		var count := mini(int(dur * MIX_RATE), out.size() - first)
		var phase := rng.randf_range(-0.22, 0.22)
		var env := 1.0
		var decay_step := exp(-rate * inv_sr)
		var amp := gain / (1.0 + 0.82 * float(m))
		for i in range(count):
			var t := float(i) * inv_sr
			phase += TAU * hz * inv_sr
			var attack := 1.0 - exp(-t / 0.00075)
			var tail := clampf((dur - t) / 0.035, 0.0, 1.0)
			out[first + i] += sin(phase) * env * attack * tail * amp
			env *= decay_step


static func _add_debris_hit(out: PackedFloat32Array,
		rng: RandomNumberGenerator, start_s: float, gain: float,
		surface: int) -> void:
	# One glass shard, piece of trim, or grit/splinter. Glass has a very short
	# noisy onset and two inharmonic partials; masonry and wood are noise-led.
	var first := int(start_s * MIX_RATE)
	if first >= out.size():
		return
	var dur := rng.randf_range(0.014, 0.060)
	var count := mini(int(dur * MIX_RATE), out.size() - first)
	var inv_sr := 1.0 / float(MIX_RATE)
	var hz := rng.randf_range(2500.0, 7100.0)
	var tone_gain := 0.72
	var noise_gain := 0.24
	var lp_cf := rng.randf_range(4200.0, 5800.0)
	if surface == IMPACT_SURFACE_POLE:
		hz = rng.randf_range(1250.0, 4300.0)
		tone_gain = 0.58
		noise_gain = 0.32
	elif surface == IMPACT_SURFACE_MASONRY:
		tone_gain = 0.0
		noise_gain = 0.70
		lp_cf = rng.randf_range(900.0, 1900.0)
	elif surface == IMPACT_SURFACE_WOOD:
		hz = rng.randf_range(650.0, 1700.0)
		tone_gain = 0.10
		noise_gain = 0.75
		lp_cf = rng.randf_range(1000.0, 2300.0)
	var phase := 0.0
	var lp := 0.0
	var env := 1.0
	var a_lp := 1.0 - exp(-TAU * lp_cf * inv_sr)
	var decay_step := exp(-rng.randf_range(72.0, 132.0) * inv_sr)
	for i in range(count):
		var t := float(i) * inv_sr
		phase += TAU * hz * inv_sr
		var nz := rng.randf_range(-1.0, 1.0)
		lp += (nz - lp) * a_lp
		var tone := sin(phase) + 0.30 * sin(phase * 1.413)
		var s := tone * tone_gain + (nz - lp) * noise_gain
		var attack := 1.0 - exp(-t / 0.00022)
		var tail := clampf((dur - t) / 0.009, 0.0, 1.0)
		out[first + i] += s * env * attack * tail * gain
		env *= decay_step


static func _to_stream(samples: PackedFloat32Array, count: int,
		looped: bool) -> AudioStreamWAV:
	var bytes := PackedByteArray()
	bytes.resize(count * 2)
	for i in range(count):
		var v := int(clampf(samples[i], -1.0, 1.0) * 32767.0)
		bytes[i * 2] = v & 0xFF
		bytes[i * 2 + 1] = (v >> 8) & 0xFF
	var w := AudioStreamWAV.new()
	w.format = AudioStreamWAV.FORMAT_16_BITS
	w.mix_rate = MIX_RATE
	w.stereo = false
	w.data = bytes
	if looped:
		w.loop_mode = AudioStreamWAV.LOOP_FORWARD
		w.loop_begin = 0
		w.loop_end = count
	return w
