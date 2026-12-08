# Validation and remaining device work

## NameThatBird and Siri update

The system display name and Siri metadata remain **NameThatBird**; the app UI
has no app-name branding. Repository, bundle identifiers, targets, schemes and
technical BirdNET attribution are unchanged.

The app's `IdentifyBirdIntent` is included in the Watch app, not an extension.
It uses foreground `supportedModes` on watchOS 26+ and `openAppWhenRun = true`
for the watchOS 10+ baseline. `AppIntent`, `AppShortcutPhrase` and
`AppShortcutsProvider` are available on watchOS 9+ in the Apple SDK.
The automatic shortcut contains the application-name-only phrase plus
“Identify a bird with ${applicationName}” and
“Start listening with ${applicationName}”. Xcode's App Intents extractor accepts
the phrases and emits a discoverable foreground action in
`Metadata.appintents/extract.actionsdata`.

The action only queues a foreground request on the same shared `AppModel`
used by the Listen button. A cold launch waits for both scene activation and
view readiness; repeated pending deliveries coalesce. Requests while busy are
discarded, not replayed after completion. The Listen coordinator remains the
only permission/location/recording/inference path.

Targeted tests cover readiness in either order, warm/repeated delivery, busy
delivery, manual-start races and cancellation. The Watch-hosted intent test
calls the actual `perform()` and checks that no permission/recording phase starts
before the view is ready. This is not a real Siri speech/indexing test.

**Exact utterance limitation:** a valid app-name-only phrase does not reserve
“Siri, NameThatBird” or guarantee its interpretation. Removing spaces does not
guarantee recognition. Siri might simply open the
app rather than execute its action; use the longer published invocation if
needed. Voice recognition, shortcut indexing/discoverability and foreground
handoff must still be checked on a signed physical Watch in the user's Siri
language. No physical-Siri success is claimed. Siri may require connectivity;
the existing local-identification privacy claim does not cover Siri services.

Apple references:
[AppShortcutsProvider](https://developer.apple.com/documentation/appintents/appshortcutsprovider),
[AppShortcutPhrase](https://developer.apple.com/documentation/appintents/appshortcutphrase),
[openAppWhenRun](https://developer.apple.com/documentation/appintents/appintent/openappwhenrun),
[supportedModes](https://developer.apple.com/documentation/appintents/appintent/supportedmodes).

## Continuous listening and landing screen

The landing view is not a ScrollView. It displays a large, round Listen button
without a logo, title, idle status or disclaimer. The bird logo is the app icon.
During startup, a spinner replaces the button label without changing the
screen layout. Errors and results remain scrollable.
There is no recording status label. Stop is pinned above live results, outside
their ScrollView. The detection list omits the header, model scores and disclaimer.

The user-started session has no fixed duration and runs until Stop or an
interruption/error/system termination. `AVAudioEngine` input is converted to
mono Float32 48 kHz by a persistent AVAudioConverter. The audio tap's lock-protected
processor directly assembles exact 144,000-sample windows; it never launches a
Task per audio buffer. Input buffers are capped at 8,192 frames and supported
rates at 8–192 kHz, with one/two input channels and a fixed-capacity output buffer.
Unsupported formats/buffers fail explicitly.

`UIBackgroundModes = [audio, location]` is included in the Watch app's Info.plist.
Apple's watchOS audio policy allows recording to **start only in the foreground**
and continue in the background, subject to CPU limits. The `.record` audio
session and input tap remain active until Stop or failure. Core Location's
`allowsBackgroundLocationUpdates` is watchOS 4+ and supports continuous,
foreground-started location sessions with When In Use authorization. It is
enabled only for the user-started listening session and disabled on Stop/failure.
There is no Always permission request or unrelated keepalive category.

Each audio callback rejects expired/inaccurate locations; a one-second session
monitor checks location authorization/freshness and audio-engine activity too. New usable fixes update
the audio deadline. Every inference derives the current coordinate/season key
and uses the corresponding eligibility mask. Movement/season changes during
inference discard the old result. Location failure or expiry stops, never falls
back to unfiltered identification. Background GPS delivery is not guaranteed;
if fixes cannot stay usable, listening ends with retry guidance.

One consumer runs inference serially, with one newest pending window and less
than one partial window. Replaced windows are deliberately skipped. Model work
starts and results publish only while active; a held background window is
discarded on activation before the newest queued window is processed. An
in-progress Core ML call may be suspended and cannot be preempted, but Stop
immediately releases microphone/location and suppresses its result.

No audio file or duration-proportional storage is created. Three retained
144,000-Float raw windows total about 1.7 MB, with at most one transient replacement
window, fixed resampler buffers and the model frontend/network's separate working
memory in addition. History stores accumulated detections per session, keeping
the highest score per species, and at most 100 session entries; no raw audio or
coordinates are saved. Only already-persisted results survive termination.

Nine Watch-hosted tests passed: generated modes/per-phase policy, activation/
cancellation waits, Siri readiness, streaming newest-window backpressure,
44.1 kHz stereo-to-48 kHz mono conversion, stale-location stop/no restart, and
actual one- and two-window model inference with moved-filter/partial-window
rejection. Core tests additionally cover
sample-preserving fragmented assembly, 100-window bounded retention and invalid
audio rejection. These are **not** a physical microphone, wrist-down, long
background GPS, lock-state, battery or CPU/thermal hardware test.

Landing screenshots were inspected on Series 11 (46mm) and SE 3 (40mm).
The Watch simulator rejects `simctl ui content_size` as unsupported, so maximum
Dynamic Type and VoiceOver still require device validation.

References: Apple's
[Enabling Background Sessions](https://developer.apple.com/documentation/watchkit/enabling-background-sessions),
[allowsBackgroundLocationUpdates](https://developer.apple.com/documentation/corelocation/cllocationmanager/allowsbackgroundlocationupdates),
and WWDC 2017 session 501, **What's New in Audio**, recording-policy section
([archived transcript](https://nonstrict.eu/wwdcindex/wwdc2017/501/)).
The current Apple article describes the audio mode but focuses on playback;
the session explicitly describes foreground-started background recording.
Apple's original session URL now redirects to the WWDC index.

## Verified locally

- Xcode 26.4 (17E192), watchOS 26.4 SDK; target minimum watchOS 10.
- Both generated FP32 ML Programs compile with the Core ML compiler's explicit
  watchOS compatibility/deployment checks.
- Standalone simulator app installed and launched without an iPhone app.
- Watch-hosted tests passed for **real CPU metadata + acoustic inference with a
  positive identification**, streaming resampling/backpressure, location expiry
  and session/Siri readiness. No stub model or network inference is used.
- Mac Swift tests cover fix quality/age, leap-year dates, cache keys, eligibility
  boundaries, empty filters, deterministic ranking, non-bird exclusion, malformed
  outputs and protected history persistence/corruption. The optional integration
  test compiles both actual packages and compares two natural-audio windows
  through the production engine against reference scores, including the new
  single-window streaming path.
- Release compilation for generic physical watchOS succeeds with signing disabled.
  That is not signed deployment, physical recording, GPS validation or a memory
  feasibility result.

The continuous-listening update passed all 20 Mac tests with real-model
integration enabled and all nine Watch-hosted tests. These counts include the
new streaming tests, not just the original timed-capture implementation.

A signed Release build on an Apple Watch Ultra 3 running watchOS 27.2 produced
**No confident match** after microphone and location authorization. This confirms
that an audio window was captured and processed, not that a bird was correctly
identified. Long sessions, background behavior, peak memory, battery and thermal
limits remain unvalidated.

## Model semantics and numerical evidence

The source exports' checksums and measured per-case errors are in
[`parity.json`](parity.json). Regenerating models produces the fresh report in
`conversion-output/parity.json`. These measurements are macOS CPU measurements;
they are not physical-Watch measurements.

| Property | Verified result |
|---|---|
| Acoustic signature | `basic(inputs: float32[N,144000]) -> scores[N,6522]` |
| Acoustic SavedModel output | Logits; sigmoid exactly once for displayed scores |
| Acoustic Keras output | Already sigmoid; retained in converted backbone |
| Actual frontend outputs | Two `[N,96,511,1]` bands; joined to `[N,96,511,2]` |
| Low band | 2,048-point periodic Hann FFT, step 278; 0–3,000 Hz, 96 mel bins |
| High band | 1,024-point periodic Hann FFT, step 280; 500–15,000 Hz, 96 mel bins |
| Spectral operation | Normalize each window to [-1,1] with epsilon `1e-6`; STFT **real component**, mel projection, square, learned fractional power, reverse mel axis, transpose |
| Metadata source signature | Raw `float32[N,3]`: latitude, longitude, seasonal week |
| Metadata network input | 144 exact positional features, computed in Swift |
| Labels | Both export label files match exactly in all 6,522 positions |
| Audio cases | 6 synthetic + 8 real reference-soundscape windows |
| Worst acoustic absolute score error | 0.00024747, including degenerate synthetic cases |
| Worst natural-audio absolute score error | 0.00003246 |
| Top-1 / score >= 0.25 masks | Unchanged for every tested acoustic case |
| Metadata cases | 54, including all 48 seasonal bins, both hemispheres, poles, equator, date line and yearlong sentinel |
| Worst metadata absolute score error | 0.00000722 |
| Metadata eligibility masks at >= 0.03 | Unchanged for all 54 tested cases |

These are bounded numerical comparisons, **not bitwise equality or a universal
accuracy guarantee**. The converter fails if an acoustic output differs by more
than `0.0005`, a metadata output by more than `0.00002`, a tested decision mask
changes, or the top-1 label changes. The fractional power amplifies near-zero FFT
roundoff: the largest tested spectral-tensor error was about `0.01138`, despite
small output-score errors. Both spectral and complete-pipeline comparisons are
required; spectral error alone is not the acceptance test.

### Why the frontend is not a magnitude spectrogram

Inspection of the **actual supplied SavedModel** found `RFFT -> Cast(complex64,
float32)` in both MEL_SPEC paths, not `ComplexAbs`. The supplied Python frontend
does the same. Casting discards the imaginary part before mel projection; using
`abs(STFT)` would change the model. Swift uses a full Accelerate complex FFT with
zero imaginary input and takes the real bins without real-FFT scaling shortcuts.
TensorFlow's generated Hann and mel constants are exported verbatim.

### Metadata encoding

For each coordinate, the supplied graph normalizes latitude as `(lat+90)/180`
and longitude as `(lon+180)/360`. It normalizes seasonal week as `(week-1)/48`.
Each scalar produces 48 features:

```text
sqrt(2) * sin(2*pi*normalized + offset*pi/48), offset = 0...47
```

The week features are zeroed when `week <= 0` or `week >= 49`. Latitude,
longitude, then week features are concatenated. This is **not** 24 harmonics of
sin/cos. The app never uses the yearlong sentinel for identification.

Direct SavedModel conversion failed on week-mask singleton-axis handling.
A rank-preserving reconstruction matched the original graph, but converting
its sinusoidal frontend to Core ML yielded an unacceptable `0.03855` output
error in the first tested location. That conversion was rejected. Executing
the graph's exact positional encoding in Swift and converting only the learned
dense network passed the full parity and mask checks above.

The model accepts seasonal bins, not dates. BirdNET-Analyzer documents 1–48
weeks; its command-line interface takes an explicit week. For automatic dates
this app adopts birdnetlib's explicit, leap-aware mapping:
`ceil(dayOfYear / daysInYear * 48)`, using the recording's Gregorian local date.
This convention is deliberate and covered at leap/year/bin boundaries; it is
not ISO week-of-year and is not an undocumented 52-to-48 clamp.

Pinned references:

- [BirdNET-Analyzer v2.4.0 model and species filtering](https://github.com/birdnet-team/BirdNET-Analyzer/tree/63871af6de567e1f12b86d2b7dec9f2d31aad90f/birdnet_analyzer)
- [birdnetlib date mapping](https://github.com/joeweiss/birdnetlib/blob/c2ea5f8c4ac8e68c0f659c1253b930b8545272ff/src/birdnetlib/utils.py#L6-L10)
- [Reference soundscape, pinned source](https://github.com/birdnet-team/BirdNET-Analyzer/blob/63871af6de567e1f12b86d2b7dec9f2d31aad90f/birdnet_analyzer/example/soundscape.wav)
- [Conversion prior art, not adopted as authoritative semantics](https://github.com/gioneill/BirdNET-CoreML)

## Performance and hardware limitations

The validated configuration explicitly requests **CPU only**, with FP32 model
compute precision. It makes no Neural Engine/GPU availability claim on a Watch.
FP16 has not been validated and is not used. Metadata is loaded/inferred/released
before the acoustic model is loaded. The engine retains only a one-entry
eligibility cache and labels; Core ML may maintain its own internal caches.

Illustrative local measurements, not comparable to Watch hardware:

| Environment / scope | First | Subsequent |
|---|---:|---:|
| macOS Core ML acoustic prediction only, excluding frontend/model load | ~50 ms | ~6.4 ms median |
| watchOS simulator Debug, metadata load + inference | ~141 ms | Not measured |
| watchOS simulator Debug, acoustic load + Swift frontend + two windows | ~878 ms | Not measured |

Memory and battery were **not** measured on a physical Watch. Converted packages
total about 77 MiB on disk; disk size is not peak resident memory. CPU inference
may exceed a Watch's practical latency, thermal or memory budget even though
Mac/simulator tests pass.

Before calling the app hardware-ready, use a connected, signed Watch build and:

1. Test location allowed/denied/restricted, global services off, indoor timeout,
   stale/inaccurate fixes, retry, date/time-zone change and real movement. Verify
   no recording/identification after a blocked fix and no unfiltered fallback.
2. Test microphone denial, a full capture, cancellation at every phase, incoming
   calls/Siri, Bluetooth route changes, wrist lowering, app backgrounding,
   lock/unlock, force-termination and relaunch. Verify continuous input and
   authorized background GPS after wrist-down/Crown, no background start/restart,
   immediate Stop cleanup and foreground-only new inference/publication. Check
   that raw audio is never written to disk and verify no
   interrupted session is saved as a completed result.
3. Capture cold-process and repeated-session latency with the `org.birdnet.watch`
   inference logs. Use Instruments Allocations/VM Tracker for **peak** resident
   memory, including first model specialization and metadata-to-acoustic
   transitions. Check for jetsam across supported Watch models.
4. Profile sustained user-started sessions with Instruments Energy Log/device
   battery observations, under consistent screen/GPS/network conditions. Report
   sessions, elapsed time, thermal state and battery change; do not infer battery
   cost from simulator or Mac timing.
5. Check on-bird, no-bird, wind, quiet and clipping-heavy recordings, real
   location masks, score thresholds, persisted history, deletion and VoiceOver.
   Validate acoustic behavior against the same recorded windows off-device.
6. Review license/distribution-channel compatibility before redistribution.
   Signing, provisioning and any App Store/TestFlight review are separate from
   the unsigned builds tested here.
