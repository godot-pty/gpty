# Synthesized Audio & SFX Pooling Patterns

Reference for [gpty-audio](../SKILL.md).

## 1. Pre-Baked Envelope Sine Chime (`AudioStreamWAV`)

For repeatable UI/event cues (`GUI-185`), synthesizing a short `AudioStreamWAV` once at startup (when enabled) avoids continuous `AudioStreamGenerator` frame feeding:

```gdscript
static func make_chime_wav(freq_hz: float, duration_sec: float, mix_rate: int = 44100) -> AudioStreamWAV:
	var frame_count := maxi(int(duration_sec * mix_rate), 1)
	var fade_frames := mini(int(0.005 * mix_rate), frame_count / 2) # 5 ms anti-click fade
	var pcm := PackedByteArray()
	pcm.resize(frame_count * 2) # 16-bit mono signed PCM

	for i in frame_count:
		var env := 1.0
		if i < fade_frames:
			env = float(i) / float(fade_frames)
		elif i >= frame_count - fade_frames:
			env = float(frame_count - 1 - i) / float(fade_frames)
		var decay := exp(-4.5 * float(i) / float(frame_count))
		var sample := sin(TAU * freq_hz * float(i) / float(mix_rate)) * env * decay * 0.35
		pcm.encode_s16(i * 2, clampi(int(sample * 32767.0), -32768, 32767))

	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = mix_rate
	wav.stereo = false
	wav.data = pcm
	return wav
```

## 2. Fixed `AudioStreamPlayer` SFX Pool

Avoid instantiating and freeing `AudioStreamPlayer` nodes per event sound:

```gdscript
class_name SfxPool
extends Node

const POOL_SIZE := 6
var _players: Array[AudioStreamPlayer] = []
var _cursor := 0
var _bus: StringName = &"Events"

func _init(bus_name: StringName = &"Events") -> void:
	_bus = bus_name

func _ready() -> void:
	for i in POOL_SIZE:
		var p := AudioStreamPlayer.new()
		p.bus = _bus
		p.max_polyphony = 1
		add_child(p)
		_players.append(p)

func play(stream: AudioStream, volume_db: float = 0.0, pitch: float = 1.0) -> void:
	if stream == null or _players.is_empty():
		return
	for p in _players:
		if not p.playing:
			_fire(p, stream, volume_db, pitch)
			return
	# All busy: steal oldest slot in ring
	var stolen := _players[_cursor]
	_cursor = (_cursor + 1) % _players.size()
	_fire(stolen, stream, volume_db, pitch)

func _fire(p: AudioStreamPlayer, stream: AudioStream, volume_db: float, pitch: float) -> void:
	p.stream = stream
	p.volume_db = volume_db
	p.pitch_scale = pitch
	p.play()
```

*Note:* `add_child()` before `play()` is mandatory; an unparented `AudioStreamPlayer` produces no sound.
