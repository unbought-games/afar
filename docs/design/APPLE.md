# Apple Screen Sharing: the first major extension

Decision updated November 22, 2026: prioritize deeper Mac support through Apple's Screen Sharing protocol extensions before RDP. Retain eventual RDP support and its architectural boundaries. Afar owns the implementations and uses established lower-level networking, crypto and media libraries.

The product target is a Mac desktop with a phone-sized remote display, including portrait and HiDPI modes as described by idea #41 in the local feature ranking. The Mac configures the remote display geometry.

Afar’s iOS Connect action negotiates the desktop session in Rust. The simulator exercises screen sharing passwords against x11vnc, Apple account login and incremental updates against the [type 30 fixture](../../e2e/ard_server.py), and protected Apple video against the media fixture. [Current app baseline](README.md#current-app-baseline)

## First High Performance implementation

The implementation shares one Rust session across the iOS simulator, Mac and
ARM64 Linux. The test peer exercises RSA-SRP (4096-bit SRP group, 2048-bit RSA host key), chained control records, AES-256 SRTP and both
single-image and four-strip HEVC. The synthetic input test changes the remote
pixels only after the server receives the protected pointer press.

In an observed Apple-to-Apple session, the Mini reported a locked screen, then
authenticated its viewer with RSA-SRP and configured a 3840 × 2160 video stream
with a 60 Hz target. The Mac decoder reported HEVC, 8-bit, chroma format 3.
The receiving Mac counted 23.4 MB on UDP 5901 over eight seconds while the TCP
connection received 480 bytes. These measurements belong to Apple's client.
On November 24, Afar completed RSA-SRP and opened protected control against
the already-locked Mini. Its first attempt closed on a UDP port refusal before
the host had started video. During a subsequent attempt the host selected a
zero maximum video bitrate and produced no video packets. Offering the native
40, 60 and 100 Mbit/s tiers alongside Afar's original tiers enabled encoding.
The observed single-stream offer delivered an ordinary HEVC parameter-set
aggregate with no decoding-order field. Afar preserves its NAL bytes and uses
RTP sequence order in this mode.

The iOS simulator displayed the live desktop. Core Graphics on the Mini
independently recorded the pointer moving during the viewer's swipes. The Mini
reported 30 transmitted frames per second and about 20.6 Mbit/s in the sampled
steady-state interval. A separate ARM64 Linux run decoded the same host with
libavcodec. The [High Performance instructions](../../README.md#apple-high-performance)
describe the Docker networking setup and remaining device coverage.

## How the High Performance cursor works

The viewer can move the pointer as soon as its own input device moves. The host
supplies the artwork, hotspot and visibility on the protected TCP connection.
Clicks, drags and key events still go to the host, and their visible effects
arrive in the HEVC video. This gives the pointer its own refresh cadence.
Apple documents 30 or 60 fps video and dynamic resolution for a single virtual
display. Afar already negotiates display geometry, assembles HEVC over SRTP and
decodes off the UI thread. [Apple’s High Performance options](https://support.apple.com/en-ie/guide/mac-help/mchl1883115d/27/mac/27)
and [Screen Sharing view settings](https://support.apple.com/en-sg/guide/mac-help/mh14066/mac).

On macOS 26.6.2 (25G83), the installed ScreenSharing.framework contains
`SSSessionView.localCursor`, `handleCursorImageUpdate:`, `HandleHiddenCursor`,
`HandleVisibleCursor` and `InflateCursorImage`. Its cursor rectangle handler
looks up cached images, inflates new ones and restores the alpha channel.
The session creates a Core Graphics image with premultiplied BGRA pixels.
The view also scales the hotspot and restores the local pointer on window exit.
The same framework contains `GetHEVCDecoderMaxSupportedFrameRate` and
separate diagnostics for one and two streams, evidence that Apple considers
decoder throughput when choosing a video rate. A 60 Hz capability in an offer
is only a ceiling. Afar's input queue already coalesces adjacent motion and
preserves button edges, and its decoder presents the newest complete canvas in
each batch. These observations and the following locked-Mini tests are the
basis for Afar’s cursor implementation. The public RFB specification describes the same local-rendering
principle for its standard cursor encoding. [RFC 6143, section 7.8.1](https://www.rfc-editor.org/rfc/rfc6143#section-7.8.1).

The interactive clients advertise Apple encoding `0x450` and send media flags
`00 00 00 05`. Bit zero advertises 60 Hz for the first stream and bit two asks
the agent to exclude the cursor from capture. The M4 Mini (25D771280a) logged
`send cursor with video 1` for the little-endian encoding of the same flags
and `send cursor with video 0` for network byte order. The experiment resolves
a disagreement between the reference document and its implementation on this host.
Sending the media offer before requesting desktop updates also mattered. With
the reverse order the Mini delivered valid video and no cursor shape during the
observation. [Cursor encoding research](https://github.com/renegadelink/iShareScreen/blob/9ab40d3a3151524f954cff9d6239d891197c1705/docs/apple_vnc_rfc.md#83-cursorimage-0x450)
and [reference negotiation notes](https://github.com/renegadelink/iShareScreen/blob/9ab40d3a3151524f954cff9d6239d891197c1705/src/isharescreen/proxy/protocol/negotiation.py).

At the login screen Afar decoded a 28 × 40 cursor with its hotspot at (5, 5).
Two 1280 × 720 sessions moved between (320, 180) and (960, 480). We decoded
the video independently and compared a 48 × 56 grayscale patch at (310, 170)
with its first frame. At a threshold of 45 levels on an 8-bit scale, up to 101
pixels changed in the embedded-cursor run (216 frames). Zero crossed that
threshold in the separate-cursor run (215 frames). This measures the cursor’s
presence in the video. A physical input-to-photon measurement remains open.

Rust keeps a bounded per-connection cache and publishes the latest shape and
visibility independently of video delivery. Bitmap cursors carry their own
hotspots. For a missing cache ID the current shape stays visible, and for a
built-in system ID the viewer uses its default pointer. macOS installs an
AppKit cursor in the interactive framebuffer rectangle. The iOS and iPadOS
view maps touch or mouse motion to a local layer. Both clients draw the host
bitmap at twice the framebuffer scale and apply the same factor to its hotspot.
An embedded-cursor consumer can continue using
`AppleDisplay::start_video()`. A native Rust viewer can enable the separate
cursor with `start_video_with_cursor(true)` and subscribe to `cursor_updates()`.

A loopback peer sends a 32 × 32 magenta cursor with hotspot (3, 5) in a
compound framebuffer update. With a 1600 × 1200 framebuffer fitted to an
800 × 600 point Mac view, the AppKit cursor measures 32 × 32 points with
hotspot (3, 5). Resizing kept the host cursor active
and leaving the desktop restored the system pointer. iPhone 18 Pro and Duo
simulators moved the magenta image across solid green video using touch.
An iPad Pro simulator did the same using mouse drag events. On ARM64 Linux,
the headless viewer received the same shape and hotspot while FFmpeg decoded
133 desktop frames from the connection. The iPhone 18 Pro simulator also
presented the real Mini login window, resumed the session, sent two swipes
and disconnected. The Mini logged cursor capture disabled and sent a cursor
image on that connection.

## Adaptive iPhone and iPad display validation

The window owns the login, Rust worker and latest image. A replacement screen
view can display that image as soon as it attaches. The client measures the
desktop area above the key bar, fits frames immediately, and submits a settled
preference after 350 ms. Keyboard occlusion leaves the preference alone.

The panel keeps its physical dimensions and a 2880 × 2880 maximum when its mode
changes. This supports either orientation within 8,294,400 backing pixels. Afar
offers up to two backing pixels per local point. For compact viewports below
800 points wide or 600 points tall, it uses that pixel size as a 1× Mac mode.
The Mini's 402 × 730 HiDPI request had yielded an unrelated 800 × 600 desktop
with 1600 × 1200 backing. Its 804 × 1460 request produced a portrait desktop.

On the M4 Mac mini (Mac16,10, macOS 26.3.1(a), build 25D771280a), the iPhone
18 Pro simulator connected through Afar's Connect screen. It presented 804 × 1460,
then 1500 × 668 in landscape, then 804 × 1460 back in portrait. Each assertion
waited for a decoded frame of the granted size. The host logged one type-33
login, one virtual display creation, two updates to display ID 109, and its
deallocation after Disconnect. Core Graphics observed the pointer move in both
directions on display 109 after the final rotation.

This Mac announced desktop coordinates with RFB DesktopSize. Its single-stream
HEVC pictures supply the actual decoded pixel size. An encoder restart briefly
unbound its UDP port while the protected TCP connection remained live.
The fixture also exercises version-5 AppleDisplayLayout with distinct logical
and backing dimensions, media re-offers with fresh SRTP keys, and single-image
and four-strip delivery. A peer that ignored the resize kept the initial
804 × 1460 canvas through both rotations. Another paused video for 17 seconds
before each layout grant. Both resumed or retained accurate input, received the
click at (803, 730), and returned fresh video on the original connection.

To repeat the Duo run, use `e2e/test-display-continuity.sh` with
`AFAR_RESIZE_POLICY=late`, `TEST_RUNNER_AFAR_EXTERNAL_ROTATION=1`, and
`TEST_RUNNER_AFAR_RESIZE_WINDOW_SECONDS=110`. Use Device Hub's pose and
rotation controls during that window. On iPad, set
`TEST_RUNNER_AFAR_EXTERNAL_ROTATION=1` and `TEST_RUNNER_AFAR_IPAD_WINDOW=1`
to exercise the system window handle. The test peer records each grant and
click. The test waits for the green video response before disconnecting.

On the iOS 27.2 Duo simulator, Device Hub switched inner → outer → inner in
both orientations, rotated each display, then interleaved rapid folds and
rotation. A moving HEVC peer delayed grants by two seconds and refused a second
connection. It granted inner modes of 1336 × 1576 and 1732 × 1176, and outer
modes of 764 × 1192 and 1188 × 768. After the sequence it received the protected
click at (1731, 588) on the 1732 × 1176 desktop and sent the green verification
frames. On the 13-inch iPad Pro simulator, dragging the window corner resized
the window from 1032 × 1376 to 389 × 578 points. The peer granted 1032 × 1276
and 776 × 1020, then received the click at (775, 510). Each run used one
connection, one login and one virtual display. Physical hinge and display
handoff behavior remains unverified.

## Locked-console reliability on macOS 26.3.1(a)

On November 23, 2026, a physical iPhone Duo connected over Tailscale to a Mac
mini running build 25D771280a. Two host events produced similar symptoms.

- Under disk pressure, the Mini's cache service requested a high-urgency purge.
  In the same millisecond, `replayd` stopped its streams. ScreenCaptureKit
  reported `systemStoppedStream` (−3821). Subsequent framebuffer probes reached
  `screensharingd`, but its agent could no longer find the captured display.
  The lock screen logged the user's Return and started authentication after the
  capture had stopped. A framebuffer reply alone cannot establish that
  the host's underlying capture is producing new images. [Apple’s stream error definition](https://developer.apple.com/documentation/screencapturekit/scstreamerror/code/systemstoppedstream)
- A locked display also went to sleep about 30 seconds into an idle session.
  The framebuffer worker logged `wait for display to wake up`. The control
  reader continued receiving requests until the client closed the socket.
  Once an ordinary one-pixel probe goes unanswered, Afar repeats the negotiated
  `SetEncodings` on the same socket. This Mac logged it as viewer activity and
  woke the display. Rust requires a framebuffer reply before enabling input.

The physical control build before the wake change disconnected in the idle
test. The wake change survived three display sleeps in a 135-second observation,
and the lock-screen clock advanced on the iPhone. This wake behavior is a
compatibility observation for this Mac build. In a subsequent run, another
disk purge stopped capture. After the next display wake, the Mac agent detected
the missing stream, started a new one, and received its first frame in under
100 ms. The iPhone then showed the current lock-screen time on the original
connection. A host which continues serving cached pixels can still appear live
until fresh capture resumes. A 390-second physical run retained the socket
through ten display wakes, including a capture restart following a disk purge.
Clearing unused Docker build cache restored approximately
30 GiB of free host disk space, up from 1.35 GiB. A fresh connection stayed
live for a further 310 seconds. The Mini recorded no high-urgency capture purge
or stream-stop error in that window. A scripted swipe on the iPhone then moved
the Mac's actual pointer, independently sampled with Core Graphics on the host.

Raw bandwidth is a separate constraint. On the fresh post-cleanup connection,
the Mini's established port-5900 socket sent 1.49 GB in one measured minute
at the lock screen (about 199 Mbit/s).

The local stall fixture models both a display that requires a repeated
`SetEncodings` and a host that remains silent through recovery. To repeat the
hardware check, run `DesktopConnectionTests/testIdleDesktop` against a
physical-device destination with `TEST_RUNNER_VNC_IDLE_MAC_ADDRESS` and
`TEST_RUNNER_VNC_IDLE_MAC_PEER` (numeric peer and port). The test uses the
saved account only after verifying the peer. `TEST_RUNNER_VNC_IDLE_MAC_SECONDS`
sets the observation window. Optionally set `TEST_RUNNER_VNC_IDLE_MAC_MOVE_POINTER=1`
to send one pointer movement after that window for independent host-side
verification. No console password is submitted.

## What the research establishes

Apple documents High Performance screen sharing, virtual displays, and requirements for its own clients and hosts. This establishes that the product capabilities exist, not a public third-party wire contract or a guarantee that an arbitrary portrait mode will be accepted. [Apple screen-sharing options](https://support.apple.com/en-tm/guide/mac-help/mchl1883115d/mac), [Apple connection guide](https://support.apple.com/en-au/guide/mac-help/-mh14066/mac).

The most detailed source inspected is iShareScreen's experimental protocol description at revision `9ab40d3a3151524f954cff9d6239d891197c1705`. It combines captured traffic, instrumentation, static analysis and a working third-party client. It explicitly contains unresolved fields and behavior. Its RFC-like formatting does not make it an Apple specification or IETF RFC. [Research specification](https://github.com/renegadelink/iShareScreen/blob/9ab40d3a3151524f954cff9d6239d891197c1705/docs/apple_vnc_rfc.md).

| Requested area | Evidence status | Planning consequence |
| --- | --- | --- |
| Login types 33 and 36 | Reference identifies 33 as RSA/SRP with a captured transcript; 36 as direct SRP with capture/framing gaps | Separate authentication handlers; test each independently; type 36 remains a research gate until demonstrated |
| Encrypted records | Reference describes activation/rekey, framing, chained cipher state and validation; repeated rekey has evidence gaps | Explicit record layer and transition state, not a password callback or a generic TLS flag |
| Encodings 1000–1002 and 1011 | Reference identifies vendor still-image codecs; portions of 1002 and 1011 remain incomplete | Register decoders independently and advertise only those Afar can actually decode |
| High Performance HEVC/AAC | Reference implementation describes protected UDP media, codec profiles and recovery | Separate media plane, codec-provider contracts and independent availability/errors |
| Virtual displays | Apple documents the capability; reverse-engineered source describes requests and actual geometry | Request/confirm/reconcile API; arbitrary portrait modes require host testing |
| Horizontal scroll on encrypted input | User-reported behavior; inspected input code uses Apple's encrypted wrapper but explicitly discards horizontal delta | Preserve two-axis intent and investigate the wire mapping; do not claim encrypted transport alone fixes it |

The [LibVNCServer research issue](https://github.com/LibVNC/libvncserver/issues/696) provides additional implementation discussion. Its [authentication PR](https://github.com/LibVNC/libvncserver/pull/698) was open and unmerged when checked; its existence is not evidence that released LibVNCClient supports these paths. No Apple interoperability tests were run for this design.

## Architecture changes

Add an owned Apple session-extension module alongside the base RFB implementation. Keep its wire logic available on every client OS. Platform-specific code supplies codecs, rendering, audio devices and lifecycle information.

```mermaid
flowchart TB
    SESSION[Shared Afar session and capability model]
    APPLE[Apple session negotiation and display control]
    AUTH[Authentication: 30 / 33 / 36]
    RECORD[Apple control records and protected input]
    FB[RFB and Apple framebuffer decoders]
    MEDIA[Media negotiation, SRTP, packet ordering and recovery]
    CODEC[Lower-level HEVC and AAC decoder providers]
    OUTPUT[Surface and timed media presentation contracts]
    SESSION <--> APPLE
    APPLE <--> AUTH
    APPLE <--> RECORD
    RECORD <--> FB
    RECORD <--> MEDIA
    MEDIA <--> CODEC
    FB --> OUTPUT
    CODEC --> OUTPUT
```

A connection may use Apple authentication with ordinary framebuffer delivery, Apple still-image delivery, or separately negotiated media. Do not define a single `apple_supported` Boolean. Report login method, record protection, input features, display features, media mode, actual decoder profile and audio availability independently.

Preserve the generic endpoint protocol choice for RFB/RDP and introduce an Apple session preference within the RFB family. Automatic Apple detection may negotiate supported capabilities but must not relax trust, change the remote display, or silently select weaker authentication.

## 1. Modern Apple authentication

Plan separate type-30 legacy, type-33 RSA/SRP and type-36 direct-SRP handlers. Share reviewed SRP primitives and credential-provider contracts where appropriate, while preserving each method's transcript, framing, proof validation, identity evidence and key derivation. Type 35/Kerberos can occupy a later named capability without delaying the user-requested 33/36 work.

Types 33 and 36 reduce reliance on type 30 if a future host stops offering it. This is resilience planning, not a claim that Apple has announced type-30 removal. Select among methods actually offered, implemented and allowed by policy. A failed proof must not trigger automatic retry with a weaker method.

Type 33's RSA key is not automatically backed by a trusted certificate chain. Model its pin/trust basis explicitly; validate the relevant SRP proofs and bound peer-supplied parameters and KDF work. Keep credentials, proofs and derived wrap keys internal. Type 36 needs its own successful and failing captured sessions before support is advertised. [Authentication evidence](https://github.com/renegadelink/iShareScreen/blob/9ab40d3a3151524f954cff9d6239d891197c1705/docs/apple_vnc_rfc.md#4-authentication).

## 2. Apple's protected control and input paths

“Wraps all traffic after login” is too broad. The reference describes a post-login cleartext initialization/prelude, a switch into encrypted TCP control records, and separately protected UDP media. It also describes an encrypted input-message wrapper within the control path. These must be represented as distinct layers.

The reference reports AES-CBC control records with a SHA-1 trailer rather than TLS or a modern AEAD construction. Afar must reproduce required framing using established primitives, validate it, and report its security properties honestly. An advertised authentication option is not proof that the subsequent record stream uses the named cipher. [Record-layer evidence](https://github.com/renegadelink/iShareScreen/blob/9ab40d3a3151524f954cff9d6239d891197c1705/docs/apple_vnc_rfc.md#6-rekey-and-secure-transport).

The layer needs explicit activation, per-direction cipher/counter state, key epochs, bounded reassembly and rekey handling. A control record is not necessarily a complete framebuffer payload. Serialize outgoing records so input, resize and media setup cannot interleave their cipher state. On malformed protection, close without exposing detailed validation differences to the peer; retain a safe local diagnostic.

Do not send user input or clipboard data before the intended protected path is active. Trust checks that must precede credential release happen during authentication, not after successful login. Reconnect discards old cryptographic state. Repeated-rekey and counter-boundary behavior are release tests, not assumptions copied from incomplete research.

The default strict policy stays strict. If Apple's legacy constructions cannot meet it, expose a named, endpoint-scoped compatibility policy or require an appropriately protected route. Do not silently lower global security to enable Apple features.

## 3. Apple framebuffer encodings

Treat decimal IDs **1000 (`0x3e8`), 1001 (`0x3e9`), 1002 (`0x3ea`) and 1011 (`0x3f3`)** as independently negotiated wire decoders. The reference describes the first three as differing color/quality preprocessors around compression and 1011 as a tile-based image codec. **1011 is not the UDP HEVC stream.** Media-init signaling at 1010 (`0x3f2`) also does not prove media is flowing. [Encoding research](https://github.com/renegadelink/iShareScreen/blob/9ab40d3a3151524f954cff9d6239d891197c1705/docs/apple_vnc_rfc.md#89-apple-still-image-codec-encodings).

Each decoder owns its history and outputs validated canonical surface updates. Handle Apple cursor-cache, display-layout and keyboard metadata alongside pixels. Bound caches and reject unsupported framing rather than guessing how far to skip.

Ship the protected Apple framebuffer path with a tested ordinary encoding where possible, then add vendor codecs as evidence becomes sufficient. In particular, incomplete 1011 command mappings are not a reason to advertise a guessed decoder. Preserve text clarity and actual quality in capabilities; a higher-numbered encoding is not inherently a higher quality guarantee.

## 4. High Performance media

Model the control connection and audio/video datagrams separately. The inspected reference describes HEVC and AAC over SRTP/UDP, with control-channel media negotiation and key distribution. The observed video profile includes HEVC Range Extensions 4:4:4; audio includes AAC-ELD-SBR. Generic “H.265 supported” or “AAC supported” claims are insufficient to choose a decoder. [Media evidence](https://github.com/renegadelink/iShareScreen/blob/9ab40d3a3151524f954cff9d6239d891197c1705/docs/apple_vnc_rfc.md#10-high-performance-and-media-transport).

Afar owns offer/answer state, authenticated packet admission, stream identity, depacketization, timestamp/ordering rules, loss recovery, reference dependencies, synchronization and renegotiation. Lower-level libraries provide SRTP/cryptographic operations and HEVC/AAC decode. Platform providers may supply native decoding, but never interpret Apple control messages.

Design for these cases:

- Control connects but UDP cannot flow. Report media-path failure separately; use a supported framebuffer fallback only when negotiated and consistent with the user's requested display/session semantics. A TCP-only tunnel does not automatically carry this media.
- Video works but audio cannot decode or open an output device. Keep the desktop usable and expose the precise audio failure; no silent disabling.
- Datagram loss, duplication, reordering, late packets, stream changes and key epochs. Keep replay windows and packet histories bounded; reject stale packets from prior epochs.
- Interdependent video tiles/references. Do not assume one independent decoder per network stream; establish dependencies from verified fixtures. Drop presentation work safely, and recover decoder references deliberately.
- Slow decode, thermal pressure or memory pressure. Negotiate a supported lower workload or return a capability/limit error. Do not promise hardware decode on every Pi, GPU or iPhone merely because it supports some HEVC profiles.
- Resize or network transition. Reconcile geometry, media negotiation, keys and decoder configuration without equating every change to a full login/reconnect.

Output timed video-frame leases and audio blocks with explicit format, color, timestamps, geometry generation, media epoch and ownership. Keep a CPU fallback where supported, but do not force every native decoded video frame through a BGRA conversion. Audio playback scheduling, device routing and interruption handling belong to the client; shared timing/recovery policy belongs to Afar.

A media switch is successful only when the chosen path is operational and a coherent frame is ready. A successful offer write is not success. Preserve independent control, video and audio health, with errors such as `apple.media.negotiation_failed`, `media.path_timeout`, `media.decoder_profile_unsupported`, and `media.audio_unavailable`.

## 5. Phone-shaped virtual Mac displays

Separate four actions: selecting an existing remote display, requesting its supported layout change, asking the host to create a session virtual display, and locally zooming/cropping. Only the remote-display actions can change the Mac's desktop geometry.

The client expresses desired logical size, backing-pixel scale, orientation, maximum resource budget and whether a session virtual display is desired. Afar validates the request, sends the Apple exchange, and reports **actual** display identity, dimensions, scale and limitations. Do not assume a portrait request is accepted or that it can be accomplished by swapping width and height fields.

For example, a client might request 430×932 logical points with 860×1864 backing pixels. Those are illustrative values, not verified supported modes. If the host selects another mode, return that actual geometry and a reason where known; the app chooses whether to fit it locally, choose another mode or stop.

The reverse-engineered reference describes display configuration, authoritative layout announcements, and a media re-offer during adaptive-mode resizing. Some fields remain inconsistent or incompletely characterized, so record exact tested behavior per macOS version instead of copying numeric descriptor constants blindly. [Display research](https://github.com/renegadelink/iShareScreen/blob/9ab40d3a3151524f954cff9d6239d891197c1705/docs/apple_vnc_rfc.md#7-display-configuration-and-display-selection), [media resize research](https://github.com/renegadelink/iShareScreen/blob/9ab40d3a3151524f954cff9d6239d891197c1705/docs/apple_vnc_rfc.md#109-dynamic-resolution-in-media-mode).

Treat a resize as a transaction: requested → host layout observed → media/decoder updated if needed → first coherent frame → applied. Serialize ambiguous in-flight requests, coalesce newer intent, and reject input mapped to obsolete geometry. Timeout can mean outcome unknown; reconcile before another request. Rotation, split view and the software keyboard must not trigger a storm of remote display changes.

Expose whether the connection shares the console or uses another session, what happens to physical screens, and what can be observed about display ownership/lifetime. Do not infer privacy, blanking or invisibility from “virtual.” On disconnect or process death, the host may retain session state; promise removal only where the protocol and tests prove it. Reconnect discovers actual state rather than blindly creating another display.

Requesting a virtual display from Apple's existing server is client functionality. It does **not** require Afar to become a Mac server. If testing proves the needed portrait mode unavailable through the protocol, a separately installed helper is a different, explicit product decision—not an invisible dependency or an automatic switch to building a host.

## 6. Horizontal scroll and richer input

Keep horizontal and vertical deltas, units, modifiers and event phase in the shared input model. A client reports gesture intent; the Apple backend chooses the verified wire representation. Report discrete-wheel-only versus smooth-scroll support separately.

The encrypted-input requirement is a hypothesis to test. The inspected [iShareScreen input controller](https://github.com/renegadelink/iShareScreen/blob/9ab40d3a3151524f954cff9d6239d891197c1705/src/isharescreen/proxy/input.py) uses Apple's protected pointer wrapper while ignoring horizontal delta. It therefore cannot establish either horizontal support or that encryption is the sole condition. Wrapping ordinary VNC input may be insufficient.

Compare native-client traces and behavior in horizontal scroll views across named macOS builds, both directions, simultaneous diagonal input, modifiers and gesture phases. Until reproduced, expose `input.horizontal_scroll = unavailable/unverified`, rather than silently rotating deltas or injecting Shift as an undocumented substitute. If emulation is offered later, make it an explicit client choice with known limitations.

Text typing is separately specified in [TEXT_INPUT.md](TEXT_INPUT.md). Maintain per-host/per-input-source evidence for Unicode keysyms and select a tested remote-layout fallback when needed; an Apple login or encrypted input wrapper does not establish Unicode insertion support. Finalized dictation and saved-password typing use the same library planner, with secret classification preserved throughout password input.

## Delivery within the Apple expansion

Start this work as soon as Afar has a usable Rust framebuffer path and a Mac host to try. Pick the smallest increment that unlocks the next Mac experience.

| Afar experience | Rust work and evidence for that increment |
| --- | --- |
| Sign in to one named Mac configuration and use its desktop. | Target one offered method, initially type 33, with the trust checks, record protection, framebuffer and input that host requires. Show live pixels and a working click in Afar, and handle a rejected identity or login. Retain the existing type 30 app path during migration. |
| Fit the remote Mac desktop to the iPhone. | Request one virtual display mode on an eligible host. Present the host-confirmed dimensions, verify a tap lands on its target, and handle a clamped or rejected request. If the host requires media for this mode, test the smallest working video path first. |
| Connect to another Mac configuration or use a missing control. | For a host requiring type 36, verify its distinct login path through to a live desktop. For a host needing a vendor encoding, add that decoder and verify its displayed pixels. For horizontal scrolling, demonstrate the gesture in a real remote horizontal view. Each is a separate increment driven by the observed gap. |
| Watch a live High Performance video session, then hear remote audio when enabled. | Deliver video for one supported host/client codec profile with bounded recovery and a visible outcome when UDP is blocked. Add audio in a separate increment with playback, mute and interruption handling. Expand profiles and platforms against actual clients. |

Record each supported combination against the [Apple acceptance checks](VALIDATION.md#apple-extension-acceptance-gates). Carry the relevant checks into macOS beta testing as features land.

Apple wire details remain Afar-owned Rust logic. The reference project declares AGPL-3.0-or-later, so it is currently research evidence, not a chosen dependency or permission to transplant code into a differently licensed Afar. Preserve provenance and compatible licensing for any selective adaptation. The preview implements the first RSA-SRP and HEVC profile. Broader authentication methods, audio and the full compatibility matrix remain design targets.
