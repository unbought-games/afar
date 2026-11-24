# Afar library design

This is a proposed contract, not Rust API syntax. Names illustrate responsibilities and remain changeable. The agreed implementation boundary is: Afar owns remote-desktop behavior; established dependencies supply lower-level facilities.

The contracts below describe the intended architecture. Introduce each part of the API when an Afar client uses it in the [product build order](README.md#what-order-to-build-this-in).

## 1. Architecture

Expose a single `afar` entry point. Organize by responsibility internally; separate crates only where dependency isolation, bindings, or independent reuse justify it. A single library need not be a single file, crate, thread, or runtime.

```mermaid
flowchart TB
    APP[Native application: interface and OS integration]
    API[Afar public session API and language bindings]
    SESSION[Session lifecycle, policy, errors and capabilities]
    RFB[Owned RFB client engine]
    APPLE[Owned Apple session extensions]
    RDP[Future owned RDP client engine]
    MEDIA[Surfaces, damage, cursor and input semantics]
    DRIVER[Runtime and transport driver]
    LOW[Networking, TLS, crypto and codec libraries]
    APP <--> API
    API <--> SESSION
    SESSION <--> RFB
    RFB <--> APPLE
    APPLE <--> MEDIA
    APPLE <--> DRIVER
    SESSION <--> RDP
    RFB <--> MEDIA
    RDP <--> MEDIA
    RFB <--> DRIVER
    RDP <--> DRIVER
    DRIVER <--> LOW
```

| Boundary | Owns | Does not own |
| --- | --- | --- |
| Public session model | Commands, immutable snapshots, events, operation results | Widgets, windows, dialogs, app navigation |
| Session controller | State transitions, cancellation, retry budgets, security policy enforcement | OS lifecycle detection or persistent storage |
| Protocol engine | Wire framing, negotiation, protocol authentication exchanges, extensions and quirks | Socket creation, certificate UI, platform keychain access |
| Display/input model | Surface contents, ordered updates, cursor data, normalized input and key state | GPU devices, touch gestures, native keyboard event capture |
| Runtime/transport driver | DNS, connection attempts, timers, scheduling, partial reads/writes and TLS transitions | Choosing which host the user wants or saving credentials |
| Platform adapter | Network/lifecycle signals, trust and credential providers, optional native codec hooks | Protocol parsing or per-platform retry implementations |
| Bindings | Language-safe ownership, cancellation and error translation | A second implementation of connection behavior |

Dependencies point toward shared contracts and pure protocol modules. Shared modules do not import UI frameworks or platform-specific protocol variants. Applications never parse wire messages.

Use a **sans-I/O core**: state machines consume bytes, commands, elapsed time, and external-operation results; they produce outgoing bytes, events, and requests for services. The driver performs I/O. Inject monotonic time, randomness, transport completion and trust decisions so tests can reproduce failures. Real cryptographic randomness must come from a secure provider, never a deterministic test default.

Provide one supported asynchronous driver, provisionally Tokio, and an advanced externally driven interface. Do not make every application author assemble a networking stack. Bindings may use an explicitly owned background runtime; Rust applications may supply an existing runtime. Neither mode initializes process-global logging, signal handlers, or global cryptographic policy.

Transport upgrades occur at protocol-defined byte boundaries. Preserve already-buffered bytes and transfer ownership to the new TLS/security layer exactly once; never let the previous parser read encrypted traffic. Support cancellation and partial writes during the transition. A reliable byte stream is enough for the first RFB scope, but the first major Apple extension already needs a protected control connection plus separately protected media datagrams. Keep the reliable-stream boundary narrow. Introduce a distinct datagram capability with the first Afar media session that uses it.

This division is supported by [IronRDP's architecture](https://github.com/Devolutions/IronRDP/blob/79e763a04dc9b22962559d33bdce074d08cf4c84/ARCHITECTURE.md) and [rustls's I/O separation](https://docs.rs/rustls/latest/rustls/). It is an architectural precedent, not a decision to wrap their remote-desktop engines.

## 2. Public contracts

### Session configuration

Separate immutable connection identity from changeable preferences:

- Endpoint: explicit protocol, hostname/IP, port, and an optional route through a tunnel or gateway. Preserve the intended remote identity even when connecting through localhost.
- Security policy: acceptable protections and authentication methods, trust-source selection, and narrowly scoped compatibility exceptions.
- Credentials: references to a provider, not passwords embedded in a URL or a serializable profile.
- Limits: framebuffer size, total memory, queue sizes, decode work, clipboard bytes, connection deadlines, and retry budget.
- Preferences: view-only, quality, bandwidth, update cadence, clipboard direction, and desired display layout.
- Compatibility profile: named, versioned deviations supported by evidence.

Endpoint parsing must distinguish an explicit port from VNC display-number shorthand. Support bracketed IPv6 and scoped link-local addresses. Do not discover the protocol by sending credentials to a guessed service.

Provide pure `vnc://` URI helpers and separate DNS/connected-address classification, specified in [CONNECTION_DETAILS.md](CONNECTION_DETAILS.md). Return public/private/loopback/link-local/shared-address facts, including a possible-Tailscale range hint distinct from verified overlay identity. URI parameters cannot override saved trust or authorize weaker security.

### Commands and results

Commands include connect, disconnect, cancel an operation, answer a challenge, send input, type text, type a secret, release pressed inputs, request refresh, request remote layout, set preferences, offer/request clipboard content, and report platform lifecycle changes. Text typing is a first-class shared operation with preflight, strategy selection, pacing and partial-delivery reporting; see [TEXT_INPUT.md](TEXT_INPUT.md).

Every accepted operation has an ID and a defined completion. Results distinguish **accepted locally**, **written to the connection**, **confirmed by the peer**, **rejected**, and **outcome unknown** where relevant. A successful socket write does not prove a remote click took effect. Cancellation cannot undo a message already sent.

Unsupported operations return a reason. No silent no-ops for resize, clipboard, text entry, or view-only violations. Disconnect is idempotent; termination cancels outstanding operations and completes them once.

### Events and snapshots

Publish state changes, authentication/trust challenges, capability changes, display availability, cursor changes, clipboard offers, operation results, errors, and statistics. A snapshot includes current state, effective security, negotiated capabilities, display generation, and the last terminal reason.

Also publish remote keyboard-lock state, text-strategy support evidence, connection milestones and qualified latency estimates. A client may acknowledge first presentation to measure actual time to display; decode-ready and presented are different milestones. Remote lock state includes unknown/stale states and never defaults silently to off.

Each event carries a session ID, connection-attempt generation, and sequence number. Challenges additionally have a unique challenge ID and expiry. Reject responses from an earlier attempt; a late password dialog must never authenticate a different connection.

A subscriber receives a snapshot and sequence boundary atomically before later events. Lifecycle and operation events are ordered and bounded. If a consumer cannot keep up, report a consumer-overload failure through a reserved terminal slot and the queryable snapshot; do not silently lose authentication or disconnect events. Statistics and display notifications may coalesce under their separate rules.

One serialized controller owns mutable session state. Expensive decoding may use workers, but results commit in protocol order and carry their generation. Callback delivery never holds engine locks. Applications dispatch UI changes onto their own UI thread.

### Capabilities

A capability is more than a Boolean. Represent its support, negotiated availability, permission/policy status, parameters, and unavailable reason. Distinguish unsupported by Afar, unsupported by the peer, not yet known, disabled by policy, denied, and temporarily unavailable.

Capabilities cover display resizing, virtual-display creation and limits, monitor layout, cursor shape, two-axis scroll/input forms, clipboard formats/directions, Apple media/audio profiles and future transfer channels. Treat RFB extension advertisement as an offer rather than proof of acceptance; use the extension's actual confirmation rules. Keep Apple authentication method, control protection, display capabilities and active media mode independent: one does not prove the others.

Preserve protocol-specific settings in typed, versioned extension modules. A small common API should not flatten RDP channels or vendor-specific RFB authentication into misleading universal features. Unknown diagnostic fields are preservable; arbitrary unknown wire messages are not necessarily skippable.

## 3. Protocol scope and compatibility

The initial target is an owned RFB client. RFB 3.3, 3.7 and 3.8 differ in handshake behavior; implement explicit version paths. Raw pixels are mandatory interoperability support. Do not treat a version banner as a trustworthy product identity. [RFB baseline](https://www.rfc-editor.org/rfc/rfc6143.html).

The table groups compatibility targets for successive app increments. Each release claims the subset exercised by its clients.

| Area | VNC capabilities to grow into | Further capabilities as clients need them |
| --- | --- | --- |
| Pixels | Raw, CopyRect, Tight, ZRLE; validated true-color formats and byte order | Other encodings justified by compatibility fixtures |
| Desktop | Initial dimensions, DesktopSize, cursor shape/hotspot | ExtendedDesktopSize and client resize, multi-monitor topology |
| Interaction | Key events, library text/secret typing, pointer/buttons/wheel, bell, explicit view-only; negotiated QEMU/VMware LED state | Broader layout profiles, extended physical keys, relative input, extra buttons, richer touch |
| Clipboard | Bounded legacy text with explicit encoding limitations | Negotiated Unicode/extended clipboard and richer formats |
| Authentication | None and classic VNC under explicit protection policy; VeNCrypt X509None/X509Vnc/X509Plain and protected-route Plain (256) | Apple types 30/33/36 in the first major extension; other mechanisms as named profiles |
| Transports | TCP and externally provided reliable streams; TLS where negotiated | Managed SSH, WebSocket adapters, proxies and gateways |
| Efficiency/health | Correct incremental update scheduling, bounded decode queues, first-frame milestones, negotiated Fence echo and qualified request-response observations | Continuous updates and further adaptive tuning after interoperability work |

The first Rust-backed network session must have a usable authenticated, encrypted route. Target VeNCrypt 0.2 X509Vnc/X509Plain with certificate verification, X509None where policy permits no user authentication, and subtype Plain (256) within an explicitly approved protected outer route. Plain (256) supplies no TLS itself; it is distinct from X509Plain. Anonymous TLS remains explicitly unsupported by the primary rustls backend. [CONNECTION_DETAILS.md](CONNECTION_DETAILS.md) records the PiKVM and Pi OS source findings, TOFU verifier requirements and no-downgrade behavior.

RFB's extension ecosystem includes differing resize semantics, cursor forms, and authentication mechanisms. The [community protocol specification](https://github.com/rfbproto/rfbproto/blob/3e750973cfce804d2885e6c44127dc5727f1a211/rfbproto.rst) is the reference for these mechanisms. Implement and advertise only the exact combinations tested. Raw remains acceptable even when not explicitly requested. Unknown encodings with unknown framing require a structured disconnect, not speculative skipping.

Maintain a quirk registry. Each entry records evidence, affected server/version/configuration, exact deviation, activation condition, security effect, regression fixture, and removal condition. Auto-enable only safe, well-evidenced behavior. Product banners alone must never enable weakened authentication, unchecked lengths, or trust bypass. Expose active quirks in diagnostics.

Resizing must follow each negotiated extension's rules: a layout-only change differs from a framebuffer-size change, and legacy DesktopSize behavior varies. A timeout on a resize does not prove rejection; reconcile the observed layout before retrying. Keep this logic in Afar, not in every renderer.

**Extension order: Apple Screen Sharing first; RDP later.** [APPLE.md](APPLE.md) defines the first expansion: an Apple-specific session layer around RFB, independently selected authentication, record protection, vendor encodings, virtual-display negotiation, protected input and optional HEVC/AAC media over UDP. This is cross-platform client protocol logic, not code restricted to a macOS build. A Windows or Linux Afar viewer should also be able to use the Apple profile when its local codec capabilities allow it.

Keep initial framebuffer dimensions and connection state extensible. Add requested versus actual logical/backing geometry with remote display selection. Add independent control/media health, codec capabilities and presentation timestamps when a client presents timed media. Track generation changes wherever stale frames or input can reach the app.

RDP remains an eventual target after the Apple extension. Validate the abstraction with multi-stage TLS/CredSSP authentication, server redirection, independent virtual channels, monitor changes, and session reconnection. Own that engine too; study IronRDP and FreeRDP rather than making their public APIs Afar's contract. RDP support is a substantial separate project, not an extra encoding toggle.

## 4. Authentication, trust and security

Treat four things separately: transport confidentiality, peer identity, user authentication, and session authorization. Report an effective-security record containing each, plus the selected method, protocol version, trust basis, exceptions, and protected route segments.

An encrypted gateway connection authenticates the gateway; it does not automatically authenticate or encrypt the gateway-to-host leg. A caller-supplied stream is not automatically trusted. Its provider must supply an explicit protection/identity attestation, marked as caller asserted where Afar cannot verify it.

The current [RFB authentication module](../../rust/afar/src/rfb/auth/mod.rs) selects one allowed method on the admitted stream. Its pending challenge owns the wire state. The session exposes the peer address and selected login method for confirmation, and accepts a matching response once. The Apple clients explicitly allow classic VNC and prefer Apple account login when both are offered. A failed handshake terminates that attempt. The original Rust and C start functions retain their Apple-only policy.

Additional RFB methods belong in this negotiation layer. The VNC challenge response can also be used inside a future VeNCrypt subtype after the required TLS upgrade and trust checks. Route admission, desktop decoding and native credential storage have separate owners.

### Policy

- Default to verified identity and encrypted desktop traffic before credentials or session data are sent.
- Allow weaker compatibility only through an explicit, endpoint-scoped policy; report it on every connection. A private LAN address is not proof of a protected connection.
- Evaluate offered mechanisms against policy and implementation support; never select the first offered method or automatically fall back after a certificate/authentication failure.
- A modern TLS library may not support historical anonymous cipher suites used by some VNC configurations. Report that exact incompatibility. Do not weaken TLS globally to make a legacy mode connect.
- Classic VNC authentication has an eight-byte password limitation and does not encrypt the desktop stream. Report the legacy constraint before using credentials that would be truncated; do not silently claim full-password protection. [RFB security definition](https://www.rfc-editor.org/rfc/rfc6143.html#section-7.2.2).
- Protect RDP credentials before delegation if RDP is added. Do not equate TLS setup alone with safe credential delegation. [Microsoft CredSSP description](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-rdpbcgr/8e11581d-094f-461a-9fde-ba51af90cf8b).

### Challenge flow

The engine identifies required fields and emits a structured challenge. The application obtains credentials from its secure store or native UI and answers once. Methods may require username/domain/password, a certificate key operation, multiple challenge rounds, or an external identity-provider flow. This models future needs without claiming every method is implemented.

Keep credentials out of ordinary strings where possible, serialization, debug formatting, and event history. Limit lifetime and zeroize owned secret buffers; foreign-language copies and OS crash dumps remain an integration concern. Key operations should use opaque providers where a platform key cannot be exported. Stop automatic retries on credential rejection or account-lockout evidence.

A password typed into the remote application remains a secret even after conversion into input events. Propagate secret classification into derived keysyms, modifier/event queues and serialized pending writes; zeroize owned buffers and exclude the operation from input traces and payload logging. A text-typing API must not bypass credential protection by routing a saved password through an ordinary unclassified string.

Trust providers support system trust, explicit private roots, and approved pins. Bind stored trust to intended endpoint, identity, and method—not just the TCP destination. A changed key/certificate is distinct from first use. Never convert a verification failure to a global accept-all verifier. If policy allows an exception, scope it to the exact peer evidence, endpoint, and validity period and re-evaluate the connection before sending secrets.

The app chooses the trust prompt and persistence UI; Afar supplies verifiable facts and enforces the resulting policy. Server-supplied text is untrusted and cannot prescribe UI buttons, links, or actions.

Apple's private record layer is not TLS. Model its negotiated protection and identity evidence separately, including any legacy constructions and compatibility policy. The Apple input wrapper is another protocol concern, and SRTP media uses separate key/counter state. Require an audited, explicit Apple security profile before enabling it; do not label it modern authenticated encryption merely because traffic is encrypted. Details and evidence limits are in [APPLE.md](APPLE.md).

### Threat and privacy boundaries

Assume a hostile server, compromised relay, malformed image, and slow or buggy consumer. Validate dimensions, arithmetic, lengths, decompression expansion, cursor sizes, cumulative allocations and processing work before allocation or decode. Rust memory safety alone does not bound CPU or memory use.

Default clipboard automation and future file/device redirection to off. Keep direction-specific permissions. Recording/screenshots are explicit application actions; no background capture, telemetry service, credential persistence, or account system is required by the library.

## 5. Connection lifecycle and recovery

Use a public state snapshot with a detailed phase: idle, connecting, awaiting interaction, initializing, active, interrupted, retry scheduled, suspended, disconnecting, or closed. Connection phases identify DNS, route/tunnel, socket, protocol negotiation, TLS, authentication, and initial display separately. Include which phase an interaction will resume.

```mermaid
stateDiagram-v2
    [*] --> Idle
    Idle --> Connecting: connect
    Connecting --> AwaitingInteraction: credentials or trust needed
    AwaitingInteraction --> Connecting: valid response
    Connecting --> Initializing: authenticated
    Initializing --> Active: coherent initial display
    Active --> Interrupted: transport failure
    Interrupted --> RetryScheduled: eligible and within budget
    RetryScheduled --> Connecting: new attempt
    Interrupted --> Closed: terminal failure
    Active --> Suspended: application suspend policy
    Suspended --> Connecting: resume with new attempt
    Active --> Disconnecting: user disconnect
    Disconnecting --> Closed
```

The diagram is simplified: cancel/disconnect can terminate any nonterminal state, connection phases can fail, and suspension can happen during setup. Closed is terminal for that session handle; a later explicit connection creates a new session. Automatic reconnect creates new attempts within an interrupted session before it reaches Closed.

Connection readiness and display readiness are separate. An authenticated socket does not mean a usable desktop has arrived. Track first-display progress and surface validity. During interruption, retain the last valid frame only as stale presentation data; gate input until the new session is ready.

### Retry policy

Use a configurable budget, exponential backoff, jitter, attempt cap and elapsed-time cap. A proposed foreground default is a one-second initial delay, doubling toward a 30-second cap with jitter, at most eight attempts and two minutes elapsed, whichever expires first. Reset only after a stable active interval, provisionally 30 seconds; briefly connecting must not reset an endless failure loop.

| Failure | Default behavior |
| --- | --- |
| Temporary transport loss or transient resolver failure | Bounded retry while foreground/eligible |
| Explicit OS offline/suspended state | Pause attempts; retain a visible reason; reconsider on resume/network change |
| Connection refused or timeout | Bounded retry for an interrupted session; clear immediate diagnosis for initial connection |
| Credentials rejected, account locked, authentication method unsupported | Stop; require corrected credentials/configuration |
| Certificate mismatch, changed pin, policy violation | Stop; require an explicit trust/configuration decision |
| Malformed messages, decompression/resource limit, consumer overload | Close with structured reason; do not repeatedly reconnect to reproduce the failure |
| Server rejection or clean remote closure | Do not assume transient failure; classify only from available evidence |
| User disconnect/cancel | Close and cancel all scheduled retries |

Backend errors may not reveal whether a host is asleep, a firewall dropped traffic, or a permission was denied. Report what is known; attach possible causes as suggestions, not asserted diagnoses.

Each reconnect creates fresh protocol, compression, negotiated capability and framebuffer state. Revalidate identity and policy, then obtain a complete initial display. Do not promise the same remote OS session or preserve an incremental pixel baseline across a new RFB connection.

Never replay queued clicks, key presses, pasted text, clipboard contents, file operations, or power actions. Fail their outstanding operations or report uncertain delivery. Local preferences can be reapplied; side effects require fresh intent. Release locally tracked pressed inputs best-effort before a live connection closes; after abrupt loss report that remote release cannot be guaranteed. Reconcile using protocol-specific facilities only when available.

RDP has a distinct auto-reconnect-cookie mechanism. If implemented later, keep its secret state inside the RDP engine, with expiry and identity checks; do not generalize it into a promise of transparent resume for VNC. [Microsoft reconnection specification](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-rdpbcgr/e729948a-3f4e-4568-9aef-d355e30b5389).

Silence on a static desktop is not failure. Separate handshake deadlines, stalled in-progress-message deadlines, negotiated liveness probes, TCP keepalive and UI inactivity. Network-path notifications are hints, not proof the existing connection works. Avoid invented heartbeat messages.

## 6. Errors and diagnostics

Use stable machine-readable codes with structured fields, an optional sanitized cause chain, and a conservative recovery classification. Error records carry phase, scope, session/attempt/operation IDs, transport/protocol codes when known, safe parameters, retry eligibility and suggested action IDs. Localize through client resources; provide a plain fallback description. Never make clients parse an English string to decide whether to reconnect.

Distinguish command rejection, recoverable channel failure, connection interruption, and terminal session failure. Preserve the first causal failure and attach cleanup failures rather than replacing it with “channel closed.”

| Example code | What the client can communicate | What it must not infer |
| --- | --- | --- |
| `transport.connect_timeout` | “Could not reach this address before the connection timed out.” | The computer is definitely off |
| `auth.rejected` | “The server rejected the supplied credentials.” | The password specifically was wrong, unless confirmed |
| `security.no_acceptable_method` | “This server offers no sign-in method allowed by this connection's policy.” | The server is broken |
| `trust.identity_changed` | “The server identity differs from the saved identity.” | It is necessarily an attack or harmless maintenance |
| `protocol.unsupported_encoding` | “The server sent a display encoding this client cannot handle.” | A retry will resolve it |
| `resource.framebuffer_limit` | “The remote desktop exceeds this client's configured display limit.” | RAM is exhausted |
| `operation.outcome_unknown` | “The connection ended before the operation could be confirmed.” | The operation did not happen |
| `platform.local_network_denied` | “Local-network access is disabled for this app.” | Use this code without reliable OS evidence |

Include redacted diagnostics: versions, enabled features, platform/architecture, negotiated methods, route protection, active quirks, limit hits, timings, bytes, queue pressure, decode time and retry history. Exclude passwords, auth tokens, reconnect cookies, keystrokes, clipboard, pixel payloads and certificate private keys. Hostnames, usernames and desktop titles are privacy-sensitive and should be omitted or pseudonymized by default.

Optional packet traces require a separate explicitly enabled diagnostic path and retention policy; normal debug logging must remain safe. Dependency logs must obey the same policy. Do not upload reports automatically.

## 7. Display pipeline and backpressure

Afar owns protocol decode state and canonical surface contents. The renderer receives pixel surfaces, damage regions, topology and separate cursor data. It should not implement Tight, interpret CopyRect, or know RFB resize quirks.

Define surface ID, connection generation, layout generation, frame sequence, dimensions, stride, pixel format/byte order, color interpretation, alpha semantics and damage. Offer a portable owned CPU buffer baseline, provisionally BGRA8 with opaque desktop alpha and explicit cursor alpha. A format label must describe bytes, not an ambiguous native-endian integer. Report unavailable color metadata rather than inventing HDR or wide-gamut fidelity.

Snapshots/tiles are immutable while leased. Afar cannot overwrite a buffer a client or GPU upload still reads. Use a bounded pool and explicit release; leases survive session close until released. Limit exported leases and count their memory in the shared budget. Stop exporting new frames when the consumer holds the allowance; never let a slow app force unbounded allocation.

The decoder applies all dependent protocol updates in order, including overlapping CopyRect and compression-stream history. Drop or coalesce **presentation notifications**, not arbitrary wire rectangles. Keep one pending latest-frame notification. Damage since the last acknowledged presentation is unioned; if that history exceeds its bound or a generation changes, give the renderer a full current snapshot. A skipped frame's most recent damage alone is insufficient.

If decode cannot keep up, reduce requested update cadence/quality where supported and apply transport backpressure with bounded buffers. A server can ignore preferences; enforce hard local limits. If recovery requires discarding protocol state, reconnect/resynchronize explicitly. Keep control, challenge, and close handling responsive under large display updates through bounded work slices.

Local scheduling cannot make a message overtake earlier bytes on a single ordered connection. Distinguish local responsiveness from unavoidable protocol/network head-of-line delay; never solve it by skipping undecoded dependent bytes.

The Apple expansion requires timed video frames and optional platform-native decoder output alongside the portable CPU surface baseline. Define ownership, synchronization, format/color metadata, and fallback without requiring a BGRA copy of every decoded video frame. The protocol layer still owns media negotiation, depacketization and recovery; a native codec provider does not parse Apple wire messages. Do not promise zero-copy across arbitrary FFI bindings. Measure copies and memory bandwidth first. A 3840×2160 BGRA8 frame is about 31.6 MiB; three full buffers consume about 94.9 MiB before compressed data, decoder workspaces, or GPU copies.

## 8. Input, clipboard and optional channels

Preserve physical-key intent, logical keys and committed text as distinct inputs. The platform adapter interprets native events/IME; Afar owns a real text-to-keystrokes planner/executor. It supports Unicode keysyms, verified remote-layout fallback, modifiers/pacing, per-server support evidence, cancellation and secret payloads. An explicit per-operation clipboard-and-paste strategy is available when permitted, with additional permission for secrets. [TEXT_INPUT.md](TEXT_INPUT.md) defines these contracts. Baseline VNC cannot confirm arbitrary application text insertion; results distinguish emitted input from verified effect. No hidden clipboard writes, guessed substitutions or automatic replay after partial typing.

The application chooses shortcut routing, gestures, pointer capture, scrolling and touch-as-trackpad versus direct pointing. Afar validates remote coordinates and layout generation, handles protocol button masks and tracks pressed keys/buttons. Supply optional shared coordinate-transform helpers so clients can correctly map zoom, pan, rotation and monitor arrangement without imposing a UI.

Focus loss, renderer destruction, view-only activation and lifecycle suspension trigger release/reset behavior. Preserve press/release order. Coalesce absolute pointer motion only when it does not cross button transitions or drag semantics; relative deltas must accumulate rather than collapse to a final position. Bound input queues and reject overload explicitly. Never delay input indefinitely behind stale frames.

Clipboard uses direction-specific permission, format negotiation, bounded offers and explicit reads/writes. Handle legacy encoding honestly, normalize only documented wire requirements, prevent echo loops, and gate unsolicited content. Reconnection does not automatically paste the current system clipboard.

For hypervisor input, normalize negotiated QEMU LED State (`-261`) and VMware LED State (`0x574d5668`) into reported Caps Lock, Num Lock and Scroll Lock values, with known bits, source, time and connection generation. Their payload formats differ; use separate bounded decoders and ignore reserved bits. Remote reports inform layout-based typing and client indicators. Physical LED synchronization is an optional platform behavior, not a mandatory global keyboard mutation or a reason to send lock-key feedback loops. Invalidate state on reconnect and report unknown when the peer supplies no observation. [LED extensions](https://github.com/rfbproto/rfbproto/blob/master/rfbproto.rst#qemu-led-state-pseudo-encoding).

Apple media/audio, and later file transfer and device channels, need independent capabilities, permissions, resource budgets, backpressure and errors. A channel failure need not kill the desktop if protocol framing permits isolation. Audio is part of the first major Apple extension, not the initial generic VNC promise. Do not silently discard unsupported horizontal input or missing audio; expose an unavailable capability and a useful reason.

## 9. Bindings and maintenance

Provide an idiomatic Rust API and a compact foreign-language boundary with opaque handles, versioned data records and explicit retain/release semantics. Evaluate UniFFI for Swift control/event bindings and a small C ABI for other native clients or efficient pixel-buffer access. The binding choice must pass Swift concurrency and frame-copy measurements; generated bindings alone do not solve lifecycle correctness. [UniFFI Swift guide](https://mozilla.github.io/uniffi-rs/next/swift/overview.html).

Specify which calls may occur concurrently, how callbacks are scheduled, shutdown completion, cancellation across FFI, and the lifetime of outstanding buffers. No Rust unwinding crosses a foreign ABI. Malformed remote input must return a typed error rather than panic. A caught internal panic means a poisoned/closed session, not permission to continue with corrupted state; process-aborting failures cannot be made recoverable by a wrapper.

Version the Rust API, foreign ABI and diagnostic schema deliberately. Additive fields and unknown future error codes must have safe fallbacks. Publish a supported compiler/OS/architecture matrix, feature combinations, dependency policy and security-reporting process. Compiling for iOS or ARM is evidence of buildability, not tested interoperability or acceptable performance.
