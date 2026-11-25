# Text typing as a library operation

The November 22, 2026 library design calls for a shared typing engine. It covers clipboard text (idea #7), saved passwords (#13), international text (#16), and committed dictation (#17). The current Swift app uses an ASCII-oriented keyboard and passes Unicode scalars to the Rust keysym mapper. [Keys.swift](../../Apple/Shared/Keys.swift), [current app baseline](README.md#current-app-baseline)

## Contract and ownership

Provide a text-typing operation and a secret-typing variant sharing one planner/executor. The input is an owned UTF-8 payload or secret handle, a connection/input-target generation, and explicit options: strategy, remote-layout profile, modifier policy, pacing, control-character policy, deadline and clipboard permission. Names here describe contracts, not finalized Rust signatures.

The application acquires clipboard contents, a password from secure storage, or finalized dictation. Afar validates and plans the text, chooses permitted protocol representations, schedules key-down/key-up events, tracks synthetic modifiers, handles cancellation and reports progress/outcome. Speech recognition and local clipboard reads remain application responsibilities.

Default to key events. Clipboard-and-paste is a separately authorized strategy, never an invisible consequence of calling text typing. Both operations require an active, input-enabled session and the selected security policy. Typing a password additionally requires the secret-input policy's approved protected route.

| Operation input | Default behavior |
| --- | --- |
| Ordinary text | Preserve exact Unicode sequence; preflight supported conversion; type with bounded pacing |
| Secret text | Same conversion, secret memory/queue handling, no payload telemetry, clipboard prohibited unless separately allowed |
| Clipboard text | Read locally only when requested by the app; then type through the same engine |
| Dictation | Accept finalized segments with operation IDs; do not transmit changing interim transcripts |

Do not append Return, submit a form, expand escapes, interpret markup, normalize Unicode, transliterate or change keyboard layout implicitly. A newline, Tab, carriage return, NUL or other control character needs explicit handling: literal-text-only requests reject control characters; an explicit key-action policy may map approved newline/Tab values to Return/Tab with a declared CRLF rule. Passwords default to literal text without submit actions.

## Conversion strategies

### Unicode and legacy keysyms

Use the X11/RFB keysym convention: printable ASCII/Latin-1 use their ordinary keysyms; valid Unicode scalars outside that range can use `0x01000000 + code_point`. Where a verified peer requires a legacy keysym mapping, use a reviewed mapping table. Do not send UTF-8 bytes or UTF-16 surrogate halves as keys. A character press is followed by its release, including repeated identical characters. [XKB keysym conventions](https://xkbcommon.org/doc/current/group__keysyms.html), [RFB KeyEvent](https://github.com/rfbproto/rfbproto/blob/master/rfbproto.rst#keyevent).

Preserve combining marks, variation selectors and multi-code-point graphemes. Their wire representation does not guarantee that the remote application will compose them as intended. Treat emoji/ZWJ sequences and scripts requiring composition as explicit compatibility cases; do not describe Unicode transport support as universal IME support.

Logical Unicode keysyms normally express the intended character without adding Shift just because it is uppercase. Layout-based synthesis is different: it must generate the modifier/key sequence required by the actual remote layout. Keep these paths separate to avoid double transformations.

### Layout-based fallback

The planner can map text through a known remote keyboard layout/input source into key sequences, including Shift, AltGr/Option and validated dead-key/compose sequences. Use a physical-key extension where the peer supports it, otherwise a tested keysym sequence for that server. Layout knowledge must describe the remote interpretation, not assume that the viewer's keyboard matches it.

Each layout profile records source, version, supported characters, lock-state dependencies, compose behavior and available protocol representation. Ship a small tested set, then expand. Do not invent a universal reverse mapping for every OS/IME. If characters cannot be represented, return a preflight failure or select an explicitly permitted clipboard strategy before emitting any text. Do not silently replace characters with `?` or use application-specific Unicode-entry shortcuts without an explicit profile.

Check the entire finite payload before sending its first key. This prevents half a password being typed before discovering an unmappable character. Keep validation passes and bounded incremental generation separate so a long string does not require a huge duplicate keystroke array. Streaming dictation commits each bounded finalized segment as its own operation.

## Per-server support evidence

Expose `text_input.unicode_keysyms` as unknown, verified-working, known-incompatible, or mixed/limited, with evidence source, tested character coverage, server/profile identity, remote input-source ID, scope and observation time. Distinguish a known interoperability profile from a user override or an explicit test observation.

Baseline RFB has no general acknowledgment that a Unicode character was inserted successfully. A successful write, Fence response or framebuffer update cannot establish that fact. Do not silently probe by typing into the user's focused application or infer success by OCR. A nonsecret diagnostic test in a user-selected field can collect confirmation explicitly.

macOS should have named compatibility profiles and a configurable strategy preference; do not assume all macOS versions, login paths and input sources behave identically. Apple input-source changes and OS/server updates invalidate relevant evidence. Keep any persistent profile with the intended endpoint/identity rather than only its mutable IP address. The application chooses whether to persist evidence; Afar supplies versioned records.

When Unicode support is known incompatible, choose the verified layout route or explicitly authorized clipboard route. When unknown, report that status and follow the caller's declared policy; strict secret entry may require a verified route or a deliberate override. No auto-retry of the whole string under another strategy after emission begins.

## Modifiers, pacing and interruption

Serialize synthetic text with other input. The safe default waits for tracked physical modifiers/buttons to be released and rejects or cancels when conflicting user input arrives. Track which modifiers the operation pressed; release those on success, cancellation and recoverable errors. Never release or restore user-held modifiers blindly. Any policy that temporarily neutralizes held modifiers must define ownership and restoration and opt in explicitly.

Use remote Caps/Num/Scroll Lock observations when available; unknown LED state is not “off.” Do not toggle lock keys or switch the remote input source merely to make a mapping work. If required state is unknown, select another valid strategy or report the requirement. Layout/input-source change during an operation pauses/cancels with partial-delivery status and revalidation; no automatic start-over.

Pacing has separate configurable key-down duration, inter-key delay, modifier-settle delay, maximum events per second and queue budget. Include ordinary-desktop and conservative KVM/firmware profiles as tunable presets, calibrated by tests rather than asserted universal timings. Enforce maximum paste/text size and execution deadline. Never accelerate into an unbounded burst after a stalled transport resumes.

Bind an operation to a connection generation and the app's local focus/target token. Remote focus can change independently and may be unobservable; report that limitation. Losing local focus, going view-only, disconnecting, suspending, switching target or receiving conflicting input cancels remaining output. Best-effort release synthetic keys while the connection is usable. A reconnect never resumes old text, passwords or modifier plans.

## Explicit clipboard-and-paste fallback

This permission covers a transaction, not ongoing clipboard synchronization:

1. Preflight text encoding, clipboard capability and permission, remote paste shortcut/profile, and secret eligibility before changing anything.
2. Deliver text to the remote clipboard through the negotiated mechanism. Keep the local OS clipboard untouched unless the application separately asks to use it.
3. Wait for delivery/acceptance evidence if the extension provides it. Baseline clipboard writes are not acknowledged as application-ready; expose that uncertainty and use a configured settle delay only as a documented heuristic. A Fence response is not proof of pasteboard readiness or paste completion.
4. Send the explicitly selected paste chord, such as Command-V for a verified Mac profile. Do not guess a universal shortcut: terminals and applications differ.
5. Report clipboard-written, paste-sent and outcome-unknown states distinctly. Abort before the paste chord if transmission or permission fails. If any typing already occurred, require a new caller decision rather than pasting the full string and duplicating it.

Clipboard restoration/clearing is best effort only when the negotiated API permits it safely. Reading the old clipboard needs separate permission; it may itself contain secrets. Baseline RFB lacks an atomic compare-and-restore operation and often lacks readback, so do not overwrite a newer user clipboard value or claim guaranteed cleanup. Report retention as unknown where necessary.

For secret typing, clipboard fallback defaults off even if ordinary text may use it. A separate per-operation allowance must acknowledge remote clipboard/history exposure. The generic ban on hidden clipboard writes remains intact: the selected strategy is observable and explicitly permitted.

## Secret propagation and outcomes

Secret classification follows the payload through the planner, code points, keysyms, temporary strings, serialized key messages, pending writes and optional paste buffers. Zeroize Afar-owned mutable buffers on completion, cancellation and error; avoid duplicating secrets into non-zeroizing collections. Zeroize any bounded derived-event buffers too. Prefer streaming key generation over retaining a complete password-shaped event history.

No password, character, keysym sequence, payload hash, debug dump, trace span field or clipboard body may enter logs, diagnostics or crash breadcrumbs. Raw input tracing/recording must exclude secret operations, even if diagnostic mode is enabled. General telemetry should not expose secret lengths or timing/progress detail; an explicitly held operation handle may report minimal private progress required by its caller. All text payload logging remains off by default, not just passwords.

The foreign-language contract must document temporary-copy lifetime and accept secret containers/handles where possible; Rust cannot erase an immutable Swift string held by the caller. OS/TLS buffers, the remote application, remote clipboard managers and server-side logging are outside Afar's erasure guarantee. Zeroization is a local-memory measure, not encryption of transmitted keys or proof of a password field's identity.

Results distinguish rejected-before-send, fully-emitted-unconfirmed, canceled-before-send, canceled-after-partial-emission and failed-with-uncertain-delivery. Report attempted progress separately from server-confirmed action; normally there is no character-level confirmation. No automatic rollback with Backspace, no retry after reconnect, no assumed deletion from the remote application. A typed password uses the same honest outcome model as ordinary text.

Suggested error codes include `text.unsupported_character`, `text.remote_layout_required`, `text.unicode_unverified`, `text.modifier_conflict`, `text.input_source_changed`, `text.clipboard_not_authorized`, `text.paste_readiness_unknown`, and `text.partial_delivery`. Error parameters must not reveal secret characters or positions through public diagnostics.

## Required tests

Cover Latin-1, Cyrillic, CJK, combining marks, non-BMP scalars, emoji sequences, invalid foreign UTF-16, repeated characters, US/German/French layouts, AltGr/Option, dead keys, unknown lock state and input-source changes. Test explicit newline/Tab policy, physical/synthetic modifier conflicts, bounded pacing, long text, cancellations at every key boundary and partial writes.

Exercise macOS profiles, a Unicode-friendly server and a KVM/firmware profile. Confirm real remote text, not just encoded packets. Test clipboard fallback denial, unsupported encoding, wrong/unavailable paste profile, delayed clipboard processing and newer remote clipboard content during cleanup. Verify that dictation revisions do not resend already committed text.

Use synthetic secret canaries to audit logs, errors, tracing, queues, allocator-owned buffers where inspectable and FFI cleanup paths. The demo/test peer can verify exactly received events but cannot replace real-server input tests.
