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

## Landing screen and background capture

The landing view is not a ScrollView. It displays the bird icon and Listen
button, with no app-name title, Ready text or foreground-only disclaimer.
`ViewThatFits` drops the decorative icon if vertical space is constrained
(including large accessibility text). Errors/results remain scrollable.
Recording status is **Listening**, without a duration in the UI.

`UIBackgroundModes = [audio]` is included in the Watch app's Info.plist.
Apple's watchOS audio policy allows recording to **start only in the foreground**
and continue in the background, subject to CPU limits. The app retains the
existing `.record` AVAudioSession and bounded AVAudioRecorder duration; it no
longer cancels a started capture on scene inactivity/backgrounding. Pre-capture
setup cancels on backgrounding, and scene activation is checked immediately
before starting the recorder. Audio interruptions still fail the session;
there is no background restart.

At capture completion the recorder stops and audio session deactivates. There is
no attempt to extend the recording, play silence, use a workout/extended-runtime
category, or enable background location. Decode/inference waits for activation
and unlock; result publication also waits and rechecks usable location. If the
cached session fix is stale by then, identification fails rather than using it
or silently disabling filtering. A protected `completeUnlessOpen` recording file
allows writes through an existing open handle while locked; closed-file reads
wait for foreground activation. Cleanup follows decoding/cancellation, with
launch recovery after termination.

Watch-hosted tests cover the generated background-mode array, per-phase
background cancellation policy, foreground-wait activation/cancellation, and
the existing Siri readiness, file decoding and real-model inference. These
are **not** a wrist-down microphone, lock-state or background CPU hardware test.
An in-progress model call may be suspended after audio runtime ends; no
background inference completion guarantee is made.

All six Watch-hosted tests passed on watchOS 26.4. Updated landing screenshots
were inspected on Series 11 (46mm) and SE 3 (40mm): icon and Listen button fit,
without branding, Ready text, disclaimer or a scroll container. The simulator
rejects `simctl ui content_size` for this Watch runtime as unsupported, so
maximum Dynamic Type and VoiceOver still require device validation. Unsigned
physical-watchOS Release compilation also succeeded.

References: Apple's
[Enabling Background Sessions](https://developer.apple.com/documentation/watchkit/enabling-background-sessions)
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
- Two Watch-hosted tests passed on the watchOS 26.4 Ultra 3 simulator: **real CPU
  metadata + acoustic inference with a positive identification**, and PCM16
  recording-file decoding/truncation with short-recording rejection. No stub
  model or network inference is used.
- Mac Swift tests cover fix quality/age, leap-year dates, cache keys, eligibility
  boundaries, empty filters, deterministic ranking, non-bird exclusion, malformed
  outputs and protected history persistence/corruption. The optional integration
  test compiles both actual packages and compares two natural-audio windows
  through the production engine against reference scores. All 11 Mac tests pass
  with real-model integration enabled.
- Release compilation for generic physical watchOS succeeds with signing disabled.
  That is not signed deployment, physical recording, GPS validation or a memory
  feasibility result.

The machine lists a paired physical Watch, but a connection could not be
established. No signing team was selected and no app was installed on that Watch.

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
   lock/unlock, force-termination and relaunch. Verify the bounded capture
   continues after wrist-down/Crown, never starts/restarts in background, and
   finishes decoding/inference only after activation. Check temporary-file removal and verify no
   interrupted session is saved as a completed result.
3. Capture cold-process and repeated-session latency with the `org.birdnet.watch`
   inference logs. Use Instruments Allocations/VM Tracker for **peak** resident
   memory, including first model specialization and metadata-to-acoustic
   transitions. Check for jetsam across supported Watch models.
4. Profile repeated six-second sessions with Instruments Energy Log/device
   battery observations, under consistent screen/GPS/network conditions. Report
   sessions, elapsed time, thermal state and battery change; do not infer battery
   cost from simulator or Mac timing.
5. Check on-bird, no-bird, wind, quiet and clipping-heavy recordings, real
   location masks, score thresholds, persisted history, deletion and VoiceOver.
   Validate acoustic behavior against the same recorded windows off-device.
6. Review license/distribution-channel compatibility before redistribution.
   Signing, provisioning and any App Store/TestFlight review are separate from
   the unsigned builds tested here.
