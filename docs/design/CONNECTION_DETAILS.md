# Connection interoperability, measurements and endpoint helpers

Design/research update: November 22, 2026. These are requirements and source findings, not live connection results.

## VeNCrypt: method support and protection policy

Implement VeNCrypt 0.2 negotiation and retain the offered subtype list and rejection reasons in redacted diagnostics. Keep subtype framing distinct from protection policy. [Community protocol reference](https://github.com/rfbproto/rfbproto/blob/master/rfbproto.rst#vencrypt).

| Subtype | Meaning | Afar design |
| --- | --- | --- |
| 256 Plain | Username/password exchange with no TLS supplied by this subtype | Implement; default allowed only inside an explicitly verified protected outer route |
| 257 TLSNone, 258 TLSVnc, 259 TLSPlain | Legacy anonymous-TLS variants with respective user-auth modes | Recognize and report; unsupported by the chosen rustls backend; no automatic Plain downgrade |
| 260 X509None | Certificate-based TLS without RFB user authentication | Implement where policy explicitly permits no additional user auth |
| 261 X509Vnc | Certificate-based TLS plus legacy VNC authentication | Implement, preserving the legacy credential limitations |
| 262 X509Plain | Certificate-based TLS plus username/password | Implement and prefer over unprotected/anonymous alternatives where applicable |

Plain (256) is different from X509Plain (262). Plain does not perform a TLS upgrade; certificate variants must complete the subtype-specific acknowledgment and TLS handshake before credentials. Test partial reads/writes and exact upgrade boundaries. Never send credentials speculatively before subtype selection/acceptance.

An authenticated outer tunnel can protect Plain, but a loopback destination, RFC1918 address, CGNAT address or “VPN-looking” hostname cannot establish that protection. Record how the route identity/protection was established. Direct unprotected Plain remains blocked by the default policy; a deliberately configured compatibility exception must expose credential/desktop exposure, not silently inherit authorization from address class.

Self-signed certificates fit endpoint-scoped pinning/TOFU, with explicit first-use trust and changed-key handling. However, pinning requires an actual verifier implementation: accepting a specific pinned key/certificate while still validating TLS handshake signatures and approved certificate properties. Some generated certificates are CA-style self-signed certificates that rustls's default path verifier does not accept as leaf certificates. Test this concrete case, including hostname/IP mismatch, expiry and pin rotation; do not implement TOFU as a global accept-all verifier. [Rustls feature/verification caveats](https://github.com/rustls/rustls/blob/main/rustls/src/manual/features.rs).

Anonymous TLS is not self-signed X.509 TLS. Changing certificate validation or crypto-provider configuration does not by itself add the missing anonymous TLS handshake/cipher support. Keep rustls as the primary backend. Only add a separately isolated lower-level compatibility backend if a required deployment demonstrably lacks an acceptable X.509/protected-tunnel route; expose its security and packaging costs. Do not build custom TLS or silently disable authentication.

For a concrete dependency check, rustls 0.23.35's inspected ring TLS 1.2 suite definitions are authenticated ECDHE-RSA/ECDHE-ECDSA suites, not anonymous suites. Recheck the exact selected release/provider before implementation; an enum containing an anonymous algorithm identifier does not imply implemented negotiation support. [Cipher suite source](https://github.com/rustls/rustls/blob/v/0.23.35/rustls/src/crypto/ring/tls12.rs).

### PiKVM finding

At KVMD revision `b989e05cc8beb1993e3bdd3a6d19dea4410cab14`, the source defaults configure TLS ciphers and X.509 certificate/key paths. The normal authenticated VeNCrypt handler offers Plain 256, X509Plain 262 when certificate configuration exists, and TLSPlain 259 when TLS is enabled. It does not require the client to select anonymous TLS. [Default configuration](https://github.com/pikvm/kvmd/blob/b989e05cc8beb1993e3bdd3a6d19dea4410cab14/kvmd/apps/_scheme.py), [negotiation implementation](https://github.com/pikvm/kvmd/blob/b989e05cc8beb1993e3bdd3a6d19dea4410cab14/kvmd/apps/vnc/rfb/__init__.py).

Conclusion: **rustls does not inherently rule out PiKVM's default configured route**. Select X509Plain and validate the actual certificate using the intended trust policy. An installation that removes X.509 configuration and offers only anonymous TLS or unprotected Plain needs a configuration/tunnel/compatibility decision. A source default is not proof that the files exist or that every installed firmware uses this configuration. Test real released PiKVM images and record offers, TLS versions and certificates.

### Raspberry Pi OS finding

The Raspberry Pi UI WayVNC `pios` branch at `f7afe126ab3b31039a0849412d233b2a8b591a44` ships authentication/PAM enabled plus TLS certificate/private-key and RSA-key paths. Its generation script creates a self-signed X.509 certificate. [Packaged config](https://github.com/raspberrypi-ui/wayvnc/blob/f7afe126ab3b31039a0849412d233b2a8b591a44/pios-control/etc/wayvnc/config), [key generation](https://github.com/raspberrypi-ui/wayvnc/blob/f7afe126ab3b31039a0849412d233b2a8b591a44/pios-control/usr/sbin/wayvnc-generate-keys.sh).

NeatVNC's inspected VeNCrypt implementation at `c39f8d4d813feda44ebf983dedd71ca67ff20420` advertises X509Plain, not anonymous TLS. This revision is separate from any particular Pi OS package pin, so verify the installed version as part of the release ledger. [VeNCrypt source](https://github.com/any1/neatvnc/blob/c39f8d4d813feda44ebf983dedd71ca67ff20420/src/auth/vencrypt.c).

Conclusion: **the inspected Pi OS packaging uses certificate-based TLS rather than an anonymous-only default**. Its RSA-AES alternative is a separate protocol capability and is not implemented by choosing rustls. Older images, X11/RealVNC setups and user overrides require separate profiles. Validate the generated certificate and actual advertised methods on the exact image; never recommend disabling authentication merely to connect.

## Short check-ins: time to first frame

Define monotonic milestones for every attempt: operation accepted, DNS complete, route/socket connected, trust/auth complete, first pixel received, first coherent usable surface ready, and first frame presented by the application. Record the connection and attempt generation with each milestone.

- **Time to first usable frame:** connect-operation acceptance to a valid current-generation surface usable for display. For a partial initial desktop, report valid-region coverage explicitly; a cursor-only or metadata update does not qualify as a desktop frame. The initial full-refresh completion is a separate milestone if progressive presentation is allowed.
- **Time to first presented frame:** acceptance to the client's presentation acknowledgment. Leave it unavailable if the client does not report presentation; library decode completion is not screen presentation.
- **Time to interaction readiness:** acceptance to the point where input is permitted by state/security, independently of frame readiness.
- Keep total wall time including credential/trust interaction and separately accumulated active connection time. Do not hide a slow sign-in behind a metric that silently subtracts it.

Distinguish cold connection, saved trusted-profile connection, warm in-process connection and reconnect; aggregate attempt-level and end-to-end timings separately. Include failure/cancellation rates and censored timeouts alongside successful p50/p95/p99. Report peer resolution, encoding, security path, network scenario and device class. Performance targets are set only after a reproducible baseline, not invented as achieved numbers.

For quick check-ins, do not block the first usable desktop on optional clipboard, audio or telemetry setup. Start a permitted framebuffer path before optional media only where the negotiated Apple/session semantics allow it. Cached thumbnails are stale content and must never satisfy first-live-frame timing or enable input. Do not weaken trust checks or retain passwords indefinitely for a faster benchmark.

## Connection health and latency estimates

Return an estimate with method, sample count, timestamp/age, confidence, smoothing window and whether it includes server processing or frame wait. “Unknown” and “stale” are valid states; a static desktop is not poor connectivity. Publish path health, frame age, decode backlog and display freshness separately.

**Preferred: negotiated Fence echo.** Promote Fence from a distant optimization into the baseline health work. Advertise it, wait for the server's support indication, then send a bounded opaque nonce with Request and no unnecessary blocking flags. Time completed transport submission to receipt/validation of the matching echo, retaining local queue time separately. This is an application round-trip estimate including server handling, not one-way network latency. Rate-limit probes, allow one outstanding sample and stop on suspend/disconnect. [Fence semantics](https://github.com/rfbproto/rfbproto/blob/master/rfbproto.rst#clientfence).

**Without Fence: framebuffer request-response observations.** Track the issue time and completion of outstanding update requests. Incremental requests may wait indefinitely for screen changes; report their elapsed duration as update-response time, not network RTT. Multiple outstanding requests, spontaneous updates or continuous-update mode make correspondence ambiguous because RFB provides no request ID. Mark those samples unusable for latency rather than selecting an arbitrary response.

For an optional low-cost active estimate, use a small non-incremental refresh only when ordinary requests are drained, continuous updates are inactive, and the peer profile supports useful correspondence. Timestamp send completion, update-header arrival, first pixel and completion separately. Even then the estimate includes capture/encode/scheduling and remains heuristic; label it `refresh_response`, low confidence, not ping. Do not switch continuous-update modes or repeatedly request full frames just to keep a green indicator. A timeout means no fresh sample unless other evidence establishes connection failure.

Optional transport providers may expose OS TCP RTT; Apple media can expose suitable RTCP-based timing where the peer supports it. These are additional separately labeled measurements, not universal APIs or interchangeable with input-to-photon delay. Do not send synthetic keypresses to measure latency. A default active probing budget can start at one sample per five seconds while visible, with slower idle sampling and an explicit force-refresh command; calibrate it for battery and server cost.

## Endpoint parsing for fast launch

The [Rust endpoint parser](../../rust/afar/src/lib.rs) accepts a host and optional port from the Connect form or a `vnc://` link through the [Swift binding](../../Apple/Shared/Endpoint.swift). Links open a review form. The following contract includes future options beyond this first increment. [Current app baseline](README.md#current-app-baseline)

Provide pure `vnc://` parse/validate/canonicalize helpers based on RFC 7869, plus a separate legacy display-number parser. Parsing produces a connection request and structured warnings/errors; it performs no DNS, connection, trust acceptance or secret lookup. The default URI port is 5900; `vnc://host:1` denotes port 1, not display 1. [URI definition](https://www.rfc-editor.org/rfc/rfc7869.html).

Support hostnames, bracketed IPv6, valid ports and carefully bounded percent decoding. A hostless URI may be syntactically parseable but yields incomplete configuration, never an implicit localhost connection. Do not expand shell/environment expressions. Define scoped-link-local and trailing-slash compatibility handling explicitly rather than relying on a generic URL parser's accidental behavior.

Known fields such as connection-name and username are hints. Query-supplied security, tunnel and fingerprint settings are untrusted proposals constrained by the saved profile and caller policy. Recognize unsupported security-significant parameters and return a clear unsupported-policy result; never silently ignore them while making a weaker connection. Bound lengths and reject malformed escapes, control characters and conflicting duplicate fields.

Deprecated userinfo requires an explicit compatibility policy. Password-bearing userinfo or query parameters are rejected by default; an explicit one-time import path extracts them into secret storage without retaining/logging the original URI. Canonical display/share strings exclude credentials. Parse errors also redact them. A link cannot overwrite a trusted profile/pin or silently cause stored credentials to be sent to a new host. The app registers the URL scheme and chooses launch UI; Afar supplies safe interpretation.

## Address facts for warnings

Classification and trust are independent. Report requested hostname, resolved candidates and actual connected peer, with logical target and tunnel/gateway hops kept separate. Classify IPs using maintained special-purpose address data; do not label everything outside RFC1918 as public.

| Class | Examples/handling |
| --- | --- |
| Loopback | IPv4 127/8, IPv6 ::1; does not prove who controls a forwarding service |
| Private/local | RFC1918 IPv4 and IPv6 ULA; distinguish link-local 169.254/16 and fe80::/10 with scope |
| Shared-address/possible overlay | 100.64.0.0/10; expose a Tailscale-range hint, not a verified Tailscale connection |
| Public/global | Globally routable address according to current registry semantics; not proof of internet reachability |
| Special/invalid destination | Unspecified, multicast, documentation, reserved and other special ranges; classify separately and reject inappropriate connect destinations |
| Unresolved/mixed | No address yet, or DNS candidates span classes; preserve that ambiguity |

Tailscale uses the shared CGNAT IPv4 range and an IPv6 ULA prefix, but other networks can use the same address space and Tailscale supports address-pool variations. A confirmed-Tailscale signal requires an optional platform/provider observation, with provenance and freshness. A range match alone cannot claim tailnet membership, encryption or authorization. [Tailscale address documentation](https://tailscale.com/docs/reference/reserved-ip-addresses), [pool configuration](https://tailscale.com/docs/reference/ip-pool).

Normalize IPv4-mapped IPv6 before classification. Re-evaluate each DNS result, selected connection candidate, redirect and reconnect to handle mixed answers and changed resolution. A `.local` suffix or cached private answer does not establish the current peer class. Bind trust to intended identity, not address class; subnet routers and tunnels may make the network path differ from the logical address.

Afar returns warning facts such as public destination plus unprotected transport, shared-range-but-unverified-overlay, first-use identity, or hostname/address disagreement. Clients choose presentation; private/Tailscale-looking addresses never suppress necessary trust or credential-exposure policy.
