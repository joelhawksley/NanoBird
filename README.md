# NameThatBird

A standalone SwiftUI **watchOS 10+** app for user-initiated, on-device BirdNET
v2.4 sound identification. There is no iPhone app target, WatchConnectivity,
server, account, analytics, or runtime model download.

**Status:** implemented with real converted models, Mac reference parity,
watchOS simulator inference, and unsigned physical-Watch builds. Physical-Watch
microphone/GPS behavior, latency, peak memory, battery cost and signed deployment
still need device validation. This is not a claim that the models meet a Watch's
resource limits. See [validation and limitations](docs/VALIDATION.md).

## Build

Use full Xcode (verified with Xcode 26.4), an Apple silicon Mac, and Python 3.12
for conversion. No third-party Swift dependencies are required. Conversion is
development tooling, not part of the installed app.

1. Keep your original exports outside the repository. The converter reads
   `audio-model.h5`, `meta-model.h5`, `MelSpecLayerSimple.py`, and `labels/en_us.txt`
   from the Keras export, plus both original SavedModels and their English labels
   from the protobuf export. Both label files must match, in order.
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

### Command-line checks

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

Try **“Siri, NameThatBird”**. The app publishes an App Shortcut using its
application-name token, plus **“Siri, identify a bird with NameThatBird”** and
**“Siri, start listening with NameThatBird”**. The **Identify a bird** action is
also discoverable by Shortcuts; help is under **History > About & privacy**.
No iPhone companion or separate intent extension is needed.

The intent opens the Watch app and queues one request until its scene is active
and its view is ready, including a cold launch. It selects Listen and calls the
same coordinator as the button. Repeated pending requests coalesce; invocations
while identification is running do not queue another recording. Permission
prompts, required location and cancellation use the same flow. Recording must
start in the foreground, but a started capture can continue in the background.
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

Tap **Listen**. The app obtains microphone permission and a required When In Use
location, computes the eligible-species filter, records about 6.2 seconds, then
analyzes the first six seconds in two independent three-second windows. It
resamples to mono 48 kHz if necessary. A short/incomplete recording is rejected,
not silently padded.

The landing screen has no app-name heading, idle status or scrolling content;
it shows the bird icon and Listen button. Errors and results remain scrollable
so permission guidance and all detections are accessible. During recording the
status is simply **Listening**. The system display name and Siri metadata remain
**NameThatBird**.

A usable fix must have finite valid coordinates, nonnegative horizontal accuracy
at most **1,000 m**, and a timestamp no older than **120 seconds** (up to five
seconds of clock skew is tolerated). Location requests time out after 30 seconds.
Disabled services, denied/restricted permission, stale/poor fixes or empty
eligible-species lists **block identification**, with retry/settings guidance.
Authorization/freshness are rechecked before/after capture; authorization is
checked again before displaying results. There is no unfiltered fallback.
Core Location may itself depend on available system location services/connectivity;
the application makes no network requests.

The metadata score threshold is `>= 0.03`, matching BirdNET-Analyzer's species
eligibility behavior. It is a mask, **not an acoustic-score multiplier**.
The exact model-input coordinates, seasonal bin, model version and threshold
key a one-entry, in-memory cache; a new usable fix is still required each session.
Dates use Gregorian local-calendar day-of-year mapped into 48 equal seasonal
bins, leap-year aware, following the pinned birdnetlib convention documented in
[validation](docs/VALIDATION.md); ISO weeks 1–52/53 are not fed to this model.

Results show at most five eligible bird labels with score `>= 0.25`, ranked by
their maximum score across the two windows. The ten non-bird classes are
excluded. Empty results show **No confident match**. Scores are explicitly
not calibrated probabilities, and identifications can be wrong.

The most recent 100 completed sessions (including no-match sessions) are saved
locally with date, seasonal week, model version, names and scores, **not raw
audio or coordinates**. History uses atomic, protected writes and is excluded
from backup; it can be deleted in the app. Corrupt history is surfaced and not
silently overwritten. Audio uses a protected temporary file, deleted after
success, error or cancellation; a leftover from a killed process is removed at
next launch. App termination before cleanup can leave that protected temporary
file until the next launch.

The audio background mode lets an already-started, user-initiated recording
continue when the wrist lowers or the app backgrounds, for the same bounded
6.2-second capture. Permissions, location acquisition and filtering must finish
with the app active before recording starts; backgrounding during those setup
phases cancels the request. Recording never starts or automatically restarts in
the background. Calls/Siri, audio route changes, media-services reset and explicit
cancellation still abort the session.

After capture the audio session is deactivated. Audio decoding and model inference
wait until the app is active again; this app does **not** claim a background CPU
budget for inference. A model call already in progress may be suspended until
the app returns. Result publication waits for activation and revalidates the
required location; a fix that has expired blocks identification with retry
guidance. The temporary recording is protected with `completeUnlessOpen` so an
open recording can finish while locked, but a closed file cannot be reopened
while locked. It is deleted after foreground decoding or cancellation, or at
the next launch after termination. No audio is added to history.

A running Core ML call cannot be preempted; cancellation suppresses its result
and is checked between windows. There is **no always-on listening**, workout
session, extended runtime session, silent playback or background-location
entitlement. Physical-Watch recording continuity, locking and CPU limits still
need device validation; simulator tests do not establish those hardware behaviors.

## Licensing

Application source is MIT licensed. BirdNET models, labels and model adaptations
are **CC BY-NC-SA 4.0**, for noncommercial use only. Attribution, modification
notices and the full model license are bundled and readable under **History >
About & privacy**. Read [MODEL-NOTICE.md](MODEL-NOTICE.md) before sharing builds or
converted models, including ShareAlike and distribution-channel/DRM obligations.
This project is not affiliated with or endorsed by BirdNET.
