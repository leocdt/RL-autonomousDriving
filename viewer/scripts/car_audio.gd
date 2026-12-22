extends Node
## Sons générés par code : moteur, roulement, crissement des pneus au freinage d'urgence, pluie, clignotant.
## Aucun fichier audio. Le timbre et le volume suivent l'état de la voiture (update, à chaque image).

const RATE := 22050

var engine: AudioStreamPlayer
var road: AudioStreamPlayer
var squeal: AudioStreamPlayer
var rain: AudioStreamPlayer
var tick: AudioStreamPlayer
var level := {}                          # volumes actuels (lissés), de 0 à 1
var last_v := 0.0
var last_blink := false
var brake := 0.0


func _ready() -> void:
	name = "Son"
	engine = _player(_loop(1.0, _engine_wave))
	road = _player(_noise(2.0, 0.10, 0.0, 11))
	squeal = _player(_loop(1.0, _squeal_wave))
	rain = _player(_noise(2.5, 0.65, 0.35, 12))
	tick = _player(_click(), false)
	for p in [engine, road, squeal, rain]:
		level[p] = 0.0
		p.volume_db = -80.0
		p.play()


func _player(stream: AudioStreamWAV, _looped := true) -> AudioStreamPlayer:
	var p := AudioStreamPlayer.new()
	p.stream = stream
	add_child(p)
	return p


static func _wav(data: PackedByteArray, looped: bool) -> AudioStreamWAV:
	var w := AudioStreamWAV.new()
	w.format = AudioStreamWAV.FORMAT_16_BITS
	w.mix_rate = RATE
	w.data = data
	if looped:
		w.loop_mode = AudioStreamWAV.LOOP_FORWARD
		w.loop_end = data.size() / 2
	return w


## Son périodique : `f(t)` doit se répéter exactement au bout de `sec` secondes (fréquences entières).
static func _loop(sec: float, f: Callable) -> AudioStreamWAV:
	var n := int(sec * RATE)
	var out := PackedByteArray()
	out.resize(n * 2)
	for i in n:
		out.encode_s16(i * 2, int(clampf(f.call(float(i) / RATE), -1.0, 1.0) * 30000.0))
	return _wav(out, true)


static func _engine_wave(t: float) -> float:
	var s := 0.0
	for h in [[1, 0.50], [2, 0.42], [3, 0.20], [4, 0.17], [6, 0.10], [8, 0.05]]:
		s += float(h[1]) * sin(TAU * 46.0 * float(h[0]) * t + float(h[0]) * 1.7)
	return s * 0.55 * (0.88 + 0.12 * sin(TAU * 23.0 * t))


static func _squeal_wave(t: float) -> float:
	var wob := 0.35 * sin(TAU * 7.0 * t) + 0.2 * sin(TAU * 17.0 * t)
	return 0.32 * sin(TAU * 870.0 * t + wob * 4.0) + 0.18 * sin(TAU * 1310.0 * t + wob * 6.0) + 0.07 * sin(TAU * 2180.0 * t + wob * 9.0)


## Bruit filtré en boucle : passe-bas (0 à 1), puis on retire les graves (`cut`). Raccord fondu.
static func _noise(sec: float, low: float, cut: float, seed_: int) -> AudioStreamWAV:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_
	var n := int(sec * RATE)
	var fade := RATE / 5
	var v := PackedFloat32Array()
	v.resize(n + fade)
	var a := 0.0
	var b := 0.0
	var peak := 0.001
	for i in n + fade:
		a += low * (rng.randf_range(-1.0, 1.0) - a)
		b += 0.05 * (a - b)
		v[i] = a - (b if cut > 0.0 else 0.0)
		peak = maxf(peak, absf(v[i]))
	var out := PackedByteArray()
	out.resize(n * 2)
	for i in n:
		var x := v[i]
		if i < fade:                              # le début se mélange avec la suite de la fin : boucle sans clic
			var k := float(i) / fade
			x = v[i] * sqrt(k) + v[n + i] * sqrt(1.0 - k)
		out.encode_s16(i * 2, int(clampf(x / peak, -1.0, 1.0) * 26000.0))
	return _wav(out, true)


static func _click() -> AudioStreamWAV:
	var n := int(0.03 * RATE)
	var out := PackedByteArray()
	out.resize(n * 2)
	for i in n:
		var t := float(i) / RATE
		out.encode_s16(i * 2, int(14000.0 * exp(-t * 220.0) * sin(TAU * 1900.0 * t)))
	return _wav(out, false)


func _mix(p: AudioStreamPlayer, target: float, delta: float, fast := 8.0) -> void:
	level[p] = lerpf(level[p], target, 1.0 - exp(-fast * delta))
	p.volume_db = linear_to_db(maxf(level[p], 0.0001))


## v : vitesse (m/s) ; decel : freinage (m/s²) ; inside : vue conducteur ; raining ; blink : phase allumée.
func update(v: float, decel: float, inside: bool, raining: bool, blink: bool, playing: bool, speed: float, delta: float) -> void:
	var on := 1.0 if playing and speed <= 2.0 else 0.0
	var a := absf(v)
	brake = lerpf(brake, decel, 1.0 - exp(-10.0 * delta))
	var push := clampf(-brake / 2.5, 0.0, 1.0)            # accélération : le moteur monte un peu
	engine.pitch_scale = clampf((0.72 + fmod(a, 9.0) * 0.045 + a * 0.028 + 0.10 * push) * minf(speed, 2.0), 0.3, 4.0)
	_mix(engine, on * (0.10 + 0.05 * push) * (1.0 if inside else 0.8), delta)
	road.pitch_scale = clampf(0.7 + a / 22.0, 0.5, 2.0)
	_mix(road, on * clampf(a / 25.0, 0.0, 1.0) * (0.30 if raining else 0.22), delta)
	_mix(squeal, on * clampf((brake - 4.8) / 2.0, 0.0, 1.0) * clampf((a - 1.0) / 4.0, 0.0, 1.0) * (0.05 if raining else 0.16), delta, 14.0)
	_mix(rain, on * (0.0 if not raining else (0.16 if inside else 0.11)), delta, 3.0)
	if inside and on > 0.0 and blink != last_blink:
		tick.volume_db = -16.0 if blink else -21.0
		tick.play()
	last_blink = blink


func silence() -> void:
	for p in level:
		level[p] = 0.0
		(p as AudioStreamPlayer).volume_db = -80.0
