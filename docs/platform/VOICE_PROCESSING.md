# Voice Processing

How Yappa cleans up and encodes the microphone on the Linux and Windows
desktop clients. Last updated 2026-12-15 (DPDFNet).

## Pipeline

The microphone is captured by libwebrtc's audio device module and runs through
WebRTC's audio processing module (APM) before Opus:

1. Echo cancellation (AEC3), if "Echo cancellation" is on.
2. WebRTC noise suppression, if noise suppression is Standard or High.
3. Automatic gain control, if "Automatic gain control" is on.
4. High-pass filter (always requested; removes rumble below the voice).
5. **Capture post-processing: Yappa's ML noise suppressor**, if noise
   suppression is High.
6. Opus. Bitrate and DTX come from the voice deck's quality settings
   (`audioPublishOptionsFor` in `voice_transport_service.dart`); in-band FEC is on by WebRTC
   default, and RED is off because LiveKit disables it when media encryption
   is on.
7. LiveKit frame encryption.

Steps 1 to 4 are capture constraints. The forked plugin
(`client/packages/flutter_webrtc_yappa/common/cpp/src/flutter_media_stream.cc`)
maps the constraint keys LiveKit sends to `RTCAudioOptions`, so they are fixed
when the microphone track is created, at join. Step 5 can be switched at any
time.

## The microphone gate (voice activity and push to talk)

`MicInputService` measures the microphone level through its own capture
(every 40 ms) and `VoiceActivityGate` decides whether that is speech. Until
2026-12-10 "not talking" was applied by muting the LiveKit track, for voice
activity and push to talk alike. A mute is signalled to the media server,
which stops forwarding the track and starts again on unmute, so the start of
every sentence was lost for as long as that round trip took. The owner's
friend described it as Skype-style lag every few seconds.

Now `planMicSend` (`client/lib/data/mic_send_plan.dart`) separates the two:

- The **track is muted** only when nothing may be sent at all: the person
  muted themselves, is not in the call, or a rejoin is restoring a muted call.
- **Not talking right now** closes a gate in the capture post-processor
  (`YappaNoiseSuppressor::SetGateOpen`, plugin method `yappaSetMicGate`). The
  microphone is then sent as digital silence with a 5 ms fade, and opening
  takes effect on the next 10 ms frame. The gate sits after the ML model, so
  in High mode it opens on audio from 80 ms before the decision.

The microphone joins a call behind a closed gate and the app opens it once it
has applied the mute state and input mode. On platforms where the plugin has
no gate (`YappaNoiseSuppressionController.gateSupported` false) the old
track-mute behaviour is used.

Consequence: with a closed gate the track still sends encoded silence (a few
kbit/s with DTX off, next to nothing with DTX on).

## Microphone volume

The "Microphone volume" slider (`YappaAudioPreferences.inputGain`) used to
scale only the level meter and the gate threshold. Since 2026-12-10 it is
also a gain on the sent audio: `YappaNoiseSuppressor::SetInputGain` (plugin
method `yappaSetMicGain`), applied in the capture post-processor after the
model and before the gate, so it adds no delay. A change glides in over one
10 ms frame, and peaks above about -2.5 dBFS are rounded off with a tanh
curve instead of clipping. `YappaNoiseSuppressionController.applyInputGain`
sends it at join and whenever the slider moves. Verified in the C++ harness
only (exact gain below the knee, never above full scale).

## Noise suppression modes

`YappaAudioPreferences.noiseSuppressionMode`
(`client/lib/data/audio_preferences.dart`), chosen under App Settings > Voice >
Voice processing:

| Mode | What runs | Added delay | Use for |
| --- | --- | --- | --- |
| Off | nothing | 0 ms | a studio microphone, music |
| Standard | WebRTC noise suppression | 0 ms | singing, instruments |
| High (default) | WebRTC noise suppression, then DPDFNet (DeepFilterNet3 on a PC too slow for it) | 80 ms (60 ms) | talking |

Settings saved before modes existed map the old switch to High (on) or Off.
Switching between Standard and High applies immediately, also during a call.
Switching to or from Off, like echo cancellation and gain control, applies at
the next join.

High's 80 ms is DPDFNet's 50 ms plus a 30 ms cushion for its own thread
(see "The model thread" below); with DeepFilterNet3 it is 30 + 30 ms.

`YappaNoiseSuppressionController.addedMicrophoneDelayMs`
(`client/lib/data/noise_suppression_controller.dart`) is the delay the current
mode adds (80, 60 with the light model, or 0, as the plugin reports it), for features that line the voice up with other audio.
Sing along uses it: `VoiceTransportService.publishSendDelayMs` adds it to the
sending delay each device reports, so the music still lines up with a singer
who left High on.

While this device is the sing-along singer (`SingAlongCoordinator.localSinging`),
High steps down to Standard by itself and comes back when the singing stops
(`YappaNoiseSuppressionController.setSinging`).

High is trained on speech. It treats sustained singing, instruments, and
music played into the microphone as noise to some degree, which is why the
settings text points singers to Standard.

## The ML suppressor

`client/native/yappa_denoise` holds two models behind one C ABI (version 2):

- **Best: DPDFNet** (Rika et al., Ceva, 2026, arXiv 2512.16420), Apache-2.0
  (`models/LICENSE-DPDFNet`), the `dpdfnet2_48khz_hr` streaming model: full
  band 48 kHz, 10 ms frames, 50 ms delay (10 ms overlap-add plus 4 frames of
  model lookahead). `models/dpdfnet2_48khz_hr.onnx` is embedded with
  `include_bytes!`; its SHA-256
  7f0575a5cec0ba4ffd8f8bd657e06d007e4ccdd955d76faab922b9d3291dc14b matched
  the one Hugging Face shows for `Ceva-IP/DPDFNet` `onnx/dpdfnet2_48khz_hr.onnx`
  on 2026-12-15. `src/dpdfnet.rs` does the STFT (960-point Vorbis window,
  480 hop) around it, as upstream's `StreamEnhancer` does, and runs it on
  the same `tract` 0.23.11 that `deep-filter-rt` uses, so no new crates.
  The attenuation limit mixes the noisy spectrum from 4 frames back into
  the output. Exact digital silence skips the model (see below).
- **Light: DeepFilterNet3** (Schröter et al.), MIT OR Apache-2.0, via
  `deep-filter-rt` 0.2.0 (the model embedded; its ONNX files and
  `config.ini` matched upstream `Rikorose/DeepFilterNet` v0.5.6 by SHA-256 on
  2026-12-09). 30 ms delay, about a third of DPDFNet's CPU time.
  It now runs with the official `deep-filter` tool's local-SNR thresholds
  (-15, 35, 35 dB); the crate's defaults (-10, 30, 20 dB) were in use until
  2026-12-15 and made the output worse than no suppression on real noisy
  speech (see "Choosing the model").

`yappa_denoise_set_model` switches (0 best, 1 light) and
`yappa_denoise_delay_samples` reports the current model's delay. Both are
loaded when the library is created. The versions are pinned exactly and built
with `--locked`.

### Choosing the model (2026-12-15)

Discord's Krisp was the target. Krisp's on-device SDK is only licensed
through an enterprise sales contract as a closed binary with a license key,
which cannot ship in Yappa's public GPL-3.0 repository and CI builds, so the
open models were compared instead.

Test: DeepFilterNet's own `assets/clean_freesound_33711.wav` (10.6 s of
speech) mixed with its two noise clips at 0, 5 and 10 dB SNR, run through the
same `Denoiser` the plugin calls, scored against the clean speech after
aligning by cross-correlation (wideband PESQ at 16 kHz, STOI, SI-SDR):

| Noise, SNR | Noisy PESQ | DFN3 (old thresholds) | DFN3 (fixed) | DPDFNet |
| --- | --- | --- | --- | --- |
| A, 0 dB | 1.06 | 1.35 | 1.68 | 2.02 |
| A, 5 dB | 1.14 | 1.39 | 2.24 | 2.73 |
| A, 10 dB | 1.37 | 1.52 | 2.72 | 3.27 |
| B, 0 dB | 1.46 | 1.58 | 2.32 | 3.06 |
| B, 5 dB | 1.82 | 1.71 | 2.56 | 3.38 |
| B, 10 dB | 2.20 | 1.84 | 3.06 | 3.81 |

STOI and SI-SDR rank the same way (A at 5 dB: SI-SDR 3.8 dB old, 14.6 fixed,
16.4 DPDFNet). The fixed DeepFilterNet3 matches the official `deep-filter`
0.5.6 binary (PESQ 2.24 against 2.25). `dpdfnet8_48khz_hr` scored at most
0.1 higher at about twice the CPU time, so it is not used. These are two
noise clips and one voice, not a listening test; whether it is near Krisp on
real microphones has to be heard.

Cost on the build sandbox (4-core 2.3 GHz Xeon), per 10 ms frame: DPDFNet
2.4 to 2.8 ms average, slowest 5.9 ms; DeepFilterNet3 0.8 ms.

`tract` note: running DPDFNet through one reused `TypedSimpleState` carried
values between frames and lowered PESQ from 2.7 to 2.0; it runs a fresh
plan per frame, its state travels only in the state tensor.

Digital silence note: running DPDFNet on exact zeros (the 70 ms flush at the
start of a run) dragged its running level estimates down and cost seconds of
quality (PESQ 2.0 instead of 2.7), so all-zero frames skip the model.
- Built by the client's CMake (`client/linux/CMakeLists.txt`,
  `client/windows/CMakeLists.txt`) next to the MLS bridge and bundled as
  `lib/libyappa_denoise.so` / `yappa_denoise.dll` (about 37 MB unpacked).
- Loaded at run time by `YappaNoiseSuppressor`
  (`client/packages/flutter_webrtc_yappa/common/cpp/src/yappa_noise_suppressor.cc`),
  which is installed once as libwebrtc's capture post-processor
  (`RTCAudioProcessing::SetCapturePostProcessing`). The model loads on the
  platform thread the first time High is applied, never on the audio thread.
- It passes audio through untouched when it is off, when the library is
  missing, when a frame is not 480 samples (not 48 kHz), or after the model
  fails once. Dart reads `available`, `enabled`, and frame counters through
  the `yappaSetNoiseSuppression` / `yappaNoiseSuppressionStatus` plugin
  methods; the settings text says when High is not available and Standard is
  used instead.
- libwebrtc hands the post-processor only the first channel. The microphone is
  published mono, so that is the whole signal.

## The model thread

Until 2026-12-15 the model ran inside `Process()`, on libwebrtc's audio
thread. The owner's microphone sounded laggy to a friend with High on and
clean with Standard, while the network readout showed no loss, so a slow
model frame was stalling the whole capture path on his PC. The model now runs
on a thread of its own (`YappaNoiseSuppressor::ModelThread`):

- `Process()` copies each 10 ms frame into one of 32 slots, publishes its
  number, wakes the model thread, and sends the frame cleaned three frames
  (`kCushionFrames`, 30 ms) earlier. It never waits.
- The model thread cleans the slots in order and publishes each number.
  Windows raises it to `THREAD_PRIORITY_HIGHEST`.
- A frame the model has not finished in time goes out as 10 ms of silence and
  is counted in `lateFrames`. A model frame can take up to about 40 ms once in
  a while without any audio being lost.
- If more than 20 of 200 frames are late, or the model falls 28 frames behind,
  DPDFNet gives way to DeepFilterNet3 (`GiveWay`): the model thread switches
  after the frame it is on, the few frames until then pass through uncleaned,
  and a new run starts. If the light model cannot keep up either, it is set
  aside (`overloaded`) and the microphone passes through uncleaned. Both last
  until High is applied again, which starts over with DPDFNet. A stuttering
  microphone is worse than a noisy one.
- When the model is switched on, frames from before are skipped, the model is
  flushed with silence, and the first 30 ms are silence while the cushion
  fills.
- The call connection readout (and its Copy text) has a line with the
  model in use, its average and slowest time per 10 ms frame since the
  previous read, late frames, or that it could not keep up
  (`describeNoiseSuppression`).

2026-12-15, with DPDFNet: the same kind of harness (real library, 10 s of
noisy speech at real time) showed DPDFNet at 2.4 to 2.8 ms average, slowest
4.5 ms, no late frames, the audio thread never above 0.1 ms, and output
identical in quality to the library alone (PESQ 2.73) at 80 ms. A fake
library whose best model needs 14 ms per frame switched to the light model
within 1 s and stayed there; Configure brought DPDFNet back, which fell back
again; with both models slow it ended `overloaded`. ThreadSanitizer reported
nothing.

Verified on 2026-12-15 in the build sandbox (4-core 2.1 GHz Xeon) with a C++
harness that calls `Process()` every 10 ms: the real model averaged 0.6 to
0.9 ms per frame, slowest 3.8 ms, with no late frames, and ThreadSanitizer
reported nothing. A fake model that sleeps 25 ms on every 50th frame gave no
late frames and the audio thread never took more than 2 ms. A fake that needs
14 ms per frame was set aside after 0.7 s. Not yet verified on the owner's
PC.

## Verified, and not verified

Verified on 2026-12-09 in the build sandbox, without audio hardware:

- `cargo test` in `client/native/yappa_denoise`: on a synthetic vowel in white
  noise the noise-only stretches come out silent, the voice level changes by
  less than 3 dB, the 30 ms delay is as documented, and a frame costs about
  0.4 ms (about 4% of one core).
- The C++ post-processor, driven by a harness the way libwebrtc calls it:
  pass-through when off, model output when on, bypass for a 160-sample frame,
  pass-through again when switched off.
- Dart unit tests for the saved mode, the settings text, and stepping down
  while singing.

- 2026-12-10: the gate in the C++ harness (5 ms fade out to exact silence,
  5 ms fade in), the model's worst frame over 60 s of changing input (1.6 ms,
  average 0.4 ms, so it is not a source of stutter), and Dart tests for
  `planMicSend`.

Not verified:

- That the gate removes the lag the owner's friend heard. The cause was
  found by reading the code, not by reproducing it; if lag remains with
  input mode "Always on", the gate was not the cause.

- No real voice call has been heard with this. Whether a second person hears
  less background noise than before, and whether speech sounds natural, has to
  be confirmed on real hardware.
- Windows: the CMake and DLL-loading paths are written but no Windows build
  has run with them.
- Whether running WebRTC's filter before the model is better or worse for
  speech quality than the model alone. If High sounds processed, try the model
  alone (capture with `noiseSuppression: false` in High).

## Diagnosing choppy voice

2026-12-11: the owner's friend still heard "Skype-style lag every few
seconds" on the owner's voice after the gate change. His 24 s screen
recording (Windows client, release .20) showed:

- No silent gaps at all (searched in 2 ms steps), so the track was not being
  muted, gated or decrypt-dropped.
- The owner's voice was cut off at 8 kHz for the whole clip, while the deck
  asks for 96 kbit/s, which Opus sends up to 20 kHz. libopus switches to
  SILK-only wideband (8 kHz) when in-band FEC is on and the encoder is told
  of packet loss, so the sender was being told that packets were lost, and the
  stutter is the receiver's jitter buffer stretching and patching over gaps.
- The same friend's chat messages arrived 1 to 4 s late in the same call,
  which also points at the network path (both reach him through the
  server's home upload) rather than at audio processing.

Correction, 2026-12-15: LiveKit v1.13.4 does not report only the
sender's upload loss back to the sender. For audio it sets the fraction
lost in its receiver report to the larger of the upload loss and the worst
loss among the subscribers (`pkg/rtc/medialossproxy.go`,
`rtpstats_receiver.go`), so that Opus FEC protects the weakest listener.
The cumulative lost count in the same report is the upload's own. So the
8 kHz recording means some listener (here the friend himself) was losing
packets on the server-to-listener leg; it says nothing about the owner's
upload. The readout's microphone line shows both: "Lost" from the
cumulative count, "Listeners lost" from the fraction.

To find which leg loses packets, the call bar has a connection readout
(`client/lib/features/voice/call_connection_dialog.dart`, stats in
`client/lib/data/call_connection_stats.dart`, sampled by
`VoiceTransportService.sampleConnection`). For this device's microphone it
shows the route, ping, the loss the server reports back
(`remote-inbound-rtp`), the sent and target bitrate; for each person heard,
route, loss, concealed samples, jitter and jitter buffer. It samples only
while open. "TCP fallback" as the route means the server's UDP ports
(50000-50100) are not reachable from that device; over TCP a single lost
packet holds up the audio behind it.

On the server, `docker logs yappa-livekit` shows how each participant
connected.

## Microphone sensitivity

The voice gate's sensitivity is shown in dB, like Discord's input
sensitivity: the meter runs evenly from -60 dB (the quietest it shows) to
0 dB, and `YappaAudioPreferences.sensitivityDb` / `describeSensitivity` turn
a level into "-53 dB". Under the meter it reads "Sensitivity: -53 dB", with
"(automatic)" while "Set sensitivity automatically" is on. The saved value
is still the 0 to 1 level (`yappa_audio_manual_sensitivity`), so nothing
moved for existing settings. The scale ends at -60 dB, not Discord's -100,
because the gate's automatic tuning is on that scale.

## Ideas not done

- High without WebRTC's filter in front of the model (Discord turns its
  standard suppression off when Krisp is on). It is a capture constraint, so
  switching between Standard and High would then need a rejoin.

- A strength slider. The native API already takes an attenuation limit in dB
  (`attenuationLimitDb`; 100 = unlimited, what High uses).
- Using the model's speech estimate for voice activity detection instead of
  the level gate.
