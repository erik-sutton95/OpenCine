# OpenCineNikon

Nikon camera integration for OpenCine apps (Swift). Protocol, wire and session code moved from
OpenZCine `Sources/OpenZCineCore` without behavior change (plan work package VENDOR-02):

- PTP/IP packets, handshake, transactions and read buffer; PTP/USB containers and object
  transfer; operations, events, device info and the transport seam (`CameraTransport`).
- Nikon property codes, decoders, write encoders and snapshots (`PTPCameraProperties`), live-view
  object header, capability profiles, still capture, ISO and white-balance policy, raw crop,
  clock sync, busy hold, R3D clip index/header and Nikon media file naming.
- Discovery (passive listing, infrastructure scan plan), Wi-Fi SSID and screen parsing,
  camera paths, connect progress and diagnostics, saved camera records and
  path groups, per-setup stream settings (`LiveViewStreamPreset`, `LiveViewQualityBias`), session
  recovery, reconnect backoff, throughput, poll pacing and watchdog. Link health scoring and signal
  bars are shared in `OpenCineMedia`. Use `NikonMonitorRuntime.linkHealthTargetFPS(measuredFPS:)`
  with the presented preview readout. Android applies the same rule to the active native pump.
  A new stream starts at 30 fps and learns its highest sustained rate from consecutive one-second
  readouts. Movie recording format is independent. The Apple connection log separates queue
  delay from response time. Only response time feeds poll pacing and link health.
- `NikonCameraSession`: OpenCineCore's `CameraSession` for ISO, white balance and record over a
  `NikonControlDriver` the app's control service implements (OpenZCine: `NativeAppModel`).
  Settings need no picture; record keeps its live-view preflight.
- Multicam (NIKON-01, `NikonMulticam.swift`): `NikonMulticamPolicy` (which saved paths may join:
  USB-C, router and hotspot yes; camera access point, HDMI capture, photography mode and offline
  no; a member is its body serial, never its host or path) and `NikonMemberControl`, the command
  side of one member's own control pump: per-member coalescing write queue with readback into
  that member's `NikonCameraSession`, record requests, and `lend`/`reclaim` for a full Live View
  that borrows the link without CloseSession. The member limit is the app's
  `ResourceBudget(qualifiedEntries:)`. `NikonMulticamTests` run 2, 3 and 4 bodies through
  OpenCineMulticam (test-only dependency).

Depends on `OpenCineCore` and neutral `OpenCineMedia` (same package; root `Package.swift`). No UI
and no app types. OpenZCine re-exports this module from `OpenZCineCore`, so its iOS app and
Android JNI facade keep their imports.

```sh
swift build && swift test --filter OpenCineNikonTests   # from the repository root
```

## Nikon reference material

This is the one statement of what Nikon material the OpenCapture apps use; OpenZCine's
`docs/nikon-sdk.md` and handbook link here.

- **What is used.** The maintainer holds a Nikon camera SDK agreement (December 2026) that lets
  these open-source apps use the Nikon SDK as a reference. Its per-body MTP specifications
  document operation and property codes, value encodings and command rules (which operations a
  body refuses while recording, how to enter live view). We implement what they document in our
  own code.
- **What is never committed.** No SDK file is ever committed to or redistributed from any
  repository: no headers, libraries, sample code, PDFs or text converted from them. Keep a local
  copy outside every checkout. No long verbatim passages go into code, docs, issues or PRs;
  state the code, its name, its encoding and the rule in our own words.
- **How to cite.** Comments and docs cite the source as `Nikon MTP spec (<body>)`, for example
  `Nikon MTP spec (ZR)`.
- **What it does not cover.** The MTP specifications describe USB only. The PTP-IP handshake and
  Wi-Fi pairing (`GetPairingInfo` `0x952B`, `ConfirmPairing` `0x935A`) are not in them and stay
  sourced from CIPA DC-005 and hardware. A spec-documented rule is still `[verify-on-HW]` over
  Wi-Fi until a body confirms it there.
- **Nothing depends on it.** The apps link no Nikon library and need no Nikon file to build, run
  or contribute.

Sources, in order: PIMA 15740 (PTP) and CIPA DC-005 (PTP-IP), the Nikon MTP specifications,
libgphoto2 (`camlibs/ptp2/ptp.h`, the public catalog that case names mirror), and hardware
observation (OpenZCine `docs/nikon-mtp.md` has the maintenance rules).

## Live-view entry

`NikonLiveViewEntry`, run by `NativeCameraSession` and `PTPIPClientSession` (Nikon MTP spec, ZR,
Z9, Z6): `StartLiveView` only while `LiveViewProhibitionCondition` (`0xD1A4`) reads 0 (a capture still
being processed is read again for about 2 s; any other factor throws
`NikonLiveViewProhibitedError`, whose description names it), `DeviceReady` polled only while it
answers Device_Busy, and `MovieRecProhibitionCondition` (`0xD0A4`) read once per session after
live view runs, when its value is fixed (iOS writes it to the connect trace; both sessions expose
it as `movieRecordProhibitionWhenLiveViewStarted`).

## Android (`OpenCineNikonAndroid`, `Android/nikon`, `com.opencapture.opencine:nikon`)

Moved from OpenZCine's Android facade and Kotlin bridge without behavior change (SHELL-04):

- Swift `OpenCineNikonAndroid` (over `OpenCineNikon` and `OpenCineJNISupport`): `PTPIPClientSession`
  (PTP-IP and USB PTP session layer, live-view pump, property readback, media browse and
  transfer), the USB transaction transport, the owner-keyed `AndroidSessionOwnerRegistry`, link
  health, session recovery, camera Wi-Fi parsing wires, and `NikonNativeJNI.swift`, the JNI exports
  of the Kotlin class `NikonNative`. Everything but the JNI exports builds and tests on Darwin
  against scripted fake cameras (`OpenCineNikonAndroidTests`).
  Its JNI exports and USB transport use the same `OpenCineJNISupport` string, buffer
  and method lookup helpers as the other integration and app facades.
- Kotlin `:nikon` (package `com.opencapture.opencine.nikon`): the Nikon session contract
  (`CameraSession`, `LiveFrameSource`, `FakeCameraSession`), `SwiftCoreCameraSession` and
  `SwiftCoreLiveFrameSource` over `NikonNative`, the property and metadata wires, ISO and
  white-balance picker policy, the PTP-IP initiator identity (same bytes as Swift's
  `PTPIPInitiator.appGUID`), the `UsbPtpTransport` seam, and `NikonOpenCineSession`, OpenCineCore's
  Kotlin `CameraSession` over the Nikon session.

The app links `OpenCineNikonAndroid` into its Swift Android library (which therefore exports
`Java_com_opencapture_opencine_nikon_NikonNative_*`), loads that library once through
`NikonNative.load(<its library>)` before any session exists, and supplies the Android USB host
(`UsbPtpTransport` implementation), discovery, pairing, preferences and UI. `consumer-rules.pro`
keeps the package and every `UsbPtpTransport` and listener implementation in minified apps.

```sh
swift test --filter OpenCineNikonAndroidTests          # from the repository root
(cd Android && ./gradlew :nikon:test)
```

## Live-view quality and poll pacing

The same rules run in both sessions, from `OpenCineNikon`:

- **Starting quality per path.** `SetupStreamSettings.qualityBias` gives a setup the operator has
  not tuned its starting compression. The camera access point starts Fast (Basic), USB-C starts
  Quality (Fine, quality priority), and a router or hotspot starts from the app-wide seed. The frame
  size stays XGA on every path, because peaking and the focus and exposure assists read that frame.
  Both properties lock while recording, so they are set at connect, before a take.
- **Compression the body refuses.** Nikon MTP spec (Z50): LiveViewImageCompression (0xD1BC) there
  is 0 Basic, 2 Normal and 4 Fine, so the quality-priority bytes 1, 3 and 5 are refused.
  `configureLiveView` then writes `LiveViewQualityBias.compressionFallback(afterRefusing:)` once:
  the size-priority byte of the same grade. A refused size, or a write the link lost, is not
  retried.
- **Body-event polls between frames.** Each `GetEventEx` is a round trip the next frame queues
  behind. iOS scales the poll stride by the session's measured round trip. The Android pump runs
  `LiveViewEventPollCadence`, which measures the poll's own round trip and the gap between
  delivered frames, and asks `LiveViewPollPacing` for the stride: 4 frames on a quick link, up to
  20 when one poll costs two or more frame slots.

## Capability scan

`NikonCapabilityScanner` is a read-only scan of the connected camera for support. Both sessions
drive it (`NativeCameraSession.capabilityScan(isRecording:)`, Android
`PTPIPClientSession.capabilityScan(isRecording:)`, Kotlin `SwiftCoreCameraSession.capabilityScan`),
one transaction at a time so live view keeps running. It reads, in order:

1. `GetDeviceInfo`: model, firmware version, operations and standard properties, and whether the
   MTP object operations (0x9801 to 0x9805) are listed.
2. The vendor lists: `GetVendorCodes` (0x9439) with parameter 0x09 (operations) and 0x0D
   (properties), or `GetVendorPropCodes` (0x90CA) on older bodies.
3. `GetLiveViewCompressedSize` (0x9423) where listed: the largest live-view frame for the current
   size and compression (Nikon MTP spec, ZR).
4. One descriptor per property: `GetDevicePropDesc` for 2-byte codes, `GetDevicePropDescEx` for
   4-byte codes. At most 640 reads and 20 s; the report says where it stopped.

It never writes and never runs while recording. That is our policy, not a camera rule: the spec
allows these reads during a take, but each descriptor is a round trip on the link the take's
monitor rides, and recording narrows several enums. The report keeps the model, version, codes
and integer values only. Serial numbers, strings and arrays (owner, copyright, network names) are
never read out: a string property shows its type alone.

## Focus-rack execution

Owner-bound `NikonFocusRackAccess` executes bounded relative chunks without retries. The portable
controller owns focus-mode/tracking admission, timing, the session ledger and run lifetime.
The Android shell forwards observations and semantic intents; it does not execute returned camera
commands. Existing `mfDrive` behavior is unchanged.

Stop publication takes no camera command lock. The active executor sends `AfDriveCancel` at its next
safe transaction boundary and then confirms `DeviceReady`. Outcomes distinguish completed movement,
explicit activation refusal, insufficient stepping, end-of-travel, cancellation confirmed ready,
unconfirmed cancellation and transport/completion uncertainty. A cancel acknowledgment does not
establish displacement. Cancelled or replaced runs cannot be rearmed. Transaction deadlines still
apply; there is no immediate physical-stop guarantee.

`refreshSafety` reads only the selector, movie focus mode/area/subject, focal length and lens facts.
Every field must have valid fresh bytes and the burst must finish with actual `DeviceReady` OK within
two seconds. Busy, refused, short or failed readings never establish freshness from retained values.
The controller timestamps a successful burst from its start. Normal monitor polling is unchanged.

The sequencing tests are SIMULATED. They do not establish optical displacement, smoothness,
repeatability or physical stop latency on a real lens.

## iOS transports (SHELL-04)

`PTPIPTransport` (two BSD TCP sockets, the PTP-IP Init handshake and framing, port probes for
discovery) and the USB-C transport (`USBCameraDeviceBrowser`, `USBCameraTransport` over
ImageCaptureCore, `DeviceUSBConnector`), both `CameraTransport`s, and `NativeCameraSessionError`
moved here from OpenZCine `ios/Runner` without behavior change. They sit behind a file-wide
`#if canImport(Darwin)` / `#if os(iOS)`, so the Android build (and, for USB, `swift test` on
macOS) compiles them out; the import rule test allows Darwin, os and ImageCaptureCore only that
way. The app sets two hooks at launch: `PTPIPTransport.connectionLog` and
`USBCameraDeviceBrowser.shared.onEvent` (authorization, attach, detach). Logs use subsystem
`OpenCineNikon`.

Not here (yet): the generic monitor/assist/preferences stack, the contributed
LUT table and Frame.io composition stay in OpenZCine. The native session and
wire runtime moved below; its saved-camera store remains app-owned.

## Discovery behind a dialer (SHELL-02)

`NikonDiscovery` (Swift, moved from OpenZCine's `NativeCameraDiscoveryService`; Kotlin `:nikon`,
from `RelayPresenceScanner` and `InfrastructureCameraFinder`) runs every network dial through a
`NikonDialer` (presence port: presence reads and liveness; PTP/IP control port: mute port scan and,
on iOS, the PTP Init that names a camera). Bonjour/NSD and USB are listening sources the app
supplies.

- `.passive` (the cameras list): Bonjour, USB, the presence sweep (at most every 30 s) and
  liveness dials of saved hosts. Never a control-port dial, never a PTP byte: the pass has no probe
  step and its dialer (`PassiveDialer`) refuses camera-control dials.
- `.active` (pairing or a setup watch): also Init of trusted hosts Bonjour did not report, then a
  two-pass sweep (mute scan, Init only the hosts that answered; Android stops at the first open
  host and names it at connect). Hosts another device serves (the presence shield) and excluded
  hosts are never dialled.
- `PosixNikonDialer` (iOS) is the production dialer over POSIX sockets and `PTPIPTransport`; the
  app decodes its own presence line. Tests: `NikonDiscoveryTests` / `NikonDiscoveryTest`, same
  method names (zero camera-control dials and zero PTP bytes in `.passive`).

## Multiview (shared Multiview Plan 6)

Nikon in the shared Multiview (Swift `NikonMultiviewSightings.swift` and `NikonMultiviewLink.swift`,
Kotlin `NikonMultiviewSightings.kt` and `NikonMultiviewLink.kt`, same names). OpenZCine runs the
AppKit `MultiviewCoordinator` over them without a commissioner (bodies join a network only from
their own menus) and with `MultiviewNetworkPath.either` (a stage on the phone's own hotspot).

- **Policy and Add list.** `NikonMultiview.policy` never discovers by probe, compares hosts by
  `NikonDiscovery.hostKey`, refuses a body another device holds (`.notReachable`, so the shared
  picker does not offer it; the holder stays on `NikonMultiviewCamera` for a later disabled row)
  and shows every body's picture. `NikonMultiview.addList` merges passive sightings with the app's
  saved router and hotspot setups by normalized dotted IPv4 host, never lists USB or
  access-point keys or excluded hosts, and names a row by its saved setup. A camera has no serial
  until it is opened; its stage id is fixed by its host. `NikonMultiviewScanner` is the shared
  `NearbyCameraScanner`: a passive `multiviewSightings` pass every 3 s, with the member hosts the
  app reports excluded from listing and from liveness dials. It does not report a body another
  device holds: the coordinator keeps a camera's first report, so a body released later appears
  as a new camera on the next pass (one taken after it was listed stays listed, and picking it is
  refused without a dial, with the holder's name).
- **Member link.** `NikonMultiviewLink` (a `MultiviewMemberLink` over a `NikonMultiviewTransport`;
  `NativeCameraSession` conforms on iOS) opens through the stage's one `NikonMemberOpener` with
  empty sets (the coordinator owns duplicate and host-in-use refusals before and after `open`; the
  opener owns the in-flight reservation, the holder check and the settle), maps a refusal to
  operator copy (`NikonMultiviewLinkError`, a `MultiviewLinkRefusal`, so the tile shows it), and
  returns the trimmed serial's bytes as the identity. A connect that fails because the body does
  not know this phone (saved profile required, initiator rejected, no pairing code) is `notPaired`
  ("pair it in Your cameras"), and an Init answered busy is held by another device
  (`NikonMultiviewLinkError.connectFailure`; Swift's link maps the session error itself, Kotlin's
  app throws it from its connect).
  Its pump takes a frame, then services the member control's queued writes and record at the safe
  point before the next, and polls the movie values, the tone (`pollRecordingTone`) and the card
  every 5 s outside a take (battery only during one). Each frame stamps `recordReport` and the
  header timecode. `close()` stops live view and closes through the opener in the background
  (never a record command); the next `open` waits for it. The common session is the open link's
  `NikonMemberControl` session: a reopen makes a new one, so plans and editor leases made before it
  go stale.
- **Repair.** Three missed frames end the pump; the coordinator's repair tick then runs
  `NikonMemberRepair` with its `beginAttempt` (restart live view in place, then reopen the same
  body after the settle). A restart counts only when a new picture arrives: without one the
  restarted pump stalls again and the ladder reopens. Kotlin's link ignores a frame its flow
  replays to a new collector (the same instance it already counted), so a replay is neither a
  picture nor fresh record state; the app passes `SwiftCoreLiveFrameSource.currentStreamFrames`.
  A dead link skips the restart and reopens: on Swift a frame fetch that fails as a link failure
  (`isLinkFailure`, default `NativeCameraSessionError.isLinkFailure`: the transport closes its
  socket at the frame deadline), on Kotlin the session reporting `Disconnected`. The dead link is
  closed through the opener at once, so its settle runs beside the ladder's, and a reopen waits
  for every earlier close first. With the coordinator's budget of two, a dead link gets two
  reopens, as Pocket gets two reconnects. The link never returns `.rejoin` (no second spend), declares a 45 s
  `repairDeadline` (above the 30 s attempt deadline), lets the coordinator's 45 s path-loss rule
  decide while the phone is off the network, closes a reopened link that arrives after its repair
  was cancelled, and waits for the operator when the budget is spent or another device took the
  body (copy naming the holder; nothing takes it back).
- **Live View loan.** `lend()` hands the open transport to the app's single-camera Live View (the
  pump stops, queued commands are reported not sent); `reclaim(_:)` takes back the same transport
  (live view restarts on it), a replacement of the same body (a new control) or nil (lost: the
  lent session is closed through the opener, and the ladder reopens after the settle). A
  replacement of another body is closed. `awaitClosed()` returns once every close the link
  started reached the opener: the app's own single-camera connect waits for it and the settle
  after a stage closes.

Tests: `NikonMultiviewLinkTests` / `NikonMultiviewLinkTest`. Physical Nikon behavior is untested.

### The prep operations

What the link is built on, as plain values and closures (Swift `NikonMultiview.swift`, Kotlin
`NikonMultiview.kt`, same names); nothing here names the app shell.

- **Add camera lists, it does not probe.** `NikonDiscovery.multiviewSightings` is one passive pass
  (Bonjour or the app's NSD listing, USB, the rate-limited presence sweep, liveness dials of saved
  hosts): no control-port dial, no PTP byte. A host in `excludedHosts` (held by a member or the
  app's own Live View) is neither dialled for liveness nor listed; a camera another device holds is
  listed as `heldByAnotherDevice`, not to be picked. Rows are the existing twins (Swift
  `DiscoveredCamera`, Kotlin `NikonSighting`) and carry no serial. A saved host lists only when its
  liveness dial answers, so Plan 6 merges in the saved router and hotspot setups that do not. The
  active search compares excluded hosts by their normalized key, so an untrimmed address still
  keeps its host undialled (Swift `discover`'s `excludedHosts` applies to `.active` only).
- **Only the picked body is opened.** `NikonMemberOpener.open` refuses without a dial a host in
  use, a host whose open is already in flight (a double tap, or an Add racing a repair), and a
  body another device holds now (it asks `currentHolder`, wired to `NikonDiscovery.currentHolder`,
  like the saved connect and session recovery do; the refusal carries `heldBy`). It then opens
  the picked host, reads the serial (GetDeviceInfo after OpenSession) and closes and refuses a
  body already in the group, a different body than expected, or one without a serial (a
  deliberate change from today's stage, which admits a path whose serial comes later). A repair
  calls `reopen(member, host:, ...)` with the group's own sets: the member's own host is not in
  use against itself and its serial is not "already in the group"; any other body is refused.
  `alreadyMember` guards the group's identity, not a member's session: it runs after the Init, so
  only `hostsInUse` protects a live member. Every close or failed dial starts that host's
  `NikonMemberTiming.reconnectSettle` (1200 ms, the ZR's PTP slot release); an open inside it
  waits out the rest. On Android a refused body's close runs to the end even if the caller is
  cancelled.
- **Auto LUT source.** `NikonRecordingTone` (from `MovFileType` and the per-codec tone properties)
  and Kotlin `CameraPropertySnapshot.recordingTone` give the member's recording tone (SDR, HLG,
  N-Log, Log3G10) and its neutral `MonitorTransfer`. Unknown is nil, never SDR. iOS members poll
  it with `NikonMemberControl.pollRecordingTone(on:)` (the codec, then only its tone property),
  every 5 s in OpenZCine's member poll, and a codec or tone write the member control sends updates
  it from its readback at once; Android's Swift session already reads the tone properties in its
  live-monitor round robin (about 20 s per cycle, so a slower Auto LUT switch there is expected),
  and a tile reads `reportedCameraProperties.value.recordingTone`. The tone names the recording,
  not the live-view pixels.
- **Bounded repair.** `NikonMemberRepair` is the member's ladder a coordinator ticks: a stall on a
  live link restarts live view in place once per episode; a lost link, a failed restart or a
  second stall reopens (close, then `reopen(member, host:, ...)` on the `NikonMemberOpener`) no
  sooner than the settle after the loss and `NikonMemberTiming.reopenSpacing` (5 s) after a failed
  reopen; each attempt first asks the caller's budget (the coordinator's `RecoveryBudget`), and a
  refusal or a take-over (the opener's `heldByAnotherDevice`) waits for the operator.
  A step that has not reported back by `NikonSessionRecovery.attemptDeadline` (30 s) counts as
  failed, so a hung dial still ends in the next rung or the operator's Reconnect. The ladder's
  settle is measured from the loss and the opener's from the close, so a reopen after a stall
  can wait both. A take-over during an in-flight reopen leaves that reopen's link to the caller to
  close, and so does a link a timed-out attempt hands back late (`opener.close`; Kotlin's
  `closeLink` must be bounded). A reopen's `hostInUse` can mean "still dialling" (a hung attempt
  keeps its reservation past the deadline), not a failure to show. Filtering frames by link
  identity is the coordinator's job: a stale frame after a stall-caused loss only delays
  recovery until the next stall. A picture ends the episode. Swift `NikonMemberRepair` is a value: the coordinator writes
  it back after every call (Kotlin's is a class).

Tests: `NikonMultiviewTests` / `NikonMultiviewTest` and the `multiviewSightings` cases in
`NikonDiscoveryTests` / `NikonDiscoveryTest`, scripted links and manual clocks. Physical Nikon
behavior is untested. No JNI member changed.

## Integration and saved setups (SHELL-02)

`NikonIntegration` (Swift and Kotlin) is the Nikon `CameraIntegration` over a `NikonConnectPort`
the app implements with its own pipeline: the discovery loop (passive for the cameras list,
active only while a pairing listener asks), the connect funnel, its phases and its forget. The app
keeps its save rules: it writes its saved setups as before and the integration reads them back for
the connected camera. Before connecting to a camera another device holds, the integration asks
with a `NikonTakeOverPrompt` (the app's prompt slot renders it). The device that lost the camera
never dials it again on its own: only the recovery episode reconnects, and before its first
attempt it asks for the holder `NikonTakeOverRecovery.firstAttemptAsks` times, spaced, because the
body drops it before the new holder's presence answer is up. `NikonMonitorRuntime`'s preview
ladder hands a lost link (the camera closed it or the socket failed) and a live-view restart that
fails after the link has streamed to recovery, instead of reconnecting in place; a lost link gets
no further command at all. A stalled stream on a live link still restarts live view in place. A device that
stopped reconnecting stops claiming the camera (`SessionRecoveryState.claimsCamera`), so the new
holder never reads a later drop of its own as a take-over (hardware pass 4.1: both phones showed
"Camera taken over" while the loser had taken the ZR back, and the body hung). Pairing and the access point's
restart are approve-on-camera prompts; the access point join is the common network-join prompt.
Tests: `NikonIntegrationTests` / `NikonIntegrationTest`, same method names
(`theCamerasListNeverAsksForActiveDiscovery` pins the passive rule at the integration).

`NikonSavedRecordsV0` reads and mirrors the app's saved setups for the shared saved-camera
document: on iOS the `PTPIPSavedCameraRecord` array (grouped by serial, camera id `serial:<n>`),
on Android the `openzcine.saved-cameras` JSON (grouped by assigned camera name, id
`name:<name>`). One route per setup, most recently seen first; a patch only renames, retitles and
removes, and appends a setup the document has that the records do not. Golden fixtures written by
the app's own encoders: `Fixtures/saved-cameras/nikon-records-v0-ios.json` (regenerate with
`OPENCINE_WRITE_FIXTURES=1 swift test --filter NikonSavedRecords`) and
`nikon-records-v0-android.json` (OpenZCine `SavedCameraRecordsFixtureTest`).

## Monitor lifetime and wire runtime (SHELL-03 Z-1a)

On iOS, `NativeCameraSession` is the integration's real PTP session, including
establishment, transport ownership, property/descriptor/storage operations and
live-view parsing. The app keeps its GUID and paired-host store, saved setups,
credentials, OS joining and permissions. An optional per-session live-view-
object callback supplies debug capture without a process-wide app hook.

`NikonMonitorRuntime` owns common ISO/WB/record queues, selector-first
`NikonPropertyBootstrap`, the sole `NikonLiveViewPump`, bounded restart
escalation, idle keepalive and pushed events. The app supplies preview demand
and consumes frame/header and bootstrap values; its decoder, effects, scopes,
UVC picture, relay/watch projection and typed Nikon focus/still actions stay
outside this wire runtime. Interactive work still precedes maintenance at the
existing safe point. A clock correction waits for an authoritative idle frame
header, never an optimistic app record target.

The common session keeps its ID during replacement, holds reports while
recovering and advances its control epoch on readiness. A retired reader drains
before a multicam member gets its kept link back, without CloseSession or stop-
record. Routine covers and display changes drain their pending fetch rather than
cancelling a kept transaction socket. Short covers keep live view warm; a cover
lasting 30 seconds stops live view, and resume uses the first-frame deadline.
HDMI retains its independently owned picture while Nikon's header/control
carrier recovers.

Both app shells own the common monitor lifetime and `MonitorControlModel` owns
pending edits, obsolete editors and command receipts. Kotlin reuses the root's
`NikonOpenCineSession` instead of creating a second screen-owned adapter;
`setHoldsControl` supplies relay control surrender without changing camera
reports. Optional close hooks remain additive for existing consumers. The native
single-camera monitor, settings and media composition are later shell slices.
Scripted tests cover queues, bootstrap order, held recovery, cover/header
transitions and late-reader retirement; physical Nikon behavior remains
untested.

## Camera media catalog producer

`NikonMediaService` implements the existing neutral `CameraMediaService`; apps forward the
same producer through `NikonConnection.services` and their direct shell connection. Source
policy lives here: Apple full-handle reconciliation, cached-content probes, category reads,
R3D metadata and bounded pull pages; Android uses the existing owner-keyed native cursor
through the same shared pager that preserves the original app parser/paging golden tests.
Native identity, common session, epoch, browse lease and cursor retirement qualify output.
Android begin/exit transitions serialize on one reused producer, outside its state lock.
Cancellation drains a returned native cursor and cancels that exact handle.

Apple `mediaHandleSnapshot` distinguishes a confirmed empty card from refusal, transport
failure and malformed datasets with the existing transactions. Only authoritative cards
can remove prior content; a failed card cannot claim completed enumeration. The legacy
method remains for other callers. Format queries that cannot establish storage authority
fall back to full unknown-content enumeration. No extra PTP probes or JNI methods were added.

Opaque source IDs remain separate from app filenames, grouped multi-card identities and
cache paths. Apple includes known size in content identity. Android's unchanged removal
wire supplies storage, handle, civil date and filename only, so its identity uses those
exact fields. Same-location same-date same-name Android size replacement is not an
independent content-identity proof. The existing Android cursor completion also retains
its legacy best-effort per-card policy because its wire has no failed-card authority field.
An empty Android storage list remains unknown; Apple can publish known empty storage after
confirmed discovery. PTP civil dates do not invent a UTC timestamp.

The locally applied adopter passed shared/app portable and strict checks, both iOS simulator
architecture builds and 20 SIMULATED native cases. Shared Android checks (1070 cases, two
known Core skips) and the actual Android consumer (966 cases), JNI73, Vulkan and package
coexistence passed. The generated app library matches staging exactly; SDK runtime libraries
retain staged-to-merged-to-stripped APK byte linkage. Physical behavior is untested; this
local candidate has no new app pin or publication. Catalog migration does not qualify the
whole gallery exit. Thumbnail, transfer, delete, rating, cache and delivery ownership remain
in their current owners.

Apple catalog reconciliation: a successful authoritative storage list also retires
cached records on absent cards, while failed/unknown card discovery cannot do so. Capture
invalidates category coverage even outside the standalone gallery. Storage capacity reads
retain the original per-appearance cadence, including local gallery appearances; accepted
facts are qualified by the actual native/common source and epoch, and pending or superseded
reads cannot expose old capacities. Every cached row supplies location-independent R3D
pairing context, including downloaded files without camera handles. Accepted metadata-only
proxy backfills update the exact existing legacy store/grid row while preserving its bytes,
flags and absent hardware location. Apple cached pairing remains an explicit source-policy
exception to Android's unchanged native fresh-cursor algorithm. These corrections and their deterministic
scenarios passed the local automated qualification above; physical behavior remains untested.

The existing video fallback census also includes downloaded cached filenames even when
their rows have no hardware location; the host supplies those exact storage retention facts
through its unchanged download predicate. Removed remote-only metadata cannot manufacture
a local survivor or trigger a replacement probe. No new native wire command is introduced.

## Large object transfer safety

The native Apple owner adds `resolvedObjectSize(handle:reportedSize:)` and a
`getPartialObject(_ request: PTPPartialObjectRequest)` overload beside the existing
UINT32 range API. Both execute through the same session's serialized transaction gate
and command deadline. The reserved UINT32 size sentinel is resolved only when the body
advertises `GetObjectSize`; extended reads require its advertised `GetPartialObjectEx`.
A missing operation or an unresolved size is an explicit typed error, never a guessed
byte extent. Existing generation and discovery policies are unchanged.

The Android Swift owner uses the same transfer contracts and now checks its actual
DeviceInfo operation list for size resolution and extended reads. A name fallback
for camera controls does not authorize these media operations. Both platform callers
validate a cursor advance before a cache write and publish its durable offset only
after persistence. These wire contracts live in shared Swift on both platforms; no
new Kotlin wire types or JNI members are introduced.

`NativeObjectTransferTests` and `MediaTransferPumpTests` use scripted transports;
those scenarios are SIMULATED. The extended operation layout and reserved-sentinel
behavior still require verification against a real ZR clip above 4 GiB. These changes
do not establish hardware support or recover an already corrupted partial cache.

### Owner-bound focus-rack execution

`NativeCameraSession.focusRackAccess(isAdmitted:)` and Android Swift
`NikonAndroidFocusRackAccess.capture(connectionOwner:isAdmitted:)` bind an established native
owner to a portable controller. Kotlin exposes only `CameraSession.focusRackConnectionOwner`;
production scheduling does not cross back into Kotlin. The authority closure must read a
thread-safe revocable receipt. Revoke it and publish stop before enqueueing lifecycle changes.
Activation checks it again inside the transport gate; admitted cancellation and readiness
cleanup can finish after revocation. Recording stop and disconnect publish current-run stop
before waiting for command ownership. Pause stops dispatch and waits for completion without
cancelling the native run. Apps get the standard readiness cadence
(`NikonFocusRackCadence.standard`); the finer early Busy polling stays package-internal until it
is optically qualified on a lens and link.

`refreshSafety` returns only newly decoded focus/lens fields after actual `DeviceReady` OK.
The controller owns freshness timestamps and must use one monotonic clock for scheduling,
safety and accepted frames. Stamp each actual frame sequence once; repeated observations must
not make an old frame fresh. Transport deadlines and bounded readiness polls still apply;
there is no whole-chunk one-second completion guarantee.
