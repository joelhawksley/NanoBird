# NanoBird

A standalone SwiftUI **watchOS 10+** app for user-initiated, on-device BirdNET
v2.4 sound identification. There is no iPhone app target, WatchConnectivity,
server, account, analytics, or runtime model download.

**Status:** implemented with real converted models, Mac reference parity,
watchOS simulator inference, and a foreground listening session on a physical
Watch. Bird identification accuracy, long sessions, background behavior, peak
memory and battery cost still need device validation. This is not a claim that
the models meet a Watch's resource limits. See
[validation and limitations](docs/VALIDATION.md).

## Build

Use full Xcode (verified with Xcode 26.4), an Apple silicon Mac, and Python 3.12
for conversion. No third-party Swift dependencies are required. Conversion is
development tooling, not part of the installed app.

1. Keep your original exports outside the repository. The converter reads
   `audio-model.h5`, `meta-model.h5`, `MelSpecLayerSimple.py`, and `labels/en_us.txt`
   from the Keras export, plus both original SavedModels and their English labels
   from the protobuf export. Download both exports from the
   [BirdNET v2.4 release](https://zenodo.org/records/15050749). Both label files
   must match, in order.
2. Create the isolated conversion environment:

   ```sh
   python3.12 -m venv .venv
   .venv/bin/python -m pip install -r tools/requirements.txt
   ```

3. Optionally retrieve the pinned reference soundscape for the additional
   natural-audio parity cases and the Mac integration test:

   ```sh
   mkdir -p conversion-output
   curl -fL https://raw.githubusercontent.com/birdnet-team/BirdNET-Analyzer/63871af6de567e1f12b86d2b7dec9f2d31aad90f/birdnet_analyzer/example/soundscape.wav \
     -o conversion-output/reference-soundscape.wav
   ```

4. Convert and verify against your original exports:

   ```sh
   .venv/bin/python tools/convert_models.py \
     --keras "$HOME/Downloads/BirdNET_v2.4_keras" \
     --protobuf "$HOME/Downloads/BirdNET_v2.4_protobuf" \
     --reference-wav conversion-output/reference-soundscape.wav
   ```

   Omit `--reference-wav` for synthetic-only conversion; the natural-audio Mac
   integration test then cannot run. A failed conversion removes its success
   manifest and **blocks the app build**. Successful conversion writes the two
   FP32 `.mlpackage` models, frontend constants, 6,522 English labels and
   checksums to `Resources/Models/`, with fixtures/report in `conversion-output/`.
   Originals are never modified. Core ML conversion is CPU-only; FP16 is not
   enabled. TensorFlow 2.16.2 emits a coremltools compatibility warning; the
   supplied parity checks, not the version combination alone, are the acceptance
   gate.

5. Open `BirdNETWatch.xcodeproj`, choose the **BirdNETWatch** scheme and a Watch
   simulator, and run. For your physical Watch, choose your own Signing team and
   a unique bundle identifier, enable Developer Mode and connect/unlock the Watch.
   No development team or signing credentials are stored in the repository.

The Xcode build validates generated checksums and compiles both models with
`coremlcompiler --platform watchOS --deployment-target 10.0` before bundling.
Generated model artifacts, original exports, virtual environments, reference
audio and build products are deliberately **not committed**. A fresh checkout
requires the original model exports and the conversion step above; it never
pretends to build a working identifier without them. Converted model packages
are approximately 49 MiB acoustic + 28 MiB metadata.

With the models prepared, run `bin/screenshot` to regenerate the native
422×514 watch screenshot at `docs/screenshot.png`. It uses a 49 mm Watch Ultra
simulator and displays fictional detections without accessing the microphone.

### Command-line checks

For local CI, install [gh-signoff](https://github.com/basecamp/gh-signoff),
prepare the models with `--reference-wav` as above, and install a watchOS
simulator runtime in Xcode. Push your commit, then run
`bin/ci YOUR_WATCH_SIMULATOR_UDID`. This posts signoff only after the Mac tests
(including real-model integration) and Watch simulator tests pass.

```sh
# Core policy/history tests; real-model Mac test is skipped by default.
xcrun swift test

# After conversion with --reference-wav: real-model Mac integration too.
BIRDNET_INTEGRATION=1 xcrun swift test

# Pick an available Watch simulator identifier from this list.
xcrun simctl list devices available
xcodebuild test -project BirdNETWatch.xcodeproj -scheme BirdNETWatch \
  -destination 'platform=watchOS Simulator,id=YOUR_WATCH_SIMULATOR_UDID' \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO

# Unsigned device compilation is not installation or a hardware measurement.
xcodebuild -project BirdNETWatch.xcodeproj -scheme BirdNETWatch \
  -configuration Release -destination 'generic/platform=watchOS' \
  -derivedDataPath build-device CODE_SIGNING_ALLOWED=NO
```

The test bundle is Watch-only too. It supplies test coordinates explicitly for
testing; production identification always requires an authorized live fix.

## Behavior and privacy

### Siri

Try **“Siri, NanoBird”**. The app publishes an App Shortcut using its
application-name token, plus **“Siri, identify a bird with NanoBird”** and
**“Siri, start listening with NanoBird”**. The **Identify a bird** action is
also discoverable by Shortcuts.
No iPhone companion or separate intent extension is needed.

The intent opens the Watch app and queues one request until its scene is active
and its view is ready, including a cold launch. It selects Listen and calls the
same coordinator as the button. Repeated pending requests coalesce; invocations
while identification is running do not queue another recording. Permission
prompts, required location and Stop use the same flow. Listening must start in
the foreground, but a started session can continue capturing in the background.
Siri itself may need connectivity even though identification is local.

App Intents/App Shortcuts are available on watchOS 9+, below this app's watchOS
10 minimum. Phrases use Apple's required application-name interpolation rather
than a hard-coded global Siri phrase. Xcode validates and extracts the shortcut
metadata during the build. **The exact spoken utterance is not guaranteed**:
Siri may interpret an app-name-only request as opening the app, or resolve it
differently based on language, indexing, installed shortcuts or system behavior.
Removing spaces from the app name does not guarantee Siri recognition.
Use the longer published phrase if needed. Recognition and cold-launch invocation
through real Siri still require a connected physical Watch test; simulator/unit
tests do not establish Siri speech recognition or reserve the phrase.

### Listen

Tap **Listen**. After microphone permission, a usable required When In Use
location and the initial species filter, listening continues until **Stop** or
an interruption/error. There is no app-imposed session duration. The audio engine
resamples microphone input to mono Float32 at 48 kHz and assembles independent
144,000-sample (three-second) model windows. Partial windows are discarded on
Stop, not padded. The same exact validated frontend and real FP32 network are
used for every window.

The landing screen shows one large, round **Listen** button. After a tap, a
spinner replaces its label until recording starts. The app icon shows a white
bird on a green gradient that darkens toward the bottom; the logo does not
appear on the landing screen. Errors and results remain scrollable
so permission guidance and all detections are accessible. During recording,
**Stop** remains above the detections without a status label. The live and saved
detection lists show bird names without model scores.

A usable fix must have finite valid coordinates, nonnegative horizontal accuracy
at most **1,000 m**, and a timestamp no older than **120 seconds** (up to five
seconds of clock skew is tolerated). Location requests time out after 30 seconds.
Disabled services, denied/restricted permission, stale/poor fixes or empty
eligible-species lists **block identification**, with retry/settings guidance.
Location updates continue for the session, including in background using the
legitimate `location` background mode and `allowsBackgroundLocationUpdates`.
No Always permission is requested. Authorization/freshness are checked every
second and before/after each inference. The audio callback also rejects an
expired fix. A lost permission, stale fix or unrecoverable location error stops
the session explicitly. There is no unfiltered fallback.
Core Location may itself depend on available system location services/connectivity;
the application makes no network requests.

The metadata score threshold is `>= 0.03`, matching BirdNET-Analyzer's species
eligibility behavior. It is a mask, **not an acoustic-score multiplier**.
The exact model-input coordinates, seasonal bin, model version and threshold
key a one-entry, in-memory cache; a usable fix is still required each session
and throughout listening. Coordinates or season changes rebuild the filter.
If the key changes during inference, that obsolete result is discarded.
Dates use Gregorian local-calendar day-of-year mapped into 48 equal seasonal
bins, leap-year aware, following the pinned birdnetlib convention documented in
[validation](docs/VALIDATION.md); ISO weeks 1–52/53 are not fed to this model.

Each processed window contributes up to five eligible bird labels with score
`>= 0.25`. The ten non-bird classes are excluded. Results accumulate for the
current listening session, with one entry per species at its highest score.
Quiet windows do not remove earlier matches. The live results area stays empty
until a bird is found, with Stop pinned above the results. Scores are not
calibrated probabilities, and identifications can be wrong.

History keeps one entry per session with the same accumulated results, capped at
100 sessions. No-match sessions show only their date and time. Entries contain
the first processed window's date and seasonal week, model version, names and scores, **not raw
audio or coordinates**. Each update uses atomic, protected writes and is excluded
from backup. Corrupt history is surfaced and not silently overwritten. Killing
the app preserves only results already saved; incomplete audio is lost. No
recording files are created. A legacy timed-capture file is deleted at launch.

The audio background mode allows foreground-started input capture to continue
after wrist-down or leaving the app. Setup cancels if the app backgrounds before
listening starts. Recording never starts or restarts automatically in background.
Calls/Siri, hardware route changes, audio-engine configuration changes,
media-services reset, missing location and Stop end the session, release
audio/location services and discard queued/partial audio. A recording-category
change notification is ignored while the audio engine is running. No session
resumes itself after termination.

The audio callback converts buffers directly, without a Task per buffer. It
retains less than one partial model window; a `bufferingNewest(1)` stream keeps
only the newest pending complete window. One inference runs at a time. Slow
inference or backgrounding drops replaced windows rather than building a backlog.
Persistent raw audio storage is bounded to a partial window, one pending window
and one in-flight window (about 1.7 MB total at Float32), plus a transient window
replacement and fixed converter buffers. Core ML/frontend memory is additional
and still requires hardware measurement.

New model work and result publication run only while the app is active.
Background capture/location updates can continue, but old held audio is dropped
when the app returns and live results resume from the newest window. An in-flight
Core ML call may be suspended; no background identification completion or
unrestricted CPU budget is promised. Continuous GPS, microphone capture,
inference and history writes consume battery. watchOS may interrupt or terminate
the app due to resource/thermal limits or other system conditions, even though
the app has no fixed session deadline.

A running Core ML call cannot be preempted; cancellation suppresses its result
and is checked before publishing. There is no autonomous listening/start at
launch, workout session, extended runtime session or silent playback. Background
location is used only for required species filtering during user-started sessions,
not as an inference keepalive. Physical-Watch long-session recording, background
GPS, locking, CPU, battery and thermal limits still need device validation;
simulator tests do not establish those hardware behaviors.

## Licensing

Application source is MIT licensed. BirdNET models, labels and model adaptations
are **CC BY-NC-SA 4.0**, for noncommercial use only. Attribution, modification
notices and the full model license are bundled with the app. Read
[MODEL-NOTICE.md](MODEL-NOTICE.md) before sharing builds or
converted models, including ShareAlike and distribution-channel/DRM obligations.
This project is not affiliated with or endorsed by BirdNET.
