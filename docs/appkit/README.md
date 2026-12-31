# OpenCineAppKit (`appkit`)

The shared app shell (SHELL-02, grown by SHELL-03): the saved-camera store, the connection model,
the cameras and pair screens, the root and monitor lifetime and the common controls, over Core's
integration contract (`CameraIntegration`, see [core](../core/README.md#integration-contract-shell-02)). Swift product `OpenCineAppKit`, Android
module `com.opencapture.opencine:appkit`.

## Boundaries

- Builds on `OpenCineCore`, `OpenCineMedia`, `OpenCineMulticam` and the shared UI (plus the system zlib);
  never an integration or an app. Apps list their integrations and fill the typed slots (`AppKitRules`, Kotlin
  `AppKitRulesTest`).
- Names no brand, product or app, and keeps no unlisted mutable global (the shared UI rules scan
  it: `SharedUIRulesTests`, Kotlin `SharedUIRulesTest`).

## Voice control

An operator can start a take while standing in frame, or stop it while both hands are on the rig.
An app can compose Voice as the last item in expanded View Assist and expose command switches
under Settings, then Controls. A long press on Voice opens Controls at the Voice control card
even when all commands are off. With at least one command enabled, the operator taps Voice to
arm it and starts each command with “Camera.” The microphone uses the phone's on-device
English speech service. Once its model is downloaded, listening works on a camera Wi-Fi link
without internet access.

Start, Stop and Recall preset have separate switches. Presets can be recalled only while
the camera is idle. Each app supplies its preferences, active camera identity, recording
state and command admission. Opening Settings pauses listening. The shared controller
resumes only if Voice was armed, at least one command is enabled and the same camera
session, connection epoch and mode are still eligible. Commands remain blocked while
Settings is open.

A command acts at the first hearing that is exactly a command, not at the recognizer's final
result. `VoiceUtteranceGate` (Swift and Kotlin twins, same cases) decides when: once per
utterance, never while the sentence still grows, and a command heard while another one runs
waits for that one's result. Presets change settings, so they wait for the final words.

- iOS: interim results come about once a second and a phrase closes about two seconds after its
  end. `VoicePauseDetector` finds the pause in the microphone level and the adapter closes the
  phrase there with `SpeechAnalyzer.finalize(through:)`, but never before the first interim words:
  closed too early, a phrase comes back as punctuation and the command is lost. In noise that
  hides the pause, Start and Stop act when the next interim result repeats them.
- Android: the recognizer cannot be told to close a phrase, but sends interim results while the
  operator speaks. Start and Stop act once they stand unchanged for 0.3 s.

While Voice listens, `MonitorVoiceTool.note` always has something to read at the monitor's one
note placement: what to say now (start when idle, stop while recording, only commands that are on
in Settings), the words as they are heard, the taken command with a check and a
haptic, then the camera's answer.

On iOS, pass the same `MonitorVoiceControl` to the `voice:` parameter of
`MonitorRemoteShutter` or `monitorRemoteShutter`. When Voice stops or pauses, the
Bluetooth shutter keeps its playback session while it is still enabled on the live
monitor. Disabling the shutter leaves an active microphone running.

The iOS adapter uses Speech on supported iOS 26 devices. Android starts one on-device
recognition request per arm, with segmented audio on supported Android 13 and later speech
services. If Android ends a request, the operator can tap Voice to arm it again. Locking the
phone, leaving the app or handing the microphone to a live stream cancels listening.

## Saved cameras

`SavedCamerasStore` keeps one `SavedCamerasDocument` (version 1, JSON, dates in epoch
milliseconds, identical bytes on both platforms) at a location the app chooses in its own
namespace, plus the legacy records it was migrated from, kept mirrored for older builds (release
flow add, migrate, remove; the mirror goes in a later release).

- `load()` does a three-way merge per legacy source (base: the record hashes stored in the
  document; theirs: the legacy records now; ours: the document). Legacy edits made by an older
  build win for the fields legacy holds; document-only fields (route ids, a learned serial, route
  titles for formats without setup names) survive; cameras removed in legacy are removed.
  A read never writes legacy.
- `save(_:)` patches the legacy records in place (changed fields only; unknown fields and
  undecodable records kept verbatim; forgotten cameras removed; new ones appended), then writes
  the document with the new merge base.
- One undecodable legacy record never empties the list.
- A document from a newer build (`version` above 1) is never written; the build runs from legacy.
- Credentials, approval identities, pairing memory, media and calibration keys are never read or
  written: saved camera ids stay the legacy record ids verbatim, so they keep working.

`BodyRecordsV0` reads and mirrors the per-body JSON array two apps keep today (routes `ap`,
`wifi`, `hotspot`; `lastSetup` -> preferred route; `modelId` kept in `extras`), with dates as
seconds since 2001 (iOS) or epoch milliseconds (Android).

## Connection model and screens

`CamerasModel` (Swift `@MainActor @Observable`, macOS 14 for host tests; Kotlin `StateFlow` on a
caller scope) holds the saved cameras, the nearby sightings per integration, at most one live
attempt per camera (progress and prompt), the last failure per camera and the pairing state.

- Discovery: with no camera live and no attempt running every integration runs `discover(.passive)`;
  the pair page asks for `.active` from the integrations that list it.
- `connect(camera, route:)`, `connect(sighting)` and `addRoute(draft, to:)` start an attempt; a newer
  attempt for the same camera cancels the older one, and events from a cancelled or replaced
  attempt are dropped. `cancel`, `sessionEnded()` (the app closed the live session),
  `perform(action, for:)` (retry and use-route run here; settings, edit-route, pair-again and
  integration actions come back as a `Request` for the app).
- A connect upserts the integration's record and calls `onConnected` with the `ConnectedCamera`.
  `forget` asks the integration to drop its per-camera data, then removes the camera; `rename` and
  `forgetRoute` edit the document. `renameRoute` changes one setup title without changing its
  identity or camera name; blank restores the generated title. A codec that owns setup titles
  declares `holdsRouteTitles`, so a name cleared by an older build stays cleared on upgrade.

`CamerasMapping` turns the model into the shared page values (`CameraListItem`, setup chips,
connect steps, failure banners, `CameraPairingPresentation`; Kotlin `CameraItem` and the `Monitor*`
values). Integration copy is shown as given; the frame copy is the shell's.

`CamerasScreen` and `PairScreen` (SwiftUI over `CamerasPage` / `PairCameraPage`, Compose over
`MonitorCameraPage` / `MonitorCameraCard` / `MonitorPairCameraPage`, including the rename and remove
dialogs) render the model. Each app entry is `AppIntegration(integration, slots)`; the typed slots
are `pairing` (pair-page content while choosing), `addRoute` (builds a `RouteDraft`) and `prompt`
(renders an `IntegrationPrompt`). Shared code never asks which integration an entry is.

The deployed apps and generated Scenes reach the same cameras page through `AppShell` and
`CamerasScreen`. Android's `MonitorCameraPage` owns safe-drawing clearance, mirrored landscape
cutout insets and the Pocket page spacing (18 dp sides, 24 dp top, 16 dp bottom). App `pageFrame`
adapters retain route lifetime and pairing content without adding another cameras-page frame.
SwiftUI continues to use `CamerasPage` for that common frame.

Integrations with preparation wizards pass an `IntegrationPairingFlow` to `PairScreen`: the
current step's presentation, primary/back/selection actions and pane content. The shared page
still owns the rail, layout, diagnostics and help controls. This replaces the ordinary chooser
and its extra content for that render; passing `nil` (Kotlin `null`) resumes the connection
model's progress and recovery presentation. Discovery keeps the same pairing lifecycle.

Setup chips offer Rename setup even for a camera's only route, unless the app passes
`ShellBrand.renamesSetups` false (Pocket and Insta, whose setup menus had Forget only). The cameras and pair pages accept
optional `onPrivacy` and `onTerms` actions; `ShellActions.privacy` and `.terms` forward them through
`AppShell`. Apps keep their existing URLs or in-app legal documents. These actions do not alter
connection state or own discovery.

The cameras page can show one line under its title naming what the phone itself sees of its
links: a camera on the cable, its Wi-Fi (by name only where the OS gives it to the app) or
hotspot, cellular only, Local Network off. The app builds a `PhoneLinks` value from what its
platform shows without asking for a permission and passes it as `AppShell(phoneLinks:)` (or
`CamerasScreen(phoneLinks:)`); `PhoneLinks.status` words it as a `CamerasPageStatus` (Kotlin, in
`monitorui`), which `CamerasPage` / `MonitorCameraPage` render with an amber dot when it needs
attention. `nil` (Kotlin `null`) hides the line, so apps that pass nothing are unchanged.

Review fixtures: `ReviewScreens` (iOS simulator only) renders camera, pairing and shell states,
including legal links and a named single setup in phone and tablet orientations. It writes PNGs when
`OPENCINE_SCREENSHOTS` is set (`TEST_RUNNER_OPENCINE_SCREENSHOTS=<dir> xcodebuild test -scheme
OpenCine-Package -destination <private simulator> -only-testing:OpenCineAppKitTests`).

## Typed setup choices and operator consent

`IntegrationSlots.addSetup` returns an `AddSetupFlow`: an `AddSetupChooser` of typed
`AddSetupOption` values plus host actions and optional network or credential destinations.
The shared SwiftUI and Compose chooser renders the same title, detail, action and enabled
capabilities. Host values retain transport readiness, permission notices and integration-specific
steps. The published stored `addRoute` callback, initializer, default and mutability remain
unchanged. Shared screens prefer `addSetup` and otherwise call the legacy callback; a typed-only
entry does not synthesize legacy access. This preserves the erased callback's actor contract
without sending its non-Sendable reply or view across actors. `CamerasMapping.addSetupSelection`
reopens a failed route only while the saved route and an enabled matching option still exist.

An option can carry a `badge` the chooser shows beside its title. `StationNetworkSetupRules.setupChooser`
(Kotlin `stationSetupChooser`) sets it from `RouteBadges` and the host's `CableSight`, what the
phone sees on its cable before any prompt: USB-C is "Best"; the hotspot is "Suggested" only when the
phone sees no cable. `RouteBadges.preselected` names the route a host's own setup guide opens on:
USB-C when a camera is on the cable. Android lists an attached USB device without asking; iOS
cannot (ImageCaptureCore shows a camera only after its access prompt), so an iOS host passes
`.unknown` and keeps its own default.

Core's neutral `ConfirmationPrompt` supplies an explicit decision's copy and callbacks.
`CamerasModel.consent` binds it to the attempt token. One shared presenter renders it
(`operatorConsentPresenter` in SwiftUI, `OperatorConsentDialog` in Compose): `AppShell`,
`CamerasScreen` and `PairScreen` each request it for their model's owner, the outermost request
for that exact owner renders, and nested screens defer to it. A standalone screen therefore presents
its own decisions, a screen under a matching `AppShell` adds no second alert, and a different
model's presenter never suppresses this one. Removing a screen retires nothing.
Replies consume their ID before checking current-source admission and invoking the host.
Replacement, cancellation and terminal events retire the prompt. Retirement invokes no host
action and sends no camera command. Apps can submit direct connection decisions to the same owner;
their source predicate must reject a retired route or native connection generation.

Preparation wizards still supply their own integration steps. When an established session has no
first frame and the app owns progress, render `PairCameraPage` / `MonitorPairCameraPage` from values
and actions without starting `PairScreen` discovery. A shared connection attempt retains its own
card or pair-page progress until picture readiness; it needs no additional preparing page.

The station-network wizard (`StationNetworkSetupView` on iOS, `StationNetworkSetup` on Android)
takes `lockedNetwork: StationNetwork? = nil` on both platforms. When set, it shows only the
read-only "Shared Wi-Fi" page: the network name, "Cameras are using this network. Remove them
before changing it.", and a Done action that completes the wizard (`complete`, required on both
platforms, so Done never cancels through `close`). No scan starts. Its accessibility identifier comes from the wizard
context (`StationNetworkSetupContext.identifier`: `multiview.networkSetup` or `addSetup`, Android's
test tag). Multiview passes it while cameras use the shared network.

## Shell: root, monitor lifetime and common controls (SHELL-03)

`ShellModel` is the app's root state over `CamerasModel`: the route (`cameras`, `pair`,
`monitor`), an optional cover (`settings`, `media`), the operator's pairing request and the camera
on the monitor. It takes over `CamerasModel.onConnected`: each successful connect presents its
`ConnectedCamera` and this shell owns its session.

- `present(camera)` shows a session this shell owns; `borrow(camera, release:)` shows one another
  owner lends (a multicam member). A newer camera replaces the monitor: the old owned session
  closes as `.replaced`; a borrowed one is handed back with its `release`.
- `close()` leaves the monitor once: presentation and editors retire, an owned session closes
  (`.requested`, never a camera command, so a recording keeps going), a borrowed one is
  returned (never closed). Discovery resumes through `CamerasModel.sessionEnded()`.
- The session reporting `.disconnected` by itself leaves the monitor without a second close.
  `.recovering` keeps it: transport recovery is the integration's, and the last reported values
  stay shown.
- Covers never disconnect. A connect starts uncovered.
- Presenting the monitor's current session again is idempotent: it preserves the host, cover,
  editors and ownership, including a borrowed session. A delayed connect callback cannot close it.
- `setSceneActive(_:)` takes every OS signal (scene phase, app notifications, Android lifecycle)
  and calls `onSceneActivity` once per change.

`MonitorControlModel` (`shell.control`) holds the one snapshot subscription of the monitor's
session and the operator's common controls: `shown(key)` (a pending target over the report,
never written into the snapshot), `set(value, label:)` (coalesced per setting for 120 ms, latest
wins, then one `CameraCommand` against the snapshot of that moment), `record(start:)` (an
explicit start or stop resolved from a fresh report; unknown sends nothing), `edit(key)` /
`isCurrent` / `commit` (an editor is obsolete once the session, control epoch, authority or the
setting's domain changes) and `isRecording` (`nil` while unknown, never idle). `unbind()` retires
everything in flight: a late receipt, snapshot or record outcome never reaches the next camera.
Operator copy for outcomes is `note(for:_:)`; apps route notes, the media refresh after a stop
and, while their views still read an app status type, a projection (`onChange`).

`cancelEdit(key)` retires only that setting's pending target and captured editors. A native
gesture can take over without changing the session epoch or invalidating unrelated settings.
The old coalescing wake cannot send a younger successor early, and an already-sent command's
receipt cannot clear that successor. Camera reports remain authoritative; cancellation sends
no command and does not undo admitted camera work.

`AppShell` (SwiftUI; Compose `AppShell`) renders the root from a `ShellModel`, a `ShellBrand`
(name, nearby note), `ShellActions` (diagnostics, problem report, watch feed, multiview,
integration actions) and two slots: `monitor` (keyed by the monitor lifetime, so covers and
rotations never create a second host; `hostsMounted`/`hostsUnmounted` count them) and `page`
(cover pages over the cameras and pair pages). Until an app's monitor moves into the shell
(SHELL-03 I-2 and later), its existing native monitor is the `monitor` slot and draws the cover
pages over itself.

## Monitor composition and capture

`MonitorOperatorLiveSurface` in `OpenCineCameraControls` / `camera-controls` is the one live
monitor every app composes, on SwiftUI and Compose. It assembles the picture canvas, status and
telemetry, system rail, assists and palette, inspector, capture strip, header gestures and capture
popup, and owns the policies a caller used to pass as flags: record confirmation, connect-tap
arming, the interface lock and a borrowed multicam member. Display modes, chrome and the lock come
from `MonitorOperatorSessionModel`. The composition behind it is internal.

The interface lock also holds the screen rotation (`MonitorRotationHold`, twins): the orientation
the lock engaged in, upside-down landscape included, stays until unlock or until the surface
leaves. Android needs nothing from the app (`MonitorRotationLockEffect` requests
`SCREEN_ORIENTATION_LOCKED` and restores the previous request). iOS needs the app delegate: it
owns one `MonitorRotationLock`, answers `application(_:supportedInterfaceOrientationsFor:)` with
its `supportedOrientations` and passes it to the root view with `.monitorRotationLock(_:)`.
Without that the lock still works and the screen keeps turning.

Entries:

| Entry | Source adapter |
| --- | --- |
| `MonitorOperatorLiveSurface(host:control:session:layout:source:...)` | A typed source value (identity, available sections, picture, status, battery, capture, record, exposure, level, audio, notes) and bounded native slots |
| Vocabulary convenience init (Swift) / `cameraStatusLiveSource` (Kotlin) | Hosts on the `CameraStatus` vocabulary |
| `MonitorOperatorScene` | Core shell and providers, including both generated future-app templates |

A new app supplies its capabilities, observations and actions as that source. Native picture,
focus, motion and control content have bounded typed slots. Status, rails, palette, inspector and
popup chrome stay in the common surface. Unknown values stay absent. Sources:
[Swift owner](../../Sources/OpenCineCameraControls/LiveChrome/MonitorOperatorLiveSurface.swift) and
[Compose owner](../../Android/camera-controls/src/main/kotlin/com/opencapture/opencine/cameracontrols/MonitorOperatorLiveSurface.kt).
On Compose the public `MonitorOperatorLiveBody` remains only as a compatibility entry until the
last caller moves to the surface.

`MonitorScreen` fixes the stable picture/assist host positions and the bounded status, power,
capture and system slots from `FieldMonitorLayout` (Compose `MonitorFieldLayout`). Its
`MonitorScreenPresentation` carries operator visibility, lock, coverage and popup state rather
than camera telemetry. Native tools, detail panels, cover pages and recovery content have fixed
slots; they cannot replace the picture host. Covers sit above panels and controls. A capture
panel raises the system layer so Record and DISP keep receiving their actual gestures.
Transient panels may retain dimmed chrome underneath while blocking its input and accessibility.

Swift uses `MonitorCanvas` to frame the picture and assists in the source picture well. Compose
keeps the native picture slot at the full viewport because the Vulkan renderer owns a full-screen
surface; a GLES adapter can frame its own picture well. Both retain the same native hosts through
rotation and coverage. `MonitorCanvas` remains available to consumers that have not migrated.

`MonitorStatusChrome` composes the portrait and landscape recording/timecode readouts and narrow
storage, format, color, mode and link slots. `control.statusPresentation(elapsedSeconds:)` projects
optional Core recording/timecode and optionally supplied camera elapsed telemetry; unknown
recording suppresses a compatibility timer's default zero. Presentation creates no timer.
`MonitorSystemControls` owns bounded lock, settings, media, capture and display positions. Its
visibility policy keeps Lock when locked, capture/settings while recording, and hides media for
a borrowed session. Native return and operator edit decorations stay in the control builders.

The lower [AppKit capture inputs](../../Sources/OpenCineAppKit/MonitorOperatorCaptureInputs.swift)
([Compose](../../Android/appkit/src/main/kotlin/com/opencapture/opencine/appkit/MonitorOperatorCaptureInputs.kt))
carry reported readouts, optional common fields, actual panel metadata and typed native quick
actions. `MonitorOperatorCaptureState` gives the strip, header and popup the same measured
anchors, pointer ownership and preview lifetime. The vocabulary adapter retains its real native
snapshot and release path; descriptor sources use `Never` / `Nothing` for native quick identity.
Source identity and current-source callbacks retain camera, epoch, monitor and picture ownership.
Battery, charging, recording and link observations remain optional when unknown.

Opening a valid read-only field inspects its report under the current source and presentation
admission. Quick edits and panel writes separately require actual command admission and a current
captured editor or native identity. Native panel slots return controls-only content with the
actual title, subtitle and panel kind; the common popup owns header, placement, dismissal,
material and reveal. Native content consumes the common command-enabled environment, retaining
its existing option lists, locks and write callbacks.

Capture panels render label and retained-field drums through the existing
`LadderSheet` on both platforms. `LadderSheetHost` carries the panel's selection,
exact captured choices and preview position; observations never invoke a write.
The original panel retains its tabs, refresh, delayed-send and cancellation
owners, and passes typed commit callbacks through the shared renderer. Unknown
values stay unknown and empty captured detents stay empty. Existing standalone
ladder clients retain their tab activation and selection defaults.

Movie-format panels use the common `CaptureFormatPicker`,
`CaptureFormatPickerState`, `CaptureFormatChoice` and `CaptureFormatGroup` in
`OpenCineCameraControls` / `camera-controls`. Pocket's existing
[`CaptureControlSheets`][grouped-format-1] and
[`LiveControlSheets`][grouped-format-2] project their advertised `VideoFormat`
inventory through `CaptureVideoFormatChoices`. A reported current-only pair
remains visible but uneditable. Nikon's app `LadderPicker` adapters instead
supply complete original tokens and integration-owned
[`NikonRecordingFormatPresentation`][grouped-format-3] ([Compose-side
projection][grouped-format-4]) facts. Both use the same grouped controls; codec
stays separate and the shared picker constructs no new camera tuple or
image-area command.

Hosts provide `current`, `enabled`, `sourceIdentity`, `isCurrent` and
`onSelect`, and retain native option validation, command dispatch, refusal and
reported readback. The optional `followsReadback` keeps existing pinned-format
behavior; source or inventory changes reseat local presentation. Grouping never
supplies missing capability facts or grants control authority. Mirrored
[`CaptureFormatPickerTests`][grouped-format-5] ([Kotlin][grouped-format-6])
cover sparse tuples, separate image area/aspect, inert current-only values and
ambiguous-rate refusal. Source adoption and automated checks are separate from
physical format write/readback and restoration qualification; see [the tester
guide][grouped-format-7].

[grouped-format-1]: ../../Sources/OpenCineCameraControls/Capture/CaptureControlSheets.swift
[grouped-format-2]: ../../Android/camera-controls/src/main/kotlin/com/opencapture/opencine/cameracontrols/LiveControlSheets.kt
[grouped-format-3]: ../../Sources/OpenCineNikon/NikonRecordingFormatPresentation.swift
[grouped-format-4]: ../../Android/nikon/src/main/kotlin/com/opencapture/opencine/nikon/NikonRecordingFormatPresentation.kt
[grouped-format-5]: ../../Tests/OpenCineCameraControlsTests/CaptureFormatPickerTests.swift
[grouped-format-6]: ../../Android/camera-controls/src/test/kotlin/com/opencapture/opencine/cameracontrols/CaptureFormatPickerTest.kt
[grouped-format-7]: ../testing/TESTER-GUIDE.md

`control.captureField(key)` projects ISO, shutter, white-balance, exposure-compensation and focus descriptors into typed
`MonitorCaptureChoice` detents and an immutable editor. Missing reports have no selection, even
when the drum visually centers a legal option. `MonitorCaptureReadout` (Compose
`field.quickControl()`) and `MonitorCaptureDrum` preserve that editor through hold/drag/release and
persistent panels. `commit` checks readiness, writable access, availability, authority, domain,
epoch and binding again after the coalescing window. No queued stale editor writes to a replacement
camera. White-balance Kelvin ranges use the declared step, or 100 K for a continuous domain,
with bounded allocation; other setting ranges are not guessed.

`MonitorCaptureButton` owns common video confirmation and recording actions; only photo capture
and the integration's shooting-mode editor are slots. Optional `recordEditor`/`commitRecord`
authorize the state actually shown by a confirmation. An epoch, authority, mode, binding or
recording change retires that approval. Existing explicit `record(start:)` preserves idempotent
targets; `recordAndWait(start:)` shares its admission/pending gate and returns the actual terminal
receipt only while the binding remains current.

`SingleSharedMonitorCompositionContractTests`
([Swift](../../Tests/OpenCineCameraControlsTests/SingleSharedMonitorCompositionContractTests.swift),
[Compose](../../Android/camera-controls/src/test/kotlin/com/opencapture/opencine/cameracontrols/SingleSharedMonitorCompositionContractTest.kt))
guards delegation from all three entries, the generated templates and unique common region
ownership. Mirrored `SharedMonitorControlContractTests` / `SharedMonitorControlContractTest`
and `SharedMonitorGeometryContractTests` / `SharedMonitorGeometryContractTest` cover unknown
facts, read-only inspection, stale source/epoch rejection and common popup geometry.
Hosted [header ownership](../../Tests/OpenCineAppKitTests/MonitorCaptureHeaderOwnershipTests.swift)
and [record admission](../../Tests/OpenCineCameraControlsTests/CanonicalMonitorRecordAdmissionTests.swift)
tests enter the real shared views through public native accessibility actions in SIMULATED
fixtures. Consumer pin adoption and physical UI behavior require separate consumer verification.

## Operator preferences

`MonitorOperatorPreferences` stores common awake, HDR display, record confirmation, haptic
and original-cache choices. The app supplies its existing UserDefaults domain or Android
SharedPreferences file and keys. Reads do not write missing defaults or rewrite the optional
legacy awake key; explicit false survives reload, and a current awake value wins over legacy.
Apps with an existing structured preferences document can bind its values directly to the
shared settings views instead of changing that document's storage format.

On Android, the deployed `OperatorSetupScreen`, configured `MonitorOperatorSettingsScreen` and
Scene's session settings overload each build one `MonitorOperatorSettingsConfiguration` and
delegate to
[`MonitorOperatorSettingsBody`](../../Android/camera-controls/src/main/kotlin/com/opencapture/opencine/cameracontrols/MonitorOperatorSettingsBody.kt).
It owns the full-cover input barrier, safe-drawing clearance, Back action, page spacing, tab
and row dispatch (one recipe per tab), and legal/LUT presentation. Typed source records carry existing preferences,
reported values, optional services and bounded native content; they do not replace the page.
SwiftUI retains its complete `MonitorOperatorSettingsScreen` and shared `MonitorSettingsPage`,
including the typed borrowed-display entry. This describes source adoption; consumer checks
and physical behavior require separate verification.

`MonitorDisplayPreferences` owns saved Live/Clean visibility maps from app-supplied keys and
storage. `MonitorDisplayMode`, `MonitorDisplayChrome` and its ordered sections keep the existing
17 JSON fields, display labels and defaults: Live shows everything; Clean initially hides the
status bar, tool bar, camera values and lock button. Reads do not rewrite data, and updating one
layout leaves the other intact. Camera capabilities and the app's typed slots still decide
whether a configured element is available.

The existing codec exception is preserved: Apple stores Codable `Data` and falls back to the
whole layout when a field is missing or malformed; Android stores a JSON string and uses the
chosen layout's fallback for each missing field. Both reject malformed documents without
writing replacements. The five mirrored `MonitorDisplayPreferencesTests` /
`MonitorDisplayPreferencesTest` scenarios verify legacy keys/order/defaults, explicit false,
independent layouts, read-only fallback and storage/key isolation.

`MonitorToolUsagePreferences` owns the existing assist-usage persistence schema. An app
supplies its domain and key; the palette keeps its existing usage lifetime and ranking.
Apple retains Codable Data and its whole-value fallback for a partial document. Android
retains JSONObject strings and defaults individual missing fields. Reads never rewrite
missing or malformed data, unknown tool IDs survive, and a failed nonfinite write leaves
the previous stored bytes intact. The mirrored preference tests cover the legacy schema,
ranking inputs, empty values, separate app/key namespaces and these codec differences.

`MonitorCommandTileOrderPreferences` stores the command dashboard tile order under the app's
storage and key, normalized on read and write (`monitorCommandTileOrder`: duplicates and retired
names drop, new tiles join at the end). Android stores comma-joined enum names; Swift stores a
JSON array of raw values, the bytes `JSONEncoder` writes for an array of the app's tile kinds.
Reads never rewrite absent or malformed data. OpenZCine keeps its existing keys
(`display.commandGrid.order.v1` on Android, `commandGridOrder.v1` on iOS), so stored orders
carry over.

## Multiview stage

One stage for every app's multicam (feature name Multiview): `MultiviewStage` (SwiftUI,
`MultiviewStageView.swift`; Compose, `MultiviewStageView.kt`) lays the slots out with
`MultiviewPresentationLayout` and draws each slot's picture (an app slot),
identity chrome, tally, battery, readouts and options, plus close, the app's network button, the
assist tools (`MultiviewTool`: LAYOUT, CAMERA, FIT, LUT, GUIDES, FALSE, AUDIO, TC), the program readouts, DISP and record on
all cameras. The native canvases that keep each slot's picture host mounted live in the shared UI
(`MultiviewStageCanvas` in MonitorUI, `MultiviewTileCanvas` in monitor-ui).

Layouts (`MultiviewStageLayout`): Center stage, Side by side (two 16:9 feeds; stacked in
portrait), 2 × 2 (one column of four in portrait), 3 × 2 and 4 × 2 (turned in portrait; 4 × 2 adds
rows past eight slots). LAYOUT opens a picker of `MultiviewStageState.layouts`: 3 × 2 needs a stage
of more than four slots and 4 × 2 more than six, so an app offers them only by raising its slot
count once that many bodies are qualified. A layout with fewer tiles than cameras on the stage is
listed but disabled, and `choose(_:occupied:)` moves a camera that would be hidden onto a shown
tile. A long press and drag (or the Move earlier and Move later accessibility actions) trades a
camera's tile with another's; the order is `MultiviewStagePreferences.order`, saved with the other
presentation values, and a tile's letter follows its position (`MultiviewStageState.letter`).
Under Center stage, trading with the main picture makes the dragged camera the main one. The
coordinator calls `reveal(occupied:)` whenever a camera joins: a layout too small grows to the
smallest grid that fits, and a camera past the shown tiles (Reconnect into a remembered slot)
trades places with the first empty one. Add camera and Reconnect's first free slot follow the
same order.

Tile tools act on every tile at once and are kept with the other presentation values. GUIDES
draws Live View's frame lines (`MonitorAspectGuideFrames`: several ratios, 2.39:1 first, and the
mask; no safe areas) on each tile's picture rect, `MultiviewPresentationLayout.picture(in:fill:)`
(16:9, inside the tile in Fit, covering it in Fill), clipped to the tile; its options are Live
View's ratio menu, and turning the last ratio off turns guides off. FALSE is one switch
(`presentation.falseColor`, `toggleFalseColor()`): the host repaints each member in false color
calibrated to that member's recording tone. AUDIO (on by default) shows a compact two-bar meter
on every tile whose `MultiviewTileReadings.audio` carries levels (`AudioLevels`, dBFS, with the
camera's held peaks), on Live View's scale. A tile's `tone` (N-Log, SDR, HLG, R3D NE) ends its
format line (`MultiviewTile.formatLine`).

Values and actions only. The app maps its cameras to `MultiviewTile` values (or uses
`MultiviewTile(entry, summary:, snapshot:)` when its cameras report only through their
`CameraSession`), owns sessions, sheets, its settings panel and the camera picker
(`MultiviewCameraPicker` rows are `MultiviewPickerRow` values with the app's refusals), and
answers `MultiviewStageActions`. Record goes through `MultiviewRecordContext`: the confirmation
holds the plan the operator saw and re-checks it before `record(plan, slot)`; the stage never
starts, stops or compensates a camera on its own, and closing calls `close` only. Copy follows
`MultiviewTally` (unknown is the dash, never a guess) and `MultiviewRecordContext.refusal`; an
app may word the confirmation question itself (`prompt`, for a plan that commands a subset).
A camera action with `closes` closes the SwiftUI options before it runs, and the options close
once their slot empties. A readout with `choices` opens them wherever it shows (the program row
and Grid's inline values); `choose` gets the choice as shown, so the app writes only a value the
camera still advertises. Qualified camera counts, routes and limits stay app parameters.

`MultiviewStageJournal` is the saved stage: `Stage` (network name, layout, focus, assigned cameras,
the camera-network cleanup ledger `pendingReset`, fit or fill, and `remembered`: the last stage's
cameras for Reconnect last cameras) and `Camera`, with `validated(tileCount:)` (the app passes its
own tile count; a stage with no network is valid only as a cleanup ledger or with remembered
cameras; remembered cameras that do not fit are dropped, not the stage),
`cleanupTargets` (replace by id, append new) and, on Android, `encode`/`decode` (org.json). The JSON
keys are the ones the apps already store (`deviceAddress` is written as `bleAddress`, Android's
identity is hex, iOS's an array of bytes), so earlier saved stages decode unchanged. Storage (Keychain,
SharedPreferences) stays in the app.

`MultiviewRepairResult.race` (Swift extension, Kotlin extension on the companion) is the
coordinator's deadline on a member link's repair (Core's `MultiviewMemberLink.repairDeadline`):
the repair's own result when it ends first, `done` after cancelling it when the deadline passes
first. It lives here because Core's Kotlin twin may not import coroutine builders.

### Multiview coordinator

`MultiviewCoordinator` (Swift `@Observable`, generic over its `MultiviewMemberLink`; Kotlin
`MultiviewCoordinator<Camera, Link>` on Compose state, main-thread confined, running its work in
the app's scope) is one stage's rules, the same in every app (lifted from OpenPocketCine's iOS
session, the reference): it drives cameras only through Core's Multiview seams and asks the app
for what only the app has through a small `MultiviewHost` (every requirement has a default, so
Plan 4's screen and tile picture can grow it without breaking an adopter).

- Lifecycle: `start` always asks for a network and starts with empty slots, takes presentation,
  cleanup and the remembered cameras from the journal and runs the 1 s monitor (keepalive, record
  freshness, sighting age, repair);
  `stop` closes every link, task and scan; `closeStage` closes the links first, then returns each
  camera to its own access point in parallel, also for a cancelled caller. Unfinished returns
  (failed, deferred, cancelled or thrown) stay in the journal for the next close; nothing gives
  them up but the operator (the app's "Close anyway" leaves them journaled). A deferred return
  shows the integration's copy, others the shared one.
- Network: an explicit source and name before any credential loads; an assigned camera locks the
  network; Connect checks a name of 1 to 32 bytes and a password of at most 63 and joins (never
  this phone's own hotspot). Network scans through a nearby camera journal their cleanup first.
- Members (`MultiviewMember`: camera, copy, control host, failure, record state, recovery budget;
  an app whose own link objects present tile state creates them and forwards): `add` admits to the
  app's budget, commissions over Bluetooth (or, without a commissioner, opens the camera where it
  was seen and keeps the proof it gives), joins, and finds the camera on the network: the known
  address first, then two passes over the subnet (`probeWidth` probes at a time, at most eight
  candidates, other members' hosts excluded by their host key, each address reserved while it is
  tried; an address another member is still checking is waited for) when the policy discovers by
  probe. A camera that just accepted the network is searched for up to 60 s instead, a pass every
  2 s until it answers. A camera already in the stage is refused, finally, also when the
  commissioner's join found it (`StationVerifyFinal`), and a link's own refusal ends the search
  after the second pass. `reconnect` tries the known camera, then sets it up again, and replaces a
  repair that is still running. `remove` ends a connect or a repair at once, sends no camera
  command and forgets the member's address except for the same camera added again. A slot has one
  connection: the next one starts when the one it replaces has closed its links.
- Network needs: `networkNotes` lists what the cameras found nearby need from the shared network
  (`MultiviewCameraPolicy.networkNote`, one line per kind of camera); the network setup shows them
  first on its checklist (`cameraNotes`). An integration gives a note only for a camera whose
  limits it knows.
- Discovery: nearby discovery runs while a slot is empty (or a camera connects) and the app is
  active, and stops while every slot is full. A scanner that reports its cameras again every pass
  names a `sightingLifetime` (Nikon: 20 s, about three passes); a found camera it has not reported
  for that long leaves the Add list, and its latest report replaces the earlier one. A scanner
  without one keeps its cameras until the scan restarts.
- Reconnect last cameras: the cameras on the stage when it last closed (or, after a crash, the
  journal's members) are `rememberedCameras`. The stage still opens empty; `lastCamerasFound`
  counts remembered cameras that discovery offers now, the policy has seen nearby (`seenNearby`:
  not only a saved setup that may be off) and that have a free slot, and `reconnectLastCameras`
  adds each through the same `add` as the Add list, into its remembered slot when free, with its
  last address first and its Auto LUT choice. Without a commissioner its proven identity is
  expected again (a different body at the address is refused, and a later Reconnect checks it).
  A camera discovery does not offer (one another device holds) is never opened.
- Recovery: each member's link judges its picture once a second; the coordinator owns when it may
  (foreground, 3 s after a return, no network scan, the app shows the picture), the 45 s
  path-loss rule, the race against the link's deadline, and a bounded rejoin (`RecoveryBudget`:
  two, restored after 30 s healthy, attempts or not) before waiting for the operator. A rejoin that
  does not find its camera uses the budget's next attempt; a duplicate or a refusal does not.
  `recovering` is the repair itself; `restoring` follows once it has run 1.5 s, and is what the
  tile shows and what closes the member's editors. `checkPicture(slot:)` runs one member's check
  now, under the same rules, for a link that just saw a fault. Repairs that
  need Bluetooth take turns behind adds, reconnects and scans (`bluetoothTurn`); the queue moves on
  when any of them ends. Kotlin seams may throw: a keepalive, probe or scan that throws is logged,
  a repair that throws fails its member, and the monitor keeps running.
- Record: the camera's record state counts only within 3 s of its last report; plans are strict
  (`RecordAll`), each outcome lands on its member, the group note summarizes;
  `MultiviewRecordConfirmation` is one command's 8 s confirmation window. `tile(_:_:)` turns the
  app's `MultiviewTileReadings` into the stage's `MultiviewTile` (tally, notes, status, options:
  the plain record confirmations stay off the tile).
- Live View and editors: Live View needs a controlled member and closes any editor first; editor
  leases name the member's session and control epoch (`openEditorLease`, `editorAdmits`).

Per-platform looks are kept on purpose: SwiftUI opens a centered options panel from the tile's
ellipsis or status pill; Compose opens a per-tile menu and shows a status card whose buttons come
from `MultiviewTileStatus.actions`. Kotlin differences: `recordingSince` is epoch milliseconds
(Swift `Date`); selection, arrangement and fill are actions (`select`, `arrange`, `setFill`)
where SwiftUI takes bindings; `record` returns at once where Swift is `async`, and the app launches
the plan in a scope that outlives the stage (Live View can replace it mid-command); the SwiftUI stage takes
a `backdrop` modifier and a `viewport`/`safeArea`, the Compose one a `modifier` and `interactive`.

### Multiview screen

`MultiviewScreen` (SwiftUI in OpenCineAppKitApple, `MultiviewScreen.swift`; Compose in appkit,
`MultiviewScreen.kt`) is the whole Multiview screen over a coordinator, lifted from
OpenPocketCine's iOS `MultiviewView`, the reference: the stage with its tools in iOS order (Layout,
Camera, Fit, LUT), tally and format, tile status and failures, Add with the camera list, the
network wizard (`StationNetworkSetupView` / `StationNetworkSetup`, locked while cameras use the
network), the camera settings popup (`MultiviewCameraSettingsPanel`), Live View, record all and per
tile, the close prompt and the cleanup error with "Close anyway", the closing progress, Back and
the foreground rules. Both screens start the stage when they appear
(`MultiviewCoordinator.screenAppeared(startsSession:)`; `startsSession: false` is a review fixture
that neither starts the stage nor passes the foreground to it), so an app presents the screen over
a coordinator it has not started; a stage the app already started stays as it is.
`MultiviewStageContent` (Compose only) is the stage alone, for an app or a test that draws its own
overlays.

The app's half is `MultiviewScreenHost`, which refines `MultiviewHost` with the views only the
app has: each member's picture (Fit or Fill), the settings popup's live preview and controls, and
the borrowed Live View. SwiftUI adds the stage backdrop and the wizard's brand and services;
Compose's host composes the wizard itself (`NetworkSetup`) through the shared
`MultiviewNetworkSetup`, because Android's Wi-Fi name permission, saved networks and network
path binding are the app's. `MultiviewHost` grew without breaking an adopter (every new
requirement has a default): `readings(slot)` (the tile's `MultiviewTileReadings`; the stage
falls back to the camera's name), `editsCameraSettings`, `appliesAutoLUT`, `lutChanged(slot)`,
`openCameraSettings(slot)`, `cameraSettings(slot)` (the open editor as
`MultiviewCameraSettingsState`: categories, recording, note) and `admitsControls(slot)` (what only
the app knows before a settings change; `controlsAvailable` asks it). The popup opens the editor
again only when the selected camera's controls become available while `cameraSettings` is nil, so
the host drops its editor (and answers nil) once the member's camera or control path changes
(`memberChanged` with `.camera` or `.control`) or its own link is replaced; an editor kept past
that would show controls whose every change `editorAdmits` refuses.

Every part of the screen follows the camera and the app, never a brand:

| Capability | What it shows or hides |
|---|---|
| Commissioner present (`StationCommissioner`, `choosesNetwork`) | The network wizard before the first Add and the toolbar's Shared Wi-Fi button (the locked page while cameras use the network). Without one the stage starts on this phone's network (`networkConfigured` at `start()`, no host join), never opens the wizard and shows no Shared Wi-Fi button; Compose's `MultiviewScreenHost.NetworkSetup` keeps its empty default. Also the close question and progress (`networkRestore`: "Close Multiview and return cameras to their own Wi-Fi?" and "Returning cameras to their Wi-Fi..." with one, "Close Multiview?" and "Closing Multiview..." without) and the Add list footer ("Each camera will join ..." with one; "Cameras already on ... appear here." or, with no network name, "Cameras on this phone's network appear here." without) |
| Commissioner scans networks (`scansNetworks`) | The wizard's network scan through a camera; without it the wizard's Nearby section says "This camera can't list networks" and lists saved and typed networks only |
| Commissioner `joinsExperimentally` (default true) | The experimental shared Wi-Fi path (`offersExperimentalJoin`): a failed camera's "Try experimental shared Wi-Fi" option, and a found camera without preview listed as "Try experimental shared Wi-Fi · Preview unavailable" that joins experimentally. Without it (or without a commissioner) such a camera is listed plainly and joins the normal way, if the policy lets it |
| Commissioner `asksApprovalOnCamera` (default true) | An add's first status "Connecting · approve on camera" and the footer's "Approve on the camera if asked."; otherwise "Connecting normal preview" and the footer without that sentence |
| `MultiviewCameraPolicy` | The Add list: found cameras that may join (not refused, not members) |
| Link refusal (`MultiviewLinkRefusal` on an `open` error) | The tile's failure copy after a failed Add or Reconnect: the link's own `operatorMessage` ("In use on ...", "not paired", "Another camera answered ...") instead of "Could not find this camera on the shared Wi-Fi...". A link that never refuses that way (DJI) keeps the coordinator's copy |
| Commissioner absent, on Reconnect | A proven camera is only reopened as itself: a failed reconnect does not set the camera up again without its identity (that would open whatever answers at the address). With a commissioner, Reconnect still sets it up again |
| Host `pickerGuidance` (default nil) | Setup steps under the Add list's footer, for an app whose cameras join the network from their own menus (OpenZCine: the camera-menu steps and where to pair) |
| Coordinator `networkPath` (`MultiviewNetworkPath`, default `.chosen`) | Which of the phone's networks the stage watches for readiness, the 45 s path-loss rule and the probe subnet: the chosen source (Wi-Fi without a commissioner), or under `.either` the phone's Wi-Fi when it has an address there, else the hotspot it hosts (a stage without a commissioner whose cameras share the phone's hotspot; an Android phone on Wi-Fi and hosting a hotspot at once watches Wi-Fi, so a lost hotspot is not reported as path loss). A stage saves only a named network, so a stage on this phone's own network saves none |
| Host `editsCameraSettings` | The CAMERA tool for every slot with a camera |
| Host `appliesAutoLUT` | The LUT tool and each tile's Auto LUT option |
| Host `rendersFalseColor` (default false) | The FALSE tool; `falseColorChanged()` asks the host to repaint every member |
| Host `reportsAudioLevels` (default false) | The AUDIO tool; a tile shows a meter only while its readings carry levels |
| Host `timecodeJam` (`MultiviewTimecodeJam`, default nil) | The TC tool for every slot with a camera, and its Timecode Jam panel: Rec Run or Free Run, a start preset (00:00:00:00, 01:00:00:00, 10:00:00:00, Current Time) or a manual `HH:MM:SS:FF`, each camera's readiness and outcome, and the jam (`TimecodeJam.run` over the app's targets) |
| Host `cameraSettings(slot)` categories | The popup's rail (`MultiviewSettingsCategory.offered`: focus mode and aperture where the camera has them; format, color and audio only in a video mode); recording locks mode, format and color |
| Host `admitsControls(slot)` | Whether a settings change may reach the camera now (the popup says "Controls unavailable") |
| Host `confirmsRecord` | The record confirmation |

The adopters' answers today: Pocket (DJI) has a commissioner that scans networks and joins
experimentally, and a host that edits settings and applies Auto LUT. Luna (OpenInstaCine,
`LunaMultiview.policy` and `LunaStationCommissioner`) has a commissioner that asks for approval
on the camera but neither scans networks nor joins experimentally; its iOS and Android hosts both
edit settings (under the editor lease, every write asked again), apply Auto LUT and lend Live
View as a shell-borrowed monitor, as Pocket's do. Luna is hardware-untested.

The popup's tabs show upper-cased on both platforms, as iOS draws them, and read mixed case to
accessibility ("A · Name", "Iso", "Shutter"); Compose's `MonitorDrawerTabs` takes the labels and
test tags beside the visible text. Both popups carry the same identifiers (Compose test tags):
`multiview.settings.panel`, `multiview.settings.camera.N`, each rail tab's
`MultiviewSettingsCategory.identifier`, `multiview.settings.error` and the close button's
`monitor.capture.close`; the SwiftUI camera tabs also carry Ready, Reconnecting or Unavailable as
their accessibility value, and the panel the host's optional `settingsAccessibilityValue` (none
by default). The shared toolbar order is `MultiviewTool.screen` (Kotlin `SCREEN`).

`MultiviewSettingsCategory` is a closed enum on both twins. A category added later lands on both
twins in one change; a host that maps categories through a lookup (Pocket: iOS
`CaptureSheet(rawValue:)`, Android a map) keeps compiling and shows no controls for one it lacks,
while a host with an exhaustive `switch` or `when` adds its case in the same change.

Kotlin differences: the host's composables are `Picture`, `SettingsPreview`, `SettingsControls`
(with `locked` and the drum's `maxHeight`), `LiveView` and `NetworkSetup` (default: nothing, for a
stage without a commissioner); the Shared Wi-Fi button is enabled only on a running stage (SwiftUI:
unless `startsSession` is false).

## Tests

| Swift (`Tests/OpenCineAppKitTests`) | Kotlin (`Android/appkit/src/test`) |
|---|---|
| `Migration` (upgrade, idempotence, mirror round trip with the old decoder, downgrade then upgrade, bad record, future version, empty) on `Fixtures/saved-cameras/body-records-v0-*.json`, both date flavors | `MigrationTest`, same method names |
| `Document.theDocumentFormatIsShared` (`Fixtures/saved-cameras/document-v1.json`, byte for byte) | `DocumentTest`, same name |
| `AppKitRules.appKitImportsNoIntegrationOrApp` | `AppKitRulesTest`, same name |
| `CamerasModelTests` (passive on cameras, active on pair, discovery stops while attempting or live, one attempt per camera, cancel, failure actions, prompts, upsert on connect, forget calls the integration, rename and forget a route) | `CamerasModelTest`, same method names |
| `CamerasMappingTests` (golden cards, nearby, pair page, route titles) | `CamerasMappingTest`, same values |
| `ReviewScreens.reviewFixturesRender` (iOS only) | not ported (Compose has no host renderer here) |
| `ShellModelTests` (routes, connect A then replace with B and deliver A late, close once, disconnect during a pending edit, close while recording sends no stop, cover and reveal keep the host and connection, link loss keeps the held picture, stale record receipt, borrow and return, scene activity once per change) | `ShellModelTest`, same method names |
| `MonitorControlModelTests` (pending over the report, coalescing, record unknown stays unknown, record from a fresh report, domain or authority change obsoletes the editor, a retired binding drops late outcomes, notes) | `MonitorControlModelTest`, same method names |
| `ReviewScreens.reviewRootAndCoverFixturesRender` (iOS only: cameras, cover, pair, monitor slot, cover over it, revealed, closed) | not ported |
| `MultiviewValuesTests` (tally copy never guesses, record refusals) | `MultiviewValuesTest`, same names |
| `MultiviewStageTests` (SIMULATED two and four cameras over `FakeIntegration` and the shared engine: admission to the app's budget, unknown until reported, one confirmed group start, removing and closing sends nothing) | `MultiviewStageTest`, same names |
| `MultiviewCoordinatorTests` (SIMULATED over Core's Multiview fakes on a manual clock: network choice and lock, journal and cleanup, deferred returns, discovery demand, status copy and control host, add by probe and by sighting, known address then two passes, a minute for a camera that joined, a reserved address is waited for, duplicate and link refusals are final, reconnect, remove during a connect, a stuck repair replaced, rejoin budget, the 1.5 s notice, network notes, healthy transport, 45 s path loss, foreground grace, Bluetooth turns, record freshness and outcomes, confirmation window, Live View, remove, tile values, host keys, a closed link and a replaced repair change nothing, the Add list, the experimental join and the approval copy follow the commissioner, the screen starts the stage and opens the wizard first, a stage without a commissioner uses this phone's network without the wizard, the wizard's scan follows the commissioner, a Remove queued before a repair's verdict, LUT toggles, stage tiles from the host's readings, controls the app admits) | `MultiviewCoordinatorTest`, same names (virtual time) |
| `MultiviewValuesTests` screen values (settings categories in iOS order from capabilities, the recording lock, close copy) | `MultiviewValuesTest`, same names |
| `MultiviewScreenTests` in `OpenCineAppKitAppleTests` (iOS simulator, hosted: Add opens the camera list; the popup shows a tab per camera with its state and opens the chosen camera's editor; the list's rows and footer, the rail in order and the unavailable note are checked where the runner has an application scene, because scroll views vend their content only there) | not ported (no Compose host renderer here; Pocket's instrumentation tests drive the Compose screen) |
| `ReliabilityReportingNetworkTests` (envelope event ID from plain and gzip headers, bounded reads, body stream copy, redirects off the DSN host, camera gate, camera path lease fenced per owner, host isolation, backoff, receipts refuse IDs that leave their directory) | `ReliabilityReportingTest`: `cameraGateBlocksEvenWithInternetAndCancelsPending`, `cameraPathLeaseIsFencedPerOwner`, `hostIsolationRejectsNonDsnHosts`, `backoffGrowsWithJitterBound`, `receiptsRefuseIdsThatLeaveTheReceiptsDirectory`; the envelope cases are Swift only |
| `SentryReliabilitySinkTests` in `OpenCineSentryAppleTests` (iOS simulator: crash capture installs on camera Wi-Fi, scrub never stamps current origin on fatal events, breadcrumb allowlist, user/request/path removal, original release after upgrade, queued origin survives the SDK scope merge, options privacy flags) | `appkit-sentry`: `SentryReliabilitySinkTest`, `ReliabilityTransportCacheFailureTest` (A6-01), `ReliabilityTransportRetryTest`, `OkHttpManualReportUploadTest`, `AdapterIsolationTest` |
| `FeedSessionSummaryStoreTests` (healthy sessions survive later sessions and an interrupted process, retention and invalid identity cannot escape the spool) | `FeedSessionSummaryStoreTest` (same cases, Kotlin names) |
| `ReliabilityReportingTests` (event levels, consent and revoke purge, DSN shape, launch origin, event ID and fingerprint, original release and origin of a queued incident, queued then confirmed receipts and dedup, open checkpoints and revoked consent never capture, session summaries as metrics, install id, environment, lifecycle exception text, feed upscaler tag) | `ReliabilityReportingTest`, mostly the same names |
| `ProblemReportingTests` (manual report kept without automatic consent, feedback schema, bounded attachment, endpoint, Retry-After, HTTP accept and retry, expiry, image normalization) | `ManualProblemReportTest`, `ManualReportImagesTest` (Kotlin's own report format) |
| `FeedIncidentStoreTests` (interrupted not crash, retention, corrupt file, journal-free redacted export, size caps) | `FeedIncidentStoreTest` |
| `DiagnosticJournalTests` (redacted lines, trim to the cap on its cadence) | Swift only (no Kotlin journal) |

Kotlin differences: JSON is org.json from android.jar (the real artifact backs the JVM tests);
`StoredString` (`SharedPreferences.stored(key)`) replaces `StoredData`
(`StoredData.userDefaults(key:)`); the store and the model are confined to one thread instead of
the main actor; the model's `State` is one `StateFlow` value and `forget` suspends; slots are
`@Composable` lambdas (Swift: closures returning `AnyView`). The shell's Kotlin models publish
one `StateFlow` `State` each (`ShellModel.state`, `MonitorControlModel.state`) on a caller scope;
Compose `AppShell` retains `pageFrame` for route framing and back handling; `MonitorCameraPage`
owns the cameras-page insets, while pairing retains its existing host content and framing.
SwiftUI accepts an optional `safeArea` callback with a window-geometry fallback. The Compose cameras page has no watch
feed entry yet (only `PairScreen` takes `ShellActions.watchFeed`).

## Assist preferences

`MonitorScopePanelStore`, audio and meter stores own persisted options and normalized panel
placement. Apps supply existing storage and keys; no store chooses a bundle or namespace.
Portable option/guide/readout values live in MonitorPresentation and Media. Native binding
helpers connect those values to SwiftUI without copying each store into an app.

Android `MonitorAssistState` owns the actual assist codec, mutations, clean pins and playback
choices. Its factory accepts encoded state, saved selections and explicit persistence callbacks.
An app's store adapters retain legacy key spellings and defaults; moving an owner does not
rename data. The app still interprets its camera's source profile and resolves catalog looks.

## Media library and cache (SHELL-03 I5a)

`MonitorMediaLibraryModel` owns one browse lifetime from the optional `CameraMediaService`,
refresh/cursor replacement, incremental catalog, offline records, filters/sort/layout, selection,
favorite overlays and thumbnail/representation operations. Nested covers and rotation retain the
model; only the outer gallery exit calls `close`. A source replacement retires callbacks before
cleanup awaits. Every page, operation and delayed completion checks its captured lifetime, so an
old result cannot publish or clear successor state. Kotlin publishes one immutable `StateFlow`
value on the supplied owner dispatcher, with a child supervisor for handled optional refusals.

Large cards (budgets in `MonitorMediaLibraryPerformanceTests`, `MonitorOperatorCatalogPerformanceTests`;
3200 records, 2026-10-25 Z field stalls): Swift observation is split into groups (records, status,
cache, progress, deletion, presentation, selection), so a transfer tick never invalidates a view
that reads only records, filters or selection. `displayedRecords`, `libraryRecords` and
`records(in:)` are derived once per change of their inputs, and `record(_:)` is a dictionary
lookup. `recordsRevision` changes only with the records, for host projections. A committed
thumbnail or transfer rescans only its record, a listing page only its new and amended rows; a
full rescan runs at begin, local removal, clear and `refreshLocalCache`. The default catalog
persistence is `.everyPages(8)` plus the final checkpoint (`.eachDelta` remains). The shared
catalog builds a `MonitorMediaItem` only for realized cells, inside the cell's own view, and the
selection tray reads only permissions.

Offline, the shared catalog lists only clips playable from this phone's cache (the last card
listing stays hidden, as OpenZCine MEDIA-22 specifies) and its hint line says so: "Camera
disconnected. Showing clips cached on this phone." An empty gallery's heading names its state
(listing, filtered, disconnected, nothing cached) and reads "No clips yet" only when a connected
camera listed nothing for the tab (`MonitorMediaGalleryCopy.emptyTitle`, Kotlin
`MediaLibraryCopy.emptyTitle`).

The grid is staggered (masonry): each card goes, in the displayed order, into the column that is
shortest so far (the leftmost on a tie), so a column stacks its cards with no row gaps. A card is
as tall as its picture at the column width plus its caption, and the picture's shape comes from
metadata before any thumbnail loads (`aspectRatio` on the operator catalog screen, by default the
listed `pixelSize`, which carries no EXIF orientation; OpenZCine supplies a shape turned by each
still's learned orientation), so loading thumbnails
never moves a card. SwiftUI places with `MonitorMediaMasonry` into one lazy stack per column;
Compose uses `LazyVerticalStaggeredGrid` (`MonitorCatalogGrid`), which places the same way. Drag
selection hit-tests the cards' real frames and sweeps the displayed order. The list view stays a
list.

`MediaCatalog` applies content-qualified opaque identities from the source. A proxy can remove a
master in a later delta, two volumes can carry the same filename, and an old removal at a recycled
location cannot erase new content. Unknown volume updates preserve the previous fact; a known
empty list remains distinct. The source owns routing and raw catalog interpretation.

`MonitorMediaCache` performs catalog IO, cache eligibility and root retirement. The app supplies
its exact root, codec, favorite storage/keys and size policy. The codec captures immutable typed
preservation records under the producing browse binding before encoding/IO can suspend; the
shared owner never parses an opaque ID or reads the source's unrestricted latest catalog. Loading
performs no save or migration. Favorite overlays stay in the supplied preference domain.

Keep one `MonitorMediaCacheStorage` across session/model replacements. Canonical filesystem roots
share a writer-generation registry even if URL directory hints differ. Each transfer has its own
staging path and destination lease. Clear invalidates writers and retires the directory before
yielding, preserves the supplied metadata files and deletes only captured retired trees. An old
writer/finally cannot recreate the live root, commit over B or erase B's progress. Filesystem IO
uses Foundation on Swift and JVM `java.io` on Kotlin, with no native-runtime dependency.

Bulk writes and stream close hold only the individual writer's IO lock, outside
the namespace arbitration lock. Retirement invalidates a writer and unlinks only
its registered staging path before closing outside namespace arbitration. A held
write therefore cannot stall Main retirement or successor writes. Catalog and
atomic directory publication still use namespace arbitration; this is not a claim
that all filesystem operations are nonblocking.

`MonitorMediaOriginalEligibility` keeps the platform's explicit existing policy (minimum fraction
or exact size) separate from native stream completion. Thumbnail/original/proxy paths come from
the codec, never from the opaque source identity. Source-only look resolution and OS player and
delivery presentation remain typed app consumers until their later adoption slices.

Mirrored tests: `MonitorMediaLibraryModelTests`/`MonitorMediaLibraryModelTest`,
`MonitorMediaCacheTests`/`MonitorMediaCacheTest` and
`MonitorMediaPreferencesTests`/`MonitorMediaPreferencesTest`; portable delta fixtures are
`MediaCatalogTests`/`MediaCatalogTest`. Actual app gallery adoption is a separate consumer gate. The exercised Luna adopter supplies its
legacy codec and preference namespace to this owner, then consumes its state directly on both
platforms. Native thumbnail/transfer services are optional: absent operations stay unavailable.
Favorites save through the exact catalog codec as well as their supplied preference overlay so
an unfavorited stored row cannot reappear as starred after reload. Catalog removals retire only
operations for those removed identities; late writes and receipts cannot complete a recycled
asset or clear a successor's progress.

## Borrowed video playback (SHELL-03 I5b-1)

`MonitorMediaPlaybackModel<Payload, Look>` owns the actual candidate/load/cache workflow,
playlist and item revision, readiness/error/time/end state, transport intent, optional native
playing observation, mute/loop/conform and scrub transactions. It calls the existing library's
representation operation or owns a root-leased fallback byte sink itself. The app supplies
immutable cached/source candidate facts and a typed look resolver, not the mutable workflow.
Known source choices, metadata-before-native versus metadata-after-readiness timing, and
native-failure retry policy remain explicit platform inputs. Media's
`MonitorConformPreview` contains the exercised pure preview math; native track probing stays
in the player port. Export is separate.

Playback borrows an already-open library and captures its read-only `lifetimeToken`. This is
the library's existing lifetime, including offline bind/close/reopen. Covers, rotation and
rehost do not change it. Before native actions/events and after every suspension or observable
state publication, the playback owner checks both library and item authority. Swift commits its
private snapshot before notifying per-field Observation readers; Kotlin publishes its full
StateFlow value before callbacks. A synchronous active, ready or transport observer can replace
the item without an outgoing write or task handle erasing the successor. Item replacement
retires load/look/seek work before new source preparation. Look resolution has a separate
request revision, so a second probe for the same item also rejects the earlier result. Only
accepted immutable look facts may be projected back into app source/rendering adapters.

`MonitorPlaybackPort` is a Media native boundary: Apple implements its real AVPlayer graph;
the Android app wraps its existing Media3 dependency. Revision zero claims a composed native
owner, later revisions retire only its own item, and close is owner-qualified. An outgoing
player can neither clear a successor's graph/callbacks nor close gallery browse. Native
playing observations remain distinct from operator intent; unknown remains nil.

Scrub captures source authority, a unique pointer-edit identity and its prior transport state.
A canceled edit cannot update, finish or cancel a newer edit on the same item. The actual
native rail and frame gesture callers hold that item-and-edit token through completion.
Intermediate seek pacing uses
an injected monotonic clock (75 ms), with native tolerance supplied separately from the exact
final seek. A refused final native seek cannot resume transport. Replacement, scene loss and
covers refuse obsolete completion/resume work. Scene
and cover transitions preserve the player/native host instead of constructing a second graph.
Relative skip-button seeks preserve native transport without inventing a resume from intent.
If a native pause callback replaces the item while scrub begins, that edit cannot adopt the
successor's token or scrub state.
The Swift/Kotlin `MonitorMediaPlaybackModelTests`/`MonitorMediaPlaybackModelTest` scenarios
exercise late native readiness/events/seeks, same-item and replacement look races, offline
library retirement, synchronous observer/native replacement and manual-clock pointer pacing.
Native and
actual consumer adoption gates remain separate from portable fake-port evidence.

## Delivery lifetime

`MonitorDeliveryModel` owns one delivery operation, its progress, cancellation, toast timers
and share presentation lease. The app supplies immutable progress and completion facts and
retains export, download, Photos, network admission and OS presentation policy. Swift uses
MainActor and Observation; Kotlin uses the supplied owner dispatcher and a child supervisor.
Close the Kotlin model before cancelling the supplied scope when its host is disposed.

Replacement retires authority before cancelling outgoing work. Late progress and completion
cannot replace a successor; a late share result releases only its supplied staging resource.
State is committed before observation and callbacks, so a callback can start another operation.
Completion callbacks may return the toast resulting from an admitted platform side effect.
The model checks authority again before publishing a share or toast.

A sheet binding captures its share ID. `clearSharePresentation(id:)` releases that matching
lease; `completeSharePresentation(id:)` acknowledges the matching producing run once, whether
binding dismissal or the OS callback arrived first. A newer run retires that acknowledgement.
The app resumes its player only after an accepted acknowledgement. The supplied release callback
never infers a cleanup path from an original or cached URL.

Mirrored `MonitorDeliveryModelTests` and `MonitorDeliveryModelTest` use manual gates and timers.
Native adapter and physical presentation checks remain separate consumer verification.

### One delivery owner per app (iOS)

Every app composes the same owners and keeps only its camera adapter, brand and namespaces:

- `MonitorDeliveryCoordinator` (`OpenCineAppKitApple`) is the app-scoped run: one
  `MonitorDeliveryModel` over `MonitorDeliveryBatchProgress`, the batch policy, per-item Photos
  with access asked before caching, upload history (skip unless re-upload), metadata text with the
  share, and `cameraTransferReleased()` for a playback barrier that waits only while a run caches
  from the camera (it never cancels a run). The app supplies a `MonitorDeliverySource` (originals,
  still, export into the store, filename, metadata) and, for a remote, a `MonitorDeliveryRemoteRun`.
- `MonitorDeliveryExportStore` (`OpenCineMedia`, one `.shared` instance under Caches) owns export
  output: a directory per export so the camera's filename never overwrites another export, share
  leases, pruning at launch and by Settings' clear, and the bytes Settings counts
  (`MonitorDeliveryCoordinator.cacheSource`). Exports are transient and never in Documents.
- `View.monitorDeliverySharePresenter(_:)` is the one share sheet, installed once at the app root
  and presented from the topmost controller, above any player or photo cover.
- `MonitorOperatorDeliveryPopupHost` (`OpenCineCameraControls`) makes the preparation model once
  per selection identity; `MonitorClipDelivery` is the shared host of the log-curve camera apps.
- `MonitorInternetHop` (`OpenCineAppKit`) is the one internet hop: refused while another runs,
  tokens with transfer, a single return the app's route must still admit, and the system path
  monitor as the one probe. The native leave and rejoin stay the app's Wi-Fi joiner, through its
  `Port`; `deliveryService(route:admission:)` is the delivery's internet lease.
- `ShellModel.close(.retain)` leaves the monitor with an open cover kept, so a hop that drops the
  camera keeps the gallery page, its selection and its popup.

## Reliability reporting, incidents and problem reports (iOS)

The network policy of the apps' opt-in crash and incident reporting, without the reporting SDK
(Kotlin: `appkit/diagnostics`). `ReliabilityReportingGate` blocks uploads while a camera path is
held or the camera's IPv4 path is up; the app supplies `cameraIPv4Prefix` (nil when the camera's
network shares its prefix with home networks, so only a held path blocks) and keeps one shared
gate. A camera path is held by a lease: each connection owner calls
`ReliabilityReporting.beginCameraPath()` when a connect attempt starts and ends the lease when it
retires (operator disconnect, or the session ends for good), so the hold covers connecting,
pairing, recovery and a failure still on the camera's network. Uploads in flight are cancelled at
`begin`; they resume (spool, flush, a waiting problem report) only after the last lease ends, and a
superseded owner ending late cannot reopen its successor's hold (A6-08). The Kotlin lease is
`AutoCloseable`, so an integration that cannot see appkit (DJI's `PocketSessionHost.beginCameraPath`)
holds it as one. `ReliabilityReportingHostPolicy` and `ReliabilityReportingNetwork.decision` forward only
HTTPS to the DSN host and fail a refused request without an HTTP response, so the SDK keeps the
envelope cached. `ReliabilityReportingRedirectGuard` drops redirects off the DSN host,
`ReliabilityReportingEnvelopeID` reads the event ID from a plain or gzip envelope header with
bounded reads, and `ReliabilityReportingBackoff` spaces retries. `ReliabilityReportingReceipts`
keeps a queued or confirmed receipt per incident, and `FeedSessionSummaryStore` keeps the
per-session denominators (`FeedIncidentSessionSummary`, OpenCineMedia) in the spool with the
media JSON shape (`FeedIncidentCoding`). A receipt's file is named by its incident ID; an ID with a
path separator or `..` is refused (Kotlin likewise).

The stateful core is host-built instances, like Kotlin's: the app's one holder makes a
`DiagnosticsHost` (names, release package, version, environment, support email, redaction),
`ReliabilityReportingConsent` (the stored choice), `ReliabilityReportingDSN` (the build's and the
launch environment's candidates), the gate, `FeedIncidentOrigin` (the current run's test source and
build identity), `ReliabilityReporting` (consent epochs, SDK start and purge, typed incident events,
session-summary metrics, queued and confirmed receipts, idle polls and backoff), `FeedIncidentRuntime`
(the recorder, the `FeedIncidentStore` spool and the report extras) and `ProblemReporting` (the
operator's one-off report and its `ProblemReportImage`s), plus `DiagnosticJournal` (the redacted,
capped journal the shared report reads). `ReliabilityReportingPrivacy` holds the
rules for what may leave the phone: allow-listed tags, extras, contexts and metrics, each value
through `value` (a closed vocabulary such as `trigger` or `feedUpscaler` reads `other` for anything
else, a build value with a fixed shape reads `unknown`, the rest is clipped and redacted, because
redaction alone keeps bare SSIDs and camera names); `DiagnosticsHost.redact` is the host's redaction, and the
neutral `PrivacyRedactor.redact` keeps no SSID readable. An integration that keeps its camera
access points readable supplies the predicate (DJI: `DJICameraNetwork.redact`, Kotlin
`DjiCameraNetwork`); Luna and Nikon apps use the neutral one (A6-10). Nothing here links the SDK.

The SDK side is the optional reporting adapter, the one OpenCine code with a third-party
dependency: the Swift package `Packages/OpenCineSentryApple` (product `OpenCineSentryApple`,
sentry-cocoa; a separate package so resolving OpenCine never fetches the SDK) and Android
`:appkit-sentry` (sentry-android and OkHttp). `SentryReliabilitySink` implements `ReliabilityReportingSink` (options, start, close,
flush, breadcrumbs, tags, capture of a `ReliabilityEvent`) and applies the privacy rules to the
SDK's own events and breadcrumbs; on Android it also owns the gated, durable OkHttp transport and
`OkHttpManualReportUpload`, and its manifest disables auto-init and binds `io.sentry.proguard-uuid`
to the app's `sentryProguardUuid` placeholder. The iOS app builds the sink with its host, consent
and its one-line `ReliabilityReportingURLProtocol` subclass that names its forwarder; Kotlin apps
pass `::SentryReliabilitySink`. Debug builds get the verification harness over the SDK with
`ReliabilityReportingVerification(sentry:isActive:)`. Apps never import the SDK. Release tooling
for every app (DSN xcconfig and archive check, Android DSN requirement, pinned sentry-cli install,
dSYM, R8 mapping and native symbol upload, source revision stamp and build identity) is in
`scripts/sentry/`; `scripts/sentry/sentry-test.sh` runs its checks. Each app keeps its project
slug, its Android modules and `tools/build-identity.json` (the inputs its build compiles).

`ProblemReportSheet` is the operator's report form over `ProblemReporting` (message, optional
technical details, photos or screenshots, reply email, and the pending report's ID, status and
removal) and `ReliabilityConsentSheet` the first-launch ask for automatic reports. The app supplies
its product name, support email, accent, technical details and privacy page; a missing `onAccent`
keeps the system's text on the accent button.

## Watcher browse composition

Camera controls supplies `WatcherBrowse` and `WatcherBrowseHost` on SwiftUI and
Compose. The host projects its current discovery identities, optional camera
names, join phase, browse and passcode errors, and its existing find, join,
passcode and leave actions. The view owns only presentation and the draft code.
Network guidance and the empty-state message are caller values with the existing
Swift defaults retained. A host without a separate passcode error uses the
original prompt. No relay transport, credential store or renderer is created by
the screen.

Pocket and Insta already compose this shared Swift view over
`WatcherRelayViewer`. The deployed monitor relay can supply the same typed host
while keeping its own wire and storage adapters. An unknown camera name stays
optional. Shell `watchFeed` and extra-nearby actions can open this page without
replacing an integration's first-pair or connecting funnel.
