# OpenCineUI

The shared OpenCine UI 2.0 design system: presentation policy and native monitor
screens used by the OpenCapture camera apps (OpenPocketCine, OpenInstaCine, OpenZCine).

## Products

| Product | What | Platforms |
| --- | --- | --- |
| `MonitorPresentation` | Foundation layout, capability gates and display values over portable Media types. No camera I/O. | iOS, macOS, watchOS |
| `MonitorUI` | SwiftUI pages, controls, inspectors, canvas, media catalog; bundled Sora fonts and Lucide/assist icons. Values and actions are injected. | iOS (compiles empty elsewhere) |

The Compose implementation of the same design lives under `Android/` (`monitor-ui`).

Module names are the donor's (`MonitorPresentation`, `MonitorUI`) so the first adoption is a
dependency swap, not an import rename.

## Provenance

Extracted from OpenPocketCine `origin/main`
`27b15028e86d93798c802ddb56c7c474a30bb4c7` (`Sources/MonitorPresentation`,
`Sources/MonitorUI`, `Tests/MonitorPresentationTests`, `scripts/vendor-lucide-icons.py`).
The only source change is `MonitorTheme`, taken from OpenInstaCine
`35b6f33b20cbd791a4c24b6380046f180f1ee454`: it adds a settable `accentRGB` and `onAccent`.
The default `accentRGB` is `0x00A3E6`, the accent OpenPocketCine iOS shipped, so an app that
never sets it renders as before.

## Using it

Candidate (local) dependency, with OpenCine checked out next to the app repository:

```yaml
# XcodeGen project.yml in <app>/ios/
packages:
  OpenCine:
    path: ../../OpenCine
```

```swift
// Package.swift
.package(path: "../OpenCine")   // products MonitorUI, MonitorPresentation
```

Once a remote exists, switch to `url:` plus an exact version (or `from:`) and commit the
app's `Package.resolved`.

Brand theme: assign the accent once at launch, before any view is built.

```swift
MonitorTheme.accentRGB = 0xFFCF00  // e.g. OpenInstaCine yellow
MonitorTheme.prepareResources()    // optional: register fonts early
```

`CamerasPage(nearbyNote:)` sets the caption beside NEARBY (default `announcing over
Bluetooth`; OpenZCine passes `on this network`). `PairCameraPage { extra }` places app content in
the pane under the error and above the devices, like Compose's `extra` (the shared app shell fills
it from its integration slots, [appkit](../appkit/README.md)). Android's brand inputs are
`MonitorPalette.accent` and the transitional `MonitorIosParity.enabled`
(see [Android/monitor-ui/README.md](../../Android/monitor-ui/README.md)).

`CamerasPage` and Compose `MonitorCameraPage` own their platform's Your Cameras frame.
The Android page applies safe-drawing and landscape cutout clearance plus the Pocket page
spacing itself. Deployed app shells and generated Scenes use that same renderer; native
pairing content and route lifetime remain bounded host inputs.

Resources load through `Bundle.module`; consumers copy no fonts or icons and add no
`Info.plist` font entries.

App views share the 44 pt hit-target helpers (`.buttonStyle(.monitorTapTarget)`,
`minTapTarget`) and the solid page surface (`liquidGlass(in:)`, `glassCapsule`, `glassCircle`;
floating monitor chrome uses `monitorGlass`). Corner radius is `MonitorTheme.radius`, the page
backdrop `MonitorTheme.background`. SwiftUI only: Compose uses its own minimum touch target.
Text uses `MonitorTheme.font(size, weight:)` directly.

Live chrome geometry is shared as well. `MonitorPresentation` holds the layout policy
(`MonitorEdgeInsets`, `MonitorDeviceOrientation`, `MonitorHorizontalLayoutDirection`,
`MonitorLayoutRegion`, `StartupSideCutoutAvoidance`, `GimbalCluster`); `MonitorUI` holds the
CGRect live layout built from `FieldMonitorLayout` (`LiveMonitorLayout.fieldMonitor`,
`LivePopupPlacement`, `LiveChromeMetrics`, `InterfaceOrientationObserver`, `liveModuleFrame`
and the `interfaceLocked` environment value). The Compose twin is `MonitorLiveLayout.kt`.

Live app composition uses `MonitorOperatorLiveSurface` in `OpenCineCameraControls` /
`camera-controls`, fed by a typed source, the vocabulary adapter or the generated-app Scene. One
owner places the canvas, status, system rail, palette, inspector and capture popup.
The tool and reference inspectors open at the leading edge on both platforms, away from the system
rail. In portrait the record row stays above them, so their options end where it starts.
The lower UI primitives continue to take values and actions; app-specific native content enters
bounded typed slots. See [monitor composition and capture](../appkit/README.md#monitor-composition-and-capture)
for adapter boundaries, capture ownership and regression guards.

Every camera's control popup (ISO, shutter, white balance, focus and the other drum controls)
is the one common drawer, `MonitorCapturePanel`, placed by the live surface. Inside it,
`CaptureSheetPanel` (status-reporting cameras) and `LadderSheet` (cameras that advertise label
ladders, such as Nikon) draw the same parts: the typed `MonitorCaptureDrum` or the label
`MonitorValueDrum`, the one `ModeBar` tab strip (tabs carry `monitor.capture.tab.<index>`),
and `MonitorCaptureToggle` / `MonitorCaptureStepper` rows. Neither draws its own glass, header
or close control. Camera differences (lock banners, Kelvin and bit-depth step buttons, a
two-axis tint pad) arrive as typed tab values: the ladder presentation types live in
`OpenCineCameraVocabulary` (`CaptureLadderSheet.swift`), and `NikonCapturePopupState`
(`OpenCineNikon`) builds them from session values, so an app adapter only reads its session
and routes writes. The shared `CapturePopupUITests`
(`OpenCineAppUITesting`) opens each popup in both orientations in every app.

Grouped movie-format controls live in `OpenCineCameraControls` /
`camera-controls`, above the lower UI primitives. [`CaptureFormatPicker` and
`CaptureFormatPickerState`][grouped-format-1] ([Compose][grouped-format-2])
consume exact `CaptureFormatChoice` values and optional `CaptureFormatGroup`
facts supplied by the host's capability inventory. Image area, such as FX/DX, is
separate from recording aspect. Area, aspect and resolution groups filter the
eligible frame-rate drum; sparse inventories never become all possible
combinations. Changing a group retains the selected rate when an editable tuple
allows it, otherwise choosing the first supplied editable tuple. Unknown
grouping facts stay absent; their exact choices remain visible in the
unclassified bucket.

A drum label shared by multiple distinct values in the current bucket is
ambiguous and submits nothing. Empty, disabled, read-only and removed choices
likewise submit nothing. Codec remains its separate existing control. The picker
owns presentation and local selection, not wire encoding, write authority or
camera readback. See [capture composition][grouped-format-3] for actual host
adapters and source admission.

[grouped-format-1]: ../../Sources/OpenCineCameraControls/Capture/CaptureFormatPicker.swift
[grouped-format-2]: ../../Android/camera-controls/src/main/kotlin/com/opencapture/opencine/cameracontrols/CaptureFormatPicker.kt
[grouped-format-3]: ../appkit/README.md#monitor-composition-and-capture

`MonitorTimecodeFormat` renders only supplied telemetry. Optional frame components
produce `HH:MM:SS:FF`; absent frames retain `HH:MM:SS`. An explicitly reported
drop-frame mode uses `HH:MM:SS;FF`. Unknown rates and modes remain unknown: the
formatter never derives frames from a timer or guesses a recording rate. The
shared clock accents the final field with either separator. Camera adapters
choose precision from their source facts, independently of recording duration.

Portrait status measures the recording, clock and format slots, keeping an 8 point/dp
clearance and using an intrinsic second row when needed. Rows contain the full native
touch targets: iOS uses 44 points; Compose reads `LocalViewConfiguration` (normally
48 dp, while the existing 52 dp tablet row stays larger). This platform sizing difference
keeps Android touch expansion inside the measured header. Typed header readouts expose
their title, optional value and presentation action as one accessible control.

The status row keeps one codec control. Portrait and landscape fold the colour readout
into it: the codec value stays visible, its tap opens the one codec and colour popup, and
a camera without a codec readout keeps its own colour control and target. Landscape speaks
both values from the combined control (`Codec and color`, `R3D NE · D-Log2`). Photography
keeps its existing stack.

The header accent follows the body's declared `MonitorHeaderAccent`: the shooting-mode
readout by default, or the codec readout for a body that has no shooting mode. The accent
stays on the declared readout only, so a header that does not show it (portrait, a narrow
landscape) stays unaccented. The profile carries the declaration; the header never tests a brand.

Phone portrait telemetry uses separate `telemetry` bounds below the safe top,
with eight points/dp of clearance and side reserves for rounded corners. The
existing `gauges` corner contract remains available to other compositions.
Storage shares a bounded row with link performance before the power readouts:
its text shrinks from 14 to 11 points/sp, then ellipsizes while accessibility
retains the full supplied value. Portrait video format/FPS and its supplied
detail form one trailing column; actionable details keep independent targets,
and a static caption retains its primary editor section. Photography, tablet
and landscape compositions retain their existing arrangement.

`MonitorFocusResetButton` owns the common circular `rotateCw` glyph and target on both
platforms. Legacy and canonical live surfaces delegate to it; apps supply visibility
and reset actions.

### Phone or tablet: the window decides

A window whose shorter side is at least 600 points/dp takes the large-screen (tablet)
layout: `FieldMonitorLayout.isLargeScreen` (Swift) and `MonitorLayoutPolicy.isLargeScreen`
(Kotlin). The device does not decide. A book-style foldable takes the tablet layout on its
open screen and the phone layout on its cover screen, and an iPad in Slide Over or a narrow
Split View takes the phone layout. The live view (`MonitorScreen`) and the multiview stage
set `EnvironmentValues.monitorLargeScreen` from their layout, so the camera values font,
the telemetry pills and the sheets opened from them follow the window. Pages with their own
geometry (playback, the media catalog, the capture popups, the scope panels) ask the rule
with their size. A view outside a monitor screen reads
`MonitorHostDevice.isLargeScreen(window:)`, which falls back to the device. Only
`MonitorRotationHold` keeps the device idiom: it reads the orientation keys Info.plist
declares per idiom. Compose reads `LocalConfiguration` window sizes throughout, and every
monitor activity declares `MonitorActivityConfigChanges.REQUIRED`, so folding or unfolding
redraws the layout without recreating the activity or dropping the camera session.

## Reference

The continuity reference saves one clean frame (live or a paused clip) and compares the live
picture against it as a blend, a split or an A/B blink. It is opt-in: an app that passes no store shows no REF
button, no playback action and no overlay, and runs no extra readback.

- Store: `MonitorReferenceStore` (`OpenCineAppKitApple` / `appkit-native`) owns the saved frame,
  `visible`, mode, side, opacity, split and blink interval. A save that finds no picture sets `failed`, which the
  shared flow shows as "Reference unavailable".
- Live: iOS hosts return a `MonitorLiveReferenceSource` from `MonitorLiveScreenHost.liveReference`;
  the live screen then turns on `MonitorLiveVideoRuntime.referenceCaptureEnabled`, which is off by
  default (without it the runtime keeps no clean buffer). Android hosts pass
  `MonitorLiveFeedHost(reference = store)` and hand the scope's `reference` to the operator
  surface; it reaches the body as a typed `MonitorOperatorBodyViews.reference`
  (`MonitorOperatorReference`) slot, not a CompositionLocal.
- Playback: iOS passes `MonitorPlaybackPageOptions(referenceStore:)` and sets
  `MonitorPlaybackFeed.referenceCaptureEnabled` before playback starts; seeks are fenced
  (`beginReferenceSeek`) only while it is on. Android saves through
  `Media3ReferenceFrames.capturePaused`, which checks admission and Media3's output receipts
  around the readback (see [native runtime](../native-runtime/README.md)).
- Entry points: a REF tray button with the `layers` glyph (identifier `monitor.assist.REF`). With
  nothing saved, a tap captures the live frame and shows it; later taps show or hide it
  (`MonitorReferenceTapAction`). A reference whose framing differs, or a tap before a picture can
  be captured, opens the Reference inspector instead, as does a failed capture and a long-press.
  Playback shows one `layers` icon chip ("Use as reference",
  `MonitorReferencePlaybackChip` / `MonitorReferencePlaybackAction`) with one confirmation
  ("Replace reference?") when a reference is already saved.

REF is not a `MonitorAssistTool`. An assist tool is a per-picture look with View Assist settings
presence and a saved on or off state; the reference is a saved frame and its comparison, owned by
the app's store. Adding a case would break exhaustive switches in every app, and its settings live
in the Reference inspector rather than in View Assist settings.

Both platforms share one behaviour:

- Copy comes from `MonitorReferenceCopy` (Swift and Kotlin twins, checked against
  `Fixtures/reference-copy.tsv`); the playback chip's words live in `MonitorPlaybackCopy`
  (`Fixtures/playback-copy.tsv`). Options read Show reference, Mode (Blend, Split, Blink),
  Reference side and Opacity, or Blink interval in Blink; the divider speaks "Reference divider"
  with a percent value.
- Blink (`MonitorReferenceBlink`) shows the reference at full opacity for one interval, then the
  live picture for one, starting on the reference. The interval runs from 0.1 to 10 seconds in
  tenths (default 1 second) and reads "1.0 s"; choosing Blink or a new interval restarts it.
- A saved frame applies only while the live display aspect matches within 1.5 percent; an unknown
  live aspect is not compatible, and the inspector says the framing differs.
- Saving from playback or from a first REF tap shows the reference; choosing a mode shows it too.
- The inspector is one card, as the other inspectors are (`MonitorInspectorCard` /
  `MonitorOptionGroup`): the saved image fitted at its display aspect, at most 100 point/dp tall
  with 6 point/dp corners, then the save action, its status and the settings. A playback chip
  that cannot save yet draws in the theme's faint tint.
- The split divider is a 3 point/dp dark line under a 1 point/dp white line with a 12 point/dp
  white dot at its middle. The overlay itself takes no touches; only the divider's 44 point/dp
  handle band does (identifier and test tag `monitor.reference.divider`): with the Reference
  inspector open, taps elsewhere close the inspector and never reach tap to focus or pinch.
  `MonitorInspector(backgroundControls:)` places the handle between the dismiss layer and the
  panel.

## Live tray switches

Besides the view assists and REF, the live tool tray carries operator switches
(`MonitorLiveSwitchTool`, Swift and Kotlin twins). None is a `MonitorAssistTool`, and each joins the
tray only where its host offers it:

- **AF** (Touch AF): tap and hold focus on the picture. Offered when the app names
  `MonitorDisplayPreferences.Keys.touchFocus`; the host passes `MonitorPictureFocusInteraction(touch:)`
  or its own gate.
- **ROT** (rotation lock, `smartphone` glyph): holds the screen's rotation for the session without
  locking any control (`MonitorOperatorSessionModel.rotationLocked`). Never stored, never on desktop.
- **TURN** (picture rotation, `rotate-cw` glyph): steps the live picture's `MonitorRotationOverride`
  through Auto, 0, 90, 180 and 270 degrees and reads the held angle. Offered when the app names
  `Keys.feedRotation`; the host draws the turn and maps focus and zoom through it (Nikon:
  `PTPLiveViewRotation.displayed(autoRotateEnabled:override:)`).

## Look libraries and inspector previews

`MonitorLUTPickerView<Looks, Palette, Footer>` accepts any `MonitorLookProvider` and
`LUTPickerLibrary` descriptors. Apps supply catalogue entries, optional filters, imports,
deletions and download actions. Embedded pickers leave comparison to the shared inspector
footer; standalone sheets include it once. Exposure is shown only when the provider's
`appliesLUTExposure` capability is true. The published `LUTPickerView` remains available.
Compose uses the existing `LutPickerLibrary` and `LUTPicker` equivalents.

`MonitorLookInspectorPreview<Looks>` shares image marks, scopes and audio rendering over
that same provider. Existing `MonitorOperatorInspectorPreview` source calls retain their
concrete type, defaults and contextual invalidation. A host with a calibrated native image
graph may borrow `MonitorInspectorRenderedPictureSource`: its source/presentation identity
scopes a cancellable task, and its main-actor read returns only the current immutable image
and geometry. The host retains native admission, calibration and stale-source rejection.
Audio remains an optional observation and uses the same shared meter.

`CustomLUTStore.category(named:)` retains existing root-level slots and creates isolated,
path-safe category stores. `importArchive` streams platform-decoded entries with default
limits of 16 MiB per cube, 512 MiB total and 512 cubes. It counts actual output bytes,
validates every cube before installation, rejects duplicate flattened names and unsafe
paths/symlinks, and atomically installs replacements. Platform adapters keep ZIP decoding
and checksum verification. Existing usable destinations survive malformed or rejected
input. Filesystem installation failures roll back earlier replacements; if recovery itself
fails, the typed error retains the backup directory. Android's existing `MonitorLutLibrary`
already owns category maps, bounded reads, validation and atomic storage; platform archive
decoders remain outside the shared UI.

## Operator settings

The optional Voice control card in Controls uses the same preferences as the monitor.
Its introduction, action help and status messages use the shared voice copy on each
platform. Start recording, Stop recording and Recall preset have separate switches.
Opening Settings pauses listening. It resumes only if Voice was armed, at least one
command is enabled and the same camera session and mode are still eligible.

Android's deployed, configured and generated-session settings entries each build one
`MonitorOperatorSettingsConfiguration` and delegate to the sole
[`MonitorOperatorSettingsBody`](../../Android/camera-controls/src/main/kotlin/com/opencapture/opencine/cameracontrols/MonitorOperatorSettingsBody.kt).
That owner supplies the cover input barrier, safe-drawing clearance, page margins, Back action,
one row recipe per tab and legal/LUT overlays. Capabilities an app lacks (sharing, motion, account,
cache, diagnostics, legal) are absent optional sections; only View Assist and Display still take a
per-entry picture source. Legal pages come from one typed `MonitorLegalDocuments` value (bundled
text or a web page per page) shown by `MonitorLegalDocumentScreen`. SwiftUI uses its existing complete
`MonitorOperatorSettingsScreen` and the same lower `MonitorSettingsPage` primitive.

`MonitorSettingsPage` owns tab navigation, selected headings, session status/disconnect and
content scrolling. `MonitorSettingsTab` has stable Link, Sharing, View Assist, Controls,
Display, Storage and System identities. The host supplies brand text, connection values,
actions and typed section composition. SwiftUI includes keyboard insets; Compose's complete
settings owner applies safe-drawing insets. Sharing content follows the actual optional source.

The optional `tabSpacing` argument defaults to 6 points/dp, preserving existing
callers. Swift applies it to both orientations; Compose applies it to portrait
tabs and keeps its already joined landscape column. A host can supply zero
for joined edges in both orientations without replacing the page owner.
Pocket uses this policy; other current consumers keep their defaults.

Common `MonitorSettings` controls own row, help, switch, reset and card presentation.
`MonitorOperatorSafetySettings` and `MonitorPanelSettings` accept values/bindings and actions;
they never locate app storage or a camera session. Common sections continue to move here as
the actual consumers migrate. Integration panels and OS actions remain host composition.

`MonitorCacheSettings` takes the host's cache scope/help, current size, clearing state and
actions. It owns no files or transfers. `MonitorAppInformationSettings` takes app identity as
content; `MonitorProjectLegalSettings` takes document/navigation callbacks. Support/report
status and diagnostic rows use `MonitorSupportSettings` and `MonitorDiagnosticSettings`;
the host retains consent storage, reporting availability, queue operations and diagnostic IO.
`MonitorSettingsNumberField` shares bounded native numeric input with a Done action; action
pills and compact display switches use the same shared settings presentation.

`MonitorGimbalSettings`, `MonitorJoystickSettings` and `MonitorControllerSettings` own the
actual motion-control cards, native stepped sliders, choices and switches. Apps supply
bindings or current values/actions, supported ranges, optional head-tracking controls,
status text and feedback policy. Storage keys, stick command cancellation and integration
curve/size mapping remain in the app. No motion setting starts a camera command by itself.

The gimbal drawer has one Motion Control entry. It opens a card with a Waypoints
tab, and a Phone tab when the host supplies a motion controller for the connected
camera. The tabs hold still while anything runs, and nothing moves until Steer, Play
path or Start is tapped. Save path captures measured positions
without changing video REC. The host supplies storage, camera
identity, live feedback and supported axes. Stop stays available during zoom.
REC confirmation stops motion, keeps a valid take for Save or Cancel,
and leaves the saved path and selected delay available for Play path.
A paired gamepad with a clickable right stick can start one armed run.
Closing the panel or losing the session disarms it.
The host can name what keeps a run from starting (`MotionRefusal`), send Follow and take a log line
per start, refusal and stop. All three have defaults, so a host that cannot tell keeps the general
message. The controller stops a run whose measured pose does not follow its targets
(`MotionFollowWatch`).

`MonitorDisplaySections` owns typed Display cards, editor admission, visibility controls and
clean-view pins, including hosts without a separate capture-layout picker. `MonitorDisplaySettings`
composes it with a supplied capture choice and ordering. Editor sections retain compact grids;
control sections retain native help rows and pins while offline. Apps supply saved values,
eligibility and reset actions. Neither component creates a capture-mode preference or a namespace.

Monitor presets (`MonitorSetupPresetsModel`, OpenCineAppKit and `:appkit`) save the monitor's
setup under a name and put it back in one tap. The Display tab shows their card first when the app
composes one (`withMonitorPresets` in SwiftUI, `monitorPresets` in Compose): Save New Preset, tap a
row to apply it, touch and hold it to save over, rename or delete it. A preset is a set of named
parts, each with its own capture and apply: the session owner's `setupParts` (view assists with
their options, guides, peaking, the LUT's arming and exposure, clean-view pins and each DISP
layout; on Android the assist state also holds the panels' sizes and places), SwiftUI's
`AssistPanelStores.setupPart` (scope, meter and key panels: options, sizes and places),
`MonitorToolUsagePreferences.setupPart` (the tool bar's order) and any app part, such as its LUT
selection. No part holds a camera value or the recording format, so applying a preset never writes
to the camera. Presets are stored as one JSON list under the app's key.

The Readouts and Layout card follows the presets on the Display tab where the app composes it
(`withInterfaceLayout(_:resetPositions:)` in SwiftUI, `interfaceLayout` and `resetPositions` in
Compose). `MonitorInterfaceLayoutModel` (OpenCineAppKit and `:appkit`) holds one Camera Values Size,
70 to 160% in 5% steps, and a switch for each `MonitorReadoutTile` the app's sources report, kept
apart for video and photo. Kelvin and tint stay inside White Balance and dual base inside ISO. The
app passes the tiles it offers and filters its own strip with `shown(_:photo:tile:)`, so the layout
counts only the tiles that show. The model is also a preset part. Reset On-Screen Tool Positions
runs the app's reset: `AssistPanelStores.resetPositions()` in SwiftUI and
`MonitorAssistState.resetPanelPositions()` in Compose put every scope, meter and the false colour
key back where it starts in both orientations, keeping sizes and options.

`MonitorViewAssistSettings` owns the ordered common assist cards, reset headers and measured
column admission. Sections accept finite typed common menus or their facts/actions; unsupported
tools are omitted and unavailable sections expose no editor or reset. Apps resolve source
calibration and supply their existing saved bindings and feedback. Optional input/orientation
controls likewise receive real supported values and actions rather than creating app preferences.

`MonitorExposureMeterSettings` and `MonitorLookSettings` own the common EV Meter and LUT
cards in both implementations. The app supplies the current operator choice, its exercised
exposure-reading help, selected-look text and existing toggle/picker actions. Camera readings,
catalog selection, persistence and platform feedback stay with their current owners; presenting
either card sends no camera command.

`MonitorLinkHealthScale` renders a supplied known score using the existing common link
bands. The source still interprets delivery observations; the view never reads a transport.

`MonitorAccountSettings` renders known local configuration, connection and sign-in state
on both platforms, with optional sign-in/sign-out actions. Apps keep credentials, OAuth,
requests and service-specific copy. Missing actions stay absent.

`MonitorFeedSharingSettings` owns the actual Apple relay-host settings rows: share switch,
Wi-Fi-code action (absent when the app passes none, for cameras whose watchers must not join
the camera's network), passcode field, control requests and supplied priority choices. The app
keeps relay admission/lifetime, borrowed-camera policy, keychain writes and Wi-Fi-sheet
presentation. Android's deployed settings sources retain Coming soon content; the configured
source renders its supplied sharing values and admitted peer actions through common rows.
Generated session settings currently omit Sharing. This source distinction
does not imply relay or account availability where the host supplies none.

### Teleprompter

An app supplies one optional teleprompter model to Settings and the live monitor.
With a model, PROMPT participates in normal assist usage ranking and can be
pinned in clean view. Tapping PROMPT with an empty script opens the script sheet.
With a saved script, a tap toggles the reader and a hold opens its inspector.

The script page under **Settings → Controls → Teleprompter** uses the Settings
header and cards: the saved script with a short excerpt, then **Copied text**,
**File** and **Web link**, then **Text** and **Background**. A wide screen shows
the script and the options side by side. New text comes from the clipboard, a TXT
or Markdown file, or a direct HTTPS link. New imports are limited to 256 KiB. Preview
the candidate and choose **Use script** to replace the saved copy. Refresh also
produces a candidate. Cancelling or failing to load leaves the accepted script
available offline. The host supplies the private file, preference keys and
network action. On iOS the operator can approve an internet handoff and
the app rejoins the camera afterward. Android keeps the camera connection.
When camera Wi-Fi has no internet, links require another validated network,
such as mobile data. Explain this before download and offer the clipboard and
file rows when offline. The source label shows only the link's host.

One glass bar holds every reader control: speed steps of 5, Play, Reset and
Settings. Changing the speed never pauses the reader. A frame too narrow for the
whole bar drops the speed steps, which stay in the inspector. The text fades at
the top and bottom edges.

Standalone **Read** fills the screen. In portrait live view the reader spans
the width between the side margins wherever it can fit the playback buttons
and a line of text at the default size. While the portrait reader is open,
zoom and manual focus sit between the tools and Fit/Fill buttons where space
permits. Only the visible controls take space away from the script.
In tighter spaces and in landscape, the reader uses the largest area clear
of the camera controls, stream controls and zoom ruler. During playback,
focus and exposure buttons and stream notices leave the reader in place.
Rotation or resizing can change its bounds. Opening the zoom ruler pauses
scrolling and preserves the reading position.
Text size, speed, mirroring, backing opacity and live preview are
saved per app. Closing or covering the reader pauses playback and keeps the
current position for the next time it opens.

## Localisation

Module String Catalogs and Android string resources, the catalog sync script and the shared
language picker: [localisation.md](localisation.md).

## Import rules

- Native scope plots consume portable Media values for histogram/traffic readings, transfer
  and axis anchors. They do not subscribe to a native bus, own a decoder or locate an app model.
- `MonitorWaveformScopePlot`, the parade mode and `MonitorVectorscopeScopePlot` own trace,
  guide and graticule composition. Swift uses retained Metal vertex/texture rings with a
  Canvas fallback; Compose uses retained raster layers and HWUI image drawing. Apps bind
  source bundles and operator settings. The source provides its measured clip/table values.
- Metal scopes apply an injected display action to their actual native view and retain the
  returned `MonitorScopeDisplayOptions`. Drawing reads that per-view snapshot; it never
  reaches a native runtime or an app's mutable display switch. MetalKit and `os` are system
  frameworks used by this implementation, with no new package dependency.
- Existing trace baselines stay explicit inputs: at 100% operator brightness the Swift
  waveform/parade multiplier is 0.25; Compose waveform is 0.25 and parade is 1.0. This
  inherited platform difference is preserved until physical qualification. Both vectorscopes
  use 1.0. New empty trace products and zero intensity clear displayed scope output.
- `MonitorMovableScopePanel` owns body drag, stationary hold and corner resize. Storage
  and camera sources stay outside the view. Swift receives an immutable panel layout and
  typed move actions; Compose receives normalized center values and commits at release.
  Cancelled input clears transient movement without saving, including lock and geometry
  changes. `MonitorScopeStoredCenter` retains the existing fraction field names, with
  independent portrait and landscape storage selected by the app.
- Native resize targets preserve their existing platform sizing: Apple uses a 56 point
  target; Compose adapts its 90 dp target down to a 44 dp minimum on small panels. The
  visible corner is 14 points/dp with a 2 point/dp exterior gap and 12 point/dp bottom
  overhang. Placement fits the body between fixed controls without rewriting storage.
  Compose options anchors are expressed in dp relative to an injected canvas origin;
  Apple options anchors use the panel canvas coordinates.
- `MonitorAssistTool` owns the current 19 tool labels, configuration availability
  and glyph mapping; `MonitorAssistToolGlyph` renders the actual native artwork.
  Sources retain capability filtering, saved selection and toolbar order. Legacy
  Apple playback/magnification IDs stay in the app compatibility adapter. Existing
  default platform grouping is preserved: Apple groups desqueeze with mirror;
  Compose groups desqueeze with framing and gives mirror its own group. Stored
  identities retain their original platform spelling, including Compose DESQ and
  Apple DE-SQ; this is a presentation catalog, not a persistence migration.
- `MonitorScopeTraceMenu`, `MonitorVectorscopeMenu`, `MonitorHistogramMenu` and
  `MonitorCrushClipMenu` own the actual scope tuning rows. Hosts bind typed current
  values and provide existing selection feedback and explanatory content; the views
  read no preference namespace, sampler or camera model. Swift retains its native
  stepped slider, while Compose retains its 44 dp pill slider with horizontal input
  and parent scrolling. Color cells retain 44 point/dp targets, and fraction controls
  speak the full stop value while drawing the compact glyph. Shared settings primitives
  also serve the full operator page; inspector tuning adds no duplicate row owner.
- `MonitorNDFilterChip` displays a portable Media suggestion and operator notation,
  never a camera command. The actual histogram calculation lives in Media and
  returns absent for an empty/nonfinite measurement, separately from known zero.
  Apps inject their existing no-filter and missing-picture label content. Swift
  retains its rounded system-font capsule and accessibility detail; Compose
  retains the fitted plain panel text and existing typography. This inherited
  native drawing difference remains explicit pending physical qualification.
- `MonitorLevelOverlay` owns actual strip/bubble/caption composition and visible-feed
  placement. Apps resolve attitude freshness and picture-axis flips into an immutable
  `MonitorLevelDisplay`; the shared view owns no sampling clock. Geometry is in
  points on Swift and dp on Compose. Unavailable readings draw bare bands and an
  explicit caption, never a green zero. Existing typography/accessibility casing
  and native bubble/gauge drawing remain platform-specific donor behavior.
- `MonitorAudioMeter` is the actual stereo level/held-peak drawing on both native
  platforms. Source adapters supply dBFS readings; the view does not advance a
  decay clock or read telemetry. Orientation identities retain their stored labels.
  Swift preserves its graduated zones, fixed 10 point tracks, 10 point label reserve
  and Foundation readout rounding; Compose preserves its whole-bar zone color,
  fitted tracks, 12 dp label reserve and Kotlin rounding. These inherited drawing
  differences remain explicit pending physical qualification.
- `MonitorFalseColorReference` renders a resolved source key: typed RGB/fraction
  segments, labeled axis markers and a subtitle. Source adapters select the look,
  ceiling and scale before constructing `MonitorFalseColorReferenceValues`; the
  view never selects a protocol mode or calibration. Kotlin copies caller lists
  at construction so reusing them for a successor cannot rewrite a retained key.
  Gaps keep the donor neutral background and empty successors remove old bands.
  Swift retains its existing inspector variant and gradient gap fill; Compose
  retains its existing full key and flat gap fill. No new inspector variant is
  introduced where there was no actual donor consumer.
- `MonitorTrafficLightsMeter` consumes an immutable Media RGB reading and owns the
  goal-post columns, upper clip/lower crush lamps and center-anchored single-sided
  fill. Its display geometry and accessibility descriptions share one owner;
  sampling, compensation and source calibration stay outside the UI. Existing
  Swift width spreading and Compose native Canvas typography remain explicit
  platform behavior. Empty/neutral successors remove the previous colored bars.
- `MonitorCommandDashboard` and `MonitorCommandGrid` are the command dashboard (DISP 3) on
  both platforms, with the same names, values (`MonitorCommandTile<Kind, Request>`,
  `MonitorCommandSection`, `MonitorCommandHealth`), constants (three columns, 9 point/dp
  spacing, 44 minimum and 76 portrait row, 42/44 side cells, 12 corner radius), order math
  (`monitorCommandTileOrder`, `moveMonitorCommandTile`, in MonitorPresentation on Swift) and
  reorder rules: a long press lifts only a painted tile that has a kind, the held tile follows
  the finger inside the grid, a move is reported as (kind, slot) only when the slot changes,
  and a drop or cancel keeps taps from opening a tile for 150 ms
  (`MonitorCommandGridDrag`). Read-only and locked tiles stay reorderable. Apps supply tile
  kinds, values, requests and the trailing health chip; `MonitorCommandTileOrderPreferences`
  (appkit) stores the order under the app's key. Swift keeps the donor iOS drawing: rows cap
  at 150 points on a tablet with a 34 point value, values shrink by `minimumScaleFactor`
  instead of Compose's length steps, read-only values keep the text color (Compose mutes them),
  the health strip spans the full width above grid and side column (Compose puts it over the
  grid only) and the side column is 27 percent of the picture, at least 160 points (Compose
  weights 2.35 to 0.85), with the masked fade and "More" hint. Swift spells accessibility as
  label, value and hint; Compose as one content description.
  The dashboard's hero owns the record chip and the timecode and its tiles the format, so
  command mode drops the live header's record chip, clock and format readouts
  (`MonitorCommandDashboardLayout.header`, both platforms). Landscape and phone portrait have
  no header at all and the dashboard moves up into its place: in landscape the gauge column
  keeps the link and the batteries and the health strip storage; in phone portrait the
  telemetry row keeps all three. A portrait tablet has no telemetry row and no health strip, so
  its header keeps storage and the link alone.
- `MonitorFeedGrid`, `MonitorFeedCrosshair` and `MonitorAspectGuideFrames` own native
  picture framing. Guide labels and enum identities retain the persisted app values;
  apps keep selection, storage and source geometry. The guide mask dims only the
  picture area outside the union of selected frames, including crossing wide and
  tall guides. Native rendered tests cover their independent arms and the exterior.
- Swift also owns the donor's `MonitorFeedComparisonMarks`, with injected original
  and processed labels. Compose had no corresponding comparison-label overlay;
  this inherited platform difference remains explicit rather than adding an
  unexercised view. Existing platform caption placement and font choices are retained.
- `MonitorTrackingLayer` draws resolved tracking brackets, focus marks and lock
  tags. Apps retain report selection, source-axis projection and command policy;
  the view receives only immutable picture coordinates, colors and line widths.
  Empty successors clear the previous marks. `MonitorTrackingCancelButton` keeps
  the native 28 point/dp disc inside its 44 point/dp input target. Swift retains
  capped corner radii and shadows; Compose retains its existing pixel-radius
  calculation and Canvas tag layout. These inherited native differences remain
  explicit pending physical qualification. Compose `monitorChromeClickable`
  owns press/tap/hold input and animation, with feedback supplied by the host.
- `MonitorFocusMark` takes the camera-reported AF `area` (normalized; the mark takes
  its size and centre, with a corner of at most 7 points/dp) or draws the standard
  square, and traces the hold-to-lock progress in the accent until the lock engages
  (`MonitorTrackingGeometry.focusBoxFrame` and `focusCornerRadius`, same cases on both
  platforms). `MonitorTrackingLayer` also draws further reported areas without tags.
  `MonitorOperatorFocusLayer` (OpenCineCameraControls, both platforms) resolves the
  mark's ink with `MonitorOperatorFocusInk` (AE lock, camera-confirmed, unconfirmed,
  accent) and draws group-AF areas in the confirmed green; Z feeds it on both shells.
- `MonitorOperatorLivePicture.notice` (`MonitorOperatorPictureNotice`) puts a source's
  own words on the waiting plate's look (`plate`: notice, else waiting), on both
  platforms. `LadderSheet` takes `formats`, drawing the shared `CaptureFormatPicker`
  for a recording-format tab (`ladderFormatWrite` admits only ladder values), on both
  platforms.
- Compose quick previews keep the capture strip placed while hiding its readouts
  and accessibility. The existing gesture owner admits the held pointer and
  refuses sibling input; full bottom sheets still hide and disable the slot.
  SwiftUI already retains its capture slot through opacity changes. Physical
  pointer qualification remains separate from source and simulated checks.
- Assist menus now own the actual audio, ND notation, peaking, false-color, zebra,
  desqueeze, guide, grid, mirror and help assemblies. They reuse the shared settings
  controls and receive current values/bindings, action closures and host feedback.
  Source adapters resolve false-color keys and zebra readouts before constructing
  the menu; views choose no look, source calibration or command. Swift preserves
  native audio toggles, adaptive guide chips and its monitoring-axis zebra slider;
  Compose preserves row switches, wrapping guide chips and its converted editor
  axis. These existing native differences remain explicit pending physical checks.
- No dependency on `OpenPocketViewCore`, any vendor/camera package, or any app target.
- Shared views take focused values and action closures; they never reach an app model or
  camera session.
- Brand differences come in as theme values, never as brand conditionals in shared code.
- Enforced by `SharedUIRulesTests` (Swift) and `SharedUIRulesTest` (Kotlin): shared UI sources
  name no brand, product or app, and hold no mutable global outside a short allowlist (accent,
  HDR headroom, `MonitorIosParity` until it is removed).

Connection settings own the native transport/phase/network rows and read-only saved-camera
summaries. Apps provide interpreted values and explanatory content; missing networks stay
optional, and stable saved-camera identifiers retain each row's help state. Pairing, credentials,
transport health scoring and device-specific processing choices remain with their owners.

The common playback screen owns the fixed video canvas, transport, metadata/conform panels,
clean-view chrome and native zoom/scrub gestures. It takes immutable accepted item facts and
item/edit-token actions, with fixed native-picture, feed-assist, canvas-assist and tool positions.
Apps retain native factories, source calibration, audio, deletion and delivery transactions. The
picture stays mounted while controls, panels and orientation change. Kotlin retains the existing
separate native control window; the app supplies its platform back handler without a new package
edge. UI edit ownership is retired before calling the host, so a delayed cancellation cannot take
a successor edit on the same item. The existing playback owner decides seeking and resume policy.
Its ROT chip (`MonitorPlaybackCopy.rotatePicture`) turns the picture a quarter clockwise per tap
for a clip recorded with no rotation flag (`MonitorQuarterTurn`). The turn holds across clips until
playback closes; the fit uses the turned aspect and zoom stays in screen axes. A Compose host that
applies `geometry.zoom` itself receives a geometry in the picture's own axes inside the turn.

## Checks

```sh
swift build && swift test --filter MonitorPresentationTests   # macOS
xcodebuild -scheme MonitorUI -destination 'generic/platform=iOS Simulator' build
xcodebuild test -scheme OpenCine-Package -destination <private simulator> -only-testing:MonitorUITests
python3 scripts/vendor-lucide-icons.py          # refresh pinned Lucide SVGs (iOS + Android)
```

Playback labels and values come from the Swift and Kotlin `MonitorPlaybackCopy` twins,
bound to the same `Fixtures/playback-copy.tsv` vectors. The picture gesture well has a test tag
and no screen-reader action. The hide-controls hint is iOS-only; TalkBack supplies its own action hint.

The native confirmation-label contracts require a foreground application scene and mounted UIKit
controls. `scripts/ios-playback-label-hosted-test.py --simulator-id <private simulator> --derived-data
<scratch directory> --output <new evidence directory>` generates a developer-only SIMULATED host and
runs all three named contracts. It requires XcodeGen and an accessibility-enabled private simulator;
the caller owns simulator setup and cleanup. The iOS conformance-kit CI job runs this beside the
package-hosted walk tests. The generated host is never a package product or a camera app.

The three original methods keep the 900x420 transport fixture and both deletion contracts.
An attaching native UI reader supplies one guarded outside-popover event for each deletion;
the original fixture publishes observations and checks its actual callbacks and native disappearance
before teardown. Both readers must exit before simulator shutdown. Local admission requires the
external backing mount; GitHub CI checks its own filesystem, with the same 20 GiB storage floor.

`scripts/ios-playback-label-ci.py --output <new directory>` prepares the standard native UI
target from the same shared-screen host and guarded system-dismissal driver. Its explicit
`--run` mode belongs to a caller-owned GitHub CI simulator, records the actual app-authored
callback bytes and all twenty native predicates, and retains its private data and Products.
The `playback-native-ios` job follows the original three-case `kit-ios` gate. Both gates must
pass; the typed native counterpart cannot waive an original fixture failure. Local qualification
continues to use the separately reviewed lifecycle runner and retained evidence packets.

## License

Apache 2.0 ([LICENSE](../../LICENSE), [NOTICE](../../NOTICE)). Bundled fonts and icons:
[THIRD-PARTY-NOTICES.md](../../THIRD-PARTY-NOTICES.md).

Assist identities, scope modes/guide selections, audio orientation/readout, resolved false-color
reference values and the exact normalized-center Codable fields belong to Foundation-only
MonitorPresentation. MonitorUI keeps source-compatible public aliases plus native glyph/coordinate
extensions. Native CGRect/CGSize geometry remains UI-owned; Foundation is not widened with a
CoreGraphics import or retroactive conformances. Kotlin separates the same actual pure declarations
from native view files in its existing package; native APIs and persisted identifiers are unchanged.
The existing Swift Codable versus Android caller-owned codec and native absent-audio label/rounding
differences remain explicit in the mirrored value-contract scenarios.

Delivery composition lives in `MonitorMediaDeliveryPanel` on SwiftUI and Compose. Its mirrored
immutable value supplies destination eligibility, optional export controls, project or internet
service facts, and the footer action. Typed actions return to the host; the only view slot is
destination artwork. Missing controls stay absent. Hosts keep credentials, project requests,
network handoffs, file ownership, native sharing and export tasks. SwiftUI keeps the header and
footer visible while the content scrolls at constrained card heights. Compact progress receives
busy and known-progress visibility independently, so network switching can retain a reported
progress bar. Optional compact expansion is distinct from cancellation and
defaults to absent; expanded progress receives optional filename and destination
details plus typed Collapse/Cancel actions. Project labels prefer a supplied
choice ID match, then an optional known selected label without adding an
unlisted choice. The original four-argument Kotlin compact call with trailing
destination artwork remains supported. Actual Insta popup renders exercise both
overflow heights and busy progress; Nikon hosted UIKit actions exercise popup
admission, request values and progress controls at portrait and compact
landscape geometries. Physical delivery and Android input remain untested.

The expanded View Assist palette uses the same short toolbar labels on both platforms,
including PEAK, FALSE, WAVE, HISTO, VECTOR, LIGHTS and DE-SQ. Full tool names remain in
inspectors, settings and accessibility. Catalog cells scroll horizontally in landscape
and vertically in portrait; the collapsed favorites keep the common system-button size.
Expanded cells keep the collapsed square size (48 points in SwiftUI; 48 dp on phones
and 52 dp on tablets in Compose), with the same palette-sized icons and single-line
captions through the reveal.

The optional trailing slot in View Assist keeps Voice last in the expanded palette,
outside the favorites ranking. Tap Voice to listen when at least one command is enabled.
Long-press Voice to open Controls at the Voice control card, even with all commands off.
While armed, the Lucide mic stays visible and tappable in the collapsed palette
without changing saved favorites. Its accessibility label
is “Voice control” and its value is Preparing, Listening or Off. Voice feedback uses
the monitor's existing note toast, with camera messages taking priority.

## Camera file availability copy

Apple gallery hosts use MonitorMediaSourceCopy from OpenCineCameraControls for the held-file notice, empty state, blocked-clip reason and camera Wi-Fi action. The helper resolves complete sentences and count arguments in the same module catalog as the gallery. Camera addresses, routing keys and accessibility identifiers remain raw values. Android uses its native resources; this Apple localization change does not alter Android behavior. OpenPocketCine needs the new helper at its next pin move; existing callers of MonitorMediaGalleryCopy remain source-compatible.
