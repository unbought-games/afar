# Hosting as a separate possible extension

Hosting means running software on the computer being viewed or controlled. It is not required merely to use Afar as a client on Windows, iOS, macOS or Linux. The owner has not selected host/server support as a requirement; this document preserves a future path and explains the extra scope.

The approved first major extension, [Apple Screen Sharing](APPLE.md), connects to Apple's existing host service. Requesting that service to create a session virtual display is a client capability and does not expand Afar into a host implementation. If a required display mode later needs a locally installed Mac helper, scope that helper explicitly; it is not implied by this design.

## Shared pieces and separate responsibilities

Reuse protocol message definitions, pixel formats, bounded codecs, security primitives, resource-accounting utilities, diagnostics and compatible test fixtures. Add distinct server state machines; a server is not a client engine with its inputs reversed.

| Future Afar host library | Platform host application |
| --- | --- |
| Server handshake, authentication exchange and per-client protocol state | Service lifecycle, permissions, install/update and listen-address configuration |
| Encoding, damage tracking, cursor publication and per-viewer backpressure | Screen/window capture and native graphics/codec integration |
| Structured remote input and authorization checks | Approved OS input injection and limitations of the active desktop |
| Hooks for identity, authorization and session admission | User accounts/pairing, consent UI, unattended-access policy and secret storage |
| Session limits, rate limits, revocation and audit events | Local status, stop/revoke controls and operational audit storage |

Do not put screen capture, input injection or host privileges in the viewer dependency graph. Host codecs may need encoders where the viewer only needs decoders. Keep these features independently buildable.

Each viewer has its own negotiated format, compression state and update history. A slow viewer must not block all viewers or force unlimited history retention. Shared capture surfaces are possible, but protocol caches, input ownership, authorization and quotas remain per session.

Define attended versus unattended access, view-only versus control permission, simultaneous controllers, exclusive-session requests and what happens on lock/logout. Reject unauthorized input and clipboard/file actions on the host; a client-side view-only switch is not a server authorization boundary.

## Platform constraints

- **Windows:** input injection and access to secure/elevated desktops require explicit design. Ordinary `SendInput` is restricted by integrity levels and does not provide universal control. [Microsoft API documentation](https://learn.microsoft.com/windows/win32/api/winuser/nf-winuser-sendinput).
- **macOS:** capture and control require the relevant platform APIs and user permissions. Capture API availability must be checked against the chosen OS minimum; permission revocation is a normal runtime event. [Apple capture documentation](https://developer.apple.com/documentation/ScreenCaptureKit).
- **Linux/Pi:** X11, Wayland compositors and portal implementations differ. Portal ScreenCast and RemoteDesktop expose distinct capabilities and consent/lifecycle rules; hosting cannot be assumed to work identically on every desktop or headless installation. [RemoteDesktop portal](https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.portal.RemoteDesktop.html), [ScreenCast portal](https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.portal.ScreenCast.html).
- **iOS/iPadOS:** screen broadcasting and controlling arbitrary other applications are separate capabilities. Capture documentation is not evidence of a general remote input-injection API. Treat whole-device interactive hosting as uncommitted and require proof using supported APIs and the intended distribution route; do not promise parity with a desktop host. [Apple ReplayKit](https://developer.apple.com/documentation/ReplayKit), [capture documentation](https://developer.apple.com/documentation/ScreenCaptureKit).

## Additional product work

An internet-accessible hosting product may also need device enrollment, key rotation/revocation, rendezvous/NAT traversal, relays, abuse controls, updates and recovery after reboot. These are independently operated systems, not automatic consequences of implementing RFB. Direct LAN/tunnel operation can remain useful without them.

If hosting becomes a goal, first select one desktop OS and an attended, user-approved session model. Validate capture, input authorization, local stop/revoke and per-viewer resource limits before adding unattended access or more host platforms. This is a proposed sequence, not authorization to implement it now.
