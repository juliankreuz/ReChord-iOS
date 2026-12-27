# ReChord iOS Audio, Video & C++17 DSP Rules

Covers `ReChordAudio`, `ReChordDSP`, `ReChordAnalyzerC`, `ReChordLoopMixC`, `AudioFidelity`, `StreamFormatProbe`, and `MusicVideoPlayerView`. Read alongside [AGENTS.md](../AGENTS.md) and [ARCHITECTURE.md](ARCHITECTURE.md).

## Ownership & Thread Boundaries
- **Main / Control Thread (`@MainActor` / control callers):** `ReChordPlayerEngine`, `PlaybackClock`, `NowPlayingBridge`, `AudioSessionSupervisor` event delivery, queue mutations (`QueueEngine`, `SmartQueueOrderer`), and EQ/PEQ parameter updates (`rechord_eq_update` hands off atomically to the audio thread).
- **Background / Async Actors:** `StreamResolver`, `StreamFormatProbe`, `TrackAnalyzer` (offline analysis), `AudioTrackDecoder`, `ProgressiveLosslessStream`, `ProgressiveWebMOpusStream`, network stream probing, and artwork extraction. Never block the main thread on URL probing, decoding, or file I/O.
- **Real-Time Audio / DSP Thread (Hard):** All `*_process`, `*_read`, and `*_write` functions inside `ReChordLoopMixC` (`rechord_dsp_rt.h`), `AudioRingBuffer`, `RealtimeEqualizer`, and `AVAudioEngine` render callbacks must be strictly:
  - **Lock-free** (no mutexes, `os_unfair_lock`, `DispatchQueue.sync`, or actor awaits).
  - **Allocation-free** (no `malloc`/`new`, Swift array/string growth, or Objective-C messaging).
  - **Non-blocking** (no disk I/O, network I/O, logging I/O, or sleeps).
- **Bass-Reactive Telemetry (`sampleBassEnergy()`):** `ReChordPlayerEngine.sampleBassEnergy()` feeds the **Speaker** Now Playing skin (`SpeakerSkinView`) from lock-free spectrum/FFT snapshots on the UI display loop—never add locks, allocations, or UI coupling inside real-time audio callbacks.

## Playback & Audio Session Discipline
- **Dual-Deck Engine (`ReChordPlayerEngine`):** Keep gapless transitions, crossfade, AutoMix (`AutoMixPlanner` / `LoopMixRendererBridge` / `ReChordPlayerEngine+Automix`), Stop After This Track (`sleepTimerStopAfterEntryId` / `toggleStopAfterTrack`), Speed/Pitch/Concert Tuning (`PlaybackTuning`, `AVAudioUnitTimePitch`), and Seamless Quality Upgrade coordinated cleanly without retiring active audio prematurely or letting a spare/retired deck overwrite live playback metadata or `AudioOutputStatus`.
- **AutoMix Engine & Safety (`ReChordPlayerEngine+Automix`, `AutoMixEngine`, `SmartQueueOrderer`):**
  - Support all 5 `AutomixStylePreset` curves (`auto`, `smooth`, `rise`, `clubBlend`, `fade`), loudness matching (ignoring unmeasured `0.0` LUFS sentinels), harmonic key-aware transitions, late cue re-anchoring, monotonic ramp latching, direct-stream handoff, and Camelot circle-of-fifths `SmartQueueOrderer` sorting.
  - Downsample offline analysis PCM to 11,025 Hz mono (capped at 10 minutes), guard late async analysis tasks with `!Task.isCancelled`, bypass cleanly while Pure Path is active, and restore unity output volume whenever AutoMix disables, pauses, or switches queues.
- **Direct Source Stream vs. Seamless Quality Upgrade:** Keep these paths distinct. Local file playback and `isVideoOrigin` tracks must stay isolated from online quality-upgrade races, speculative YouTube preloads must not poison `StreamAudioCache` when Direct Source Stream with enabled add-ons is active, and online quality badges must never flash before the active track's decoded format is confirmed.
- **Remote Streaming Paths (`RemoteStreamPlayer`, `ProgressiveLosslessStream`, `ProgressiveWebMOpusStream`, `StreamFormatProbe`):**
  - Use `StreamFormatProbe` (`ReChordCore`) to classify containers and formats deterministically before routing.
  - Route remote lossless HTTP/FLAC/ALAC streams through `ProgressiveLosslessStream` and WebM/Opus streams (e.g., itag 251) through `ProgressiveWebMOpusStream` (EBML/SimpleBlock demuxer + CoreAudio `kAudioFormatOpus` decoder), sending `ReChordVersion.userAgent` on outbound requests.
  - Keep `AVPlayer`-based HLS/MP4 playback in `RemoteStreamPlayer` cleanly isolated from off-main-thread KVO/seek callbacks (`status`, `timeControlStatus`, and video observations strictly nonisolated; zero Swift 6 actor-queue traps), and clamp all timestamp/sample-rate math via `ReChordSafeMath`.
- **Queue, Cold-Start Persistence, Repeat, Stop After & Autoplay:** Preserve queue order, manual reorder (including upward/downward drag-to-reorder), Shuffle/Play intent, one-shot `sleepTimerStopAfterEntryId` pause-and-reset behavior, and paused state through `QueueEngine`. Persist the active queue and playback position across cold starts via `PersistedQueueStore` (`queue_state_v1.json`), restoring paused without waking audio output and filtering out online entries when in `Local Only` mode. Keep Repeat (`Off` / `All` / `One`) independent from Autoplay—never hide or suppress Autoplay solely because Repeat All is enabled.
- **Audio Route, Native Clock Matching & Interruption Safety (`AudioSessionSupervisor`):**
  - Track route snapshots (`AudioRouteSnapshot`) and interruption/route-change events (`AudioSessionEvent`) deterministically.
  - Honor play/pause intent across route changes; handle Bluetooth disconnect by pausing cleanly instead of blasting speaker audio.
  - On clock-switchable direct hardware routes (USB DAC, wired Lightning/USB-C dongle, HDMI), configure `.default` route-sharing policy (avoiding `.longFormAudio` 48 kHz clock pinning) and stereo 2-channel output on stereo DACs, cycle inactive → `setPreferredSampleRate` → active, verify the live hardware rate via a non-competing `AudioQueue` probe (`probeHardwareOutputSampleRateHz`) without spawning a second `AVAudioEngine`, and cache failed rates with a bounded 15 s cooldown.
  - Wrap `AVAudioEngine` `connect`/`prepare`/`start` in `ReChordObjCExceptionGuard` (`rechord_objc_try.mm` `NS_NOESCAPE` stack block—never `withoutActuallyEscaping` over an unwinding ObjC exception) so MFi/USB DAC drivers that throw an `NSException` on direct `outputNode` wiring fall back cleanly to unity-gain `mainMixerNode` instead of crashing.
  - Keep `UIBackgroundModes: [audio]` intact in `App/Info.plist`.
- **Now Playing & Remote Commands (`NowPlayingBridge`):** Keep lock-screen title, artist, album, duration, elapsed time, playback rate, artwork, and `RemoteCommandHandlers` synchronized with the active deck only.
- **CoreAudio USB Rate Matching:** Prefix USB-specific controls and labels clearly (`"USB only"`, `"CoreAudio USB"`). Never show raw internal error codes in user-facing DAC/output messages.
- **Output Errors, Volume & Lead-In Silence:** Output/route failures must never skip tracks or spend track retry budgets. Keep shown volume equal to applied volume across output switches and slider drags. Apply USB lead-in silence only when DAC, driver, sample rate, or bit depth changes—never on built-in/AirPlay outputs, same-format track changes, or same-format seeks.

## Switch to Music Video (Hard Reliability Rule)
- `ReChordPlayerEngine` MUST expose `@Observable`-backed `activeVideoPlayer` and `hasActiveVideoTrack` state so toggling Music Video immediately triggers SwiftUI updates and mounts `MusicVideoPlayerView` with live frames.
- **HLS Reuse:** When streaming an HLS manifest (`application/vnd.apple.mpegurl`) that includes video renditions, `RemoteStreamPlayer` MUST reuse `audioPlayer` directly inside `AVPlayerLayer` (frame-locked audio and video, zero extra bandwidth or `403` failures).
- **MP4 Fallback Probing:** When streaming adaptive audio-only MP4, `StreamResolver` MUST probe any candidate `video/mp4` URL (or fall back to the probed `hlsManifestUrl`) before exposing `videoURL`.

## C++17 Targets & Math Flags (`Packages/ReChordKit/Package.swift`)
- **`ReChordAnalyzerC` (`rechord_analyzer.h`):**
  - Offline analysis (resampling, tempo/beat tracking, mel/vocal spectrogram, loudness, phrase boundaries).
  - **MUST retain `-fno-fast-math`** for exact IEEE floating-point behavior. Never add `-ffast-math`.
  - Free heap buffers returned by C functions via their matching bridge free function (e.g., `rechord_free_float_buffer` for `rechord_resample_mono`).
  - Header changes must stay pure C (`extern "C"`) and preserve repo-root `native/` compatibility.
- **`ReChordLoopMixC` (`rechord_dsp_rt.h`):**
  - Real-time lock-free SPSC stereo `Float32` ring buffer (`ReChordRingBuffer`), 20-slot SVF biquad EQ / Parametric EQ + `PeakLimiter` (`ReChordEqEngine`), LoopMix renderer, DSD decimator (`Accelerate`), and `rechord_objc_try.h`/`.mm` Objective-C exception bridge.
  - Always validate frame counts, buffer pointers, and non-zero sample rates before processing.
  - Pair every `*_create` allocation with `*_destroy` in Swift `deinit`.

## DSD & Audio Fidelity Scoring (`DsdEngine`, `AudioFidelity`)
- Preserve exact `DsdFormat`, `DsdPcmDecimator`, `DsdFilter`, and `DoPFramer` container handling (`DSF` / `DFF`).
- Follow ReChord's diagnostic fidelity policy (`../../docs/features/audio-fidelity-ui-optimization.md`):
  - The 0–100 `AudioFidelity` score assesses known alteration of **decoded PCM** (diagnostic only, never changes audio routing).
  - Separate verification verdict from score: resampling, DSD-to-PCM conversion, active DSP (`12-Band Equalizer` / `Tone Pad Equalizer` / `Parametric EQ`, `Speed & Pitch`), Bluetooth re-encoding, and precision narrowing lower the score; missing metadata blocks `VERIFIED` without inventing arbitrary deductions.
  - Wired Lightning/USB-C dongles with Pure Path enabled and USB DACs qualify for `nativeRateMatch` (`100/100`) only when hardware actually locks to the source sample rate with DSP bypassed—never fake bit-perfect on 48 kHz-locked built-in speakers or when CoreAudio resamples.
  - Scope MQA unity-volume checks (`mqaNeedsUnityVolume`) strictly to bit-perfect candidates (`isUSBBitPerfectCandidate`, including Pure Path wired dongles), excluding `isMqaPassthrough` when software attenuation breaks MQA unfolding, and surface `dsdBlockedBySoftwareVolume` clearly when software volume forces DSD playback through PCM (`AudioPipelineVerdictHelpers`).
  - Always reflect the active output's confirmed format—never stale telemetry from a previous track or deck.

## Audio Tests to Run
When modifying `ReChordAudio`, `ReChordDSP`, `ReChordAnalyzerC`, or `ReChordLoopMixC`, run:
- `ReChordAudioTests` (includes `WebMOpusStreamerTests`, `StopAfterAndAutomixEngineTests`, `PersistedQueueStoreTests`, `UpstreamV1325Phase2AudioTests`, and `V1327AudioSessionAndLatencyTests`)
- `ReChordDSPTests` (includes `DsdAndAutoMixEngineTests`, `AutoMixV1324Tests`, `ParametricEqDspTests`, and `ObjCExceptionGuardTests`)
- `ReChordCoreTests` (for `Equalizer`, `PeqProfile`, `PlaybackTuning`, `AudioFidelity`, `QueueEngine`, `SmartQueueOrderer`, `StreamFormatProbe`, `UpstreamV1324ParityTests`, `UpstreamV1325Phase1Tests`, `ReleaseDateAndFidelityV1326Tests`, `V1327SheetQualityAndFidelityTests`)
