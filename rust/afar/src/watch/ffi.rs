use super::*;
use std::{
    ffi::{CStr, c_char},
    ptr,
};
use zeroize::Zeroizing;

// Swift owns one opaque handle and serializes every call on its main actor.
#[unsafe(no_mangle)]
unsafe extern "C" fn afar_desktop_connect(host: *const c_char, port: u16) -> *mut WatchSession {
    unsafe { start(host, port, WatchSession::connect) }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn afar_desktop_connect_with_local_cursor(
    host: *const c_char,
    port: u16,
) -> *mut WatchSession {
    unsafe { start(host, port, WatchSession::connect_with_local_cursor) }
}

#[repr(C)]
#[derive(Default)]
struct AfarCursor {
    width: u16,
    height: u16,
    hotspot_x: u16,
    hotspot_y: u16,
    pixels: *mut u8,
    hidden: bool,
}

#[unsafe(no_mangle)]
unsafe extern "C" fn afar_desktop_take_cursor(handle: &WatchSession, out: *mut AfarCursor) -> bool {
    if out.is_null() {
        return false;
    }
    let Some(shape) = handle.take_cursor() else {
        return false;
    };
    let cursor = match shape {
        crate::apple::CursorShape::Hidden => AfarCursor {
            hidden: true,
            ..Default::default()
        },
        crate::apple::CursorShape::Arrow => AfarCursor::default(),
        crate::apple::CursorShape::Image(image) => AfarCursor {
            width: image.width,
            height: image.height,
            hidden: false,
            hotspot_x: image.hotspot.0,
            hotspot_y: image.hotspot.1,
            pixels: Box::into_raw(image.bgra.clone().into_boxed_slice()).cast::<u8>(),
        },
    };
    unsafe { out.write(cursor) };
    true
}

#[unsafe(no_mangle)]
unsafe extern "C" fn afar_desktop_free_cursor(cursor: AfarCursor) {
    if !cursor.pixels.is_null() {
        let len = usize::from(cursor.width) * usize::from(cursor.height) * 4;
        unsafe {
            drop(Box::from_raw(ptr::slice_from_raw_parts_mut(
                cursor.pixels,
                len,
            )))
        };
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn afar_desktop_connect_with_control(
    host: *const c_char,
    port: u16,
    control: bool,
) -> *mut WatchSession {
    unsafe {
        start(host, port, |endpoint| {
            WatchSession::start_mode(
                endpoint,
                control,
                ConnectionProfile::Automatic {
                    local_cursor: false,
                },
            )
        })
    }
}

#[unsafe(no_mangle)]
extern "C" fn afar_desktop_prefer_size(handle: &WatchSession, w: u16, h: u16, bw: u16, bh: u16) {
    if bw <= 2880
        && bh <= 2880
        && let Some(mode) = crate::apple::Geometry::new((w, h), (bw, bh))
    {
        *handle.shared.preference.lock().unwrap() = Some(mode);
    }
}

#[unsafe(no_mangle)]
extern "C" fn afar_desktop_uses_video(handle: &WatchSession) -> bool {
    handle.shared.host_key.lock().unwrap().is_some()
}

#[unsafe(no_mangle)]
unsafe extern "C" fn afar_watch_start(host: *const c_char, port: u16) -> *mut WatchSession {
    unsafe { afar_desktop_start(host, port, false) }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn afar_desktop_start(
    host: *const c_char,
    port: u16,
    control: bool,
) -> *mut WatchSession {
    unsafe { afar_desktop_start_with_auth(host, port, control, 0) }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn afar_desktop_start_with_auth(
    host: *const c_char,
    port: u16,
    control: bool,
    policy: i32,
) -> *mut WatchSession {
    let policy = match policy {
        0 => AuthPolicy::AppleAccountOnly,
        1 => AuthPolicy::PreferAppleAllowVncPassword,
        _ => return ptr::null_mut(),
    };
    unsafe {
        start(host, port, |endpoint| {
            WatchSession::start_with_auth(endpoint, control, policy)
        })
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn afar_desktop_start_high_performance(
    host: *const c_char,
    port: u16,
    control: bool,
) -> *mut WatchSession {
    unsafe {
        start(host, port, |endpoint| {
            WatchSession::start_high_performance(endpoint, control)
        })
    }
}

unsafe fn start(
    host: *const c_char,
    port: u16,
    open: impl FnOnce(Endpoint) -> io::Result<WatchSession>,
) -> *mut WatchSession {
    if host.is_null() || port == 0 {
        return ptr::null_mut();
    }
    let Ok(host) = unsafe { CStr::from_ptr(host) }.to_str() else {
        return ptr::null_mut();
    };
    open(Endpoint {
        host: host.to_owned(),
        port,
    })
    .map(|session| Box::into_raw(Box::new(session)))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
unsafe extern "C" fn afar_watch_status(
    handle: &WatchSession,
    detail: *mut c_char,
    capacity: usize,
) -> i32 {
    unsafe { afar_watch_status_report(handle, detail, capacity, ptr::null_mut(), 0) }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn afar_watch_status_report(
    handle: &WatchSession,
    detail: *mut c_char,
    capacity: usize,
    diagnostic: *mut c_char,
    diagnostic_capacity: usize,
) -> i32 {
    let status = {
        let state = handle.shared.state.lock().unwrap();
        let diagnostics = match state.status {
            Status::Closed(_) | Status::AwaitingRetry(_) => state.diagnostic.as_deref(),
            _ => None,
        };
        unsafe { write_text(diagnostic, diagnostic_capacity, diagnostics) };
        state.status.clone()
    };
    let (code, text) = match status {
        Status::Connecting => (0, None),
        Status::ConfirmPeer(prompt) => {
            let mut text = prompt.peer.to_string();
            if let Some(pin) = *handle.shared.host_key.lock().unwrap() {
                use std::fmt::Write;
                text.push_str("\nSHA-256 ");
                for byte in pin {
                    write!(text, "{byte:02x}").unwrap();
                }
            }
            (1, Some(text))
        }
        Status::Authenticating => (2, None),
        Status::WaitingForScreen => (3, None),
        Status::Live => (4, None),
        Status::Checking => (6, None),
        Status::Retrying => (7, None),
        Status::AwaitingRetry(s) => (8, Some(s)),
        Status::WaitingForVideo => (
            9,
            Some(
                "Waiting for video from the Mac. Check its display and the UDP network path."
                    .into(),
            ),
        ),
        Status::Closed(s) => (5, Some(s)),
    };
    unsafe { write_text(detail, capacity, text.as_deref()) };
    code
}

unsafe fn write_text(detail: *mut c_char, capacity: usize, text: Option<&str>) {
    if !detail.is_null() && capacity > 0 {
        let text = text.unwrap_or("").as_bytes();
        let n = text.len().min(capacity - 1);
        unsafe {
            ptr::copy_nonoverlapping(text.as_ptr(), detail.cast(), n);
            *detail.add(n) = 0;
        }
    }
}

#[unsafe(no_mangle)]
extern "C" fn afar_desktop_login_method(handle: &WatchSession) -> i32 {
    match handle.status() {
        Status::ConfirmPeer(prompt) => prompt.method as i32,
        _ => 0,
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn afar_watch_confirm(
    handle: &mut WatchSession,
    username: *const c_char,
    password: *const c_char,
) -> bool {
    if username.is_null() || password.is_null() {
        return false;
    }
    let (Ok(user), Ok(pass)) = (
        unsafe { CStr::from_ptr(username) }.to_str(),
        unsafe { CStr::from_ptr(password) }.to_str(),
    ) else {
        return false;
    };
    handle.confirm(Credentials {
        username: user.into(),
        password: Zeroizing::new(pass.into()),
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn afar_watch_confirm_vnc_password(
    handle: &mut WatchSession,
    password: *const c_char,
) -> bool {
    if password.is_null() {
        return false;
    }
    let Ok(password) = unsafe { CStr::from_ptr(password) }.to_str() else {
        return false;
    };
    handle.confirm_login(LoginResponse::VncPassword(Zeroizing::new(password.into())))
}

#[repr(C)]
struct AfarFrame {
    width: u16,
    height: u16,
    pixels: *mut u8,
    length: usize,
    token: u64,
}
#[unsafe(no_mangle)]
extern "C" fn afar_watch_take_frame(handle: &WatchSession) -> AfarFrame {
    match handle.take_frame() {
        Some(f) => AfarFrame {
            width: f.width,
            height: f.height,
            length: f.pixels.len(),
            token: f.token,
            pixels: Box::into_raw(f.pixels).cast(),
        },
        None => AfarFrame {
            width: 0,
            height: 0,
            length: 0,
            token: 0,
            pixels: ptr::null_mut(),
        },
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn afar_watch_free_frame(frame: AfarFrame) {
    if !frame.pixels.is_null() {
        unsafe {
            drop(Box::from_raw(ptr::slice_from_raw_parts_mut(
                frame.pixels,
                frame.length,
            )));
        }
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn afar_watch_free(handle: *mut WatchSession) {
    if !handle.is_null() {
        unsafe {
            drop(Box::from_raw(handle));
        }
    }
}

#[unsafe(no_mangle)]
extern "C" fn afar_desktop_move(handle: &WatchSession, x: u16, y: u16) -> bool {
    handle.send_input(Input::Move(x, y))
}

#[unsafe(no_mangle)]
extern "C" fn afar_desktop_button(
    handle: &WatchSession,
    x: u16,
    y: u16,
    button: u8,
    down: bool,
) -> bool {
    handle.send_input(Input::Button { x, y, button, down })
}

#[unsafe(no_mangle)]
extern "C" fn afar_desktop_key(handle: &WatchSession, keysym: u32, down: bool) -> bool {
    handle.send_input(Input::Key { keysym, down })
}

#[unsafe(no_mangle)]
extern "C" fn afar_desktop_release(handle: &WatchSession) -> bool {
    handle.send_input(Input::Release)
}

#[unsafe(no_mangle)]
extern "C" fn afar_desktop_scroll(handle: &WatchSession, x: u16, y: u16, direction: u8) -> bool {
    let direction = match direction {
        0 => Wheel::Up,
        1 => Wheel::Down,
        2 => Wheel::Left,
        3 => Wheel::Right,
        _ => return false,
    };
    handle.send_input(Input::Scroll { x, y, direction })
}

#[unsafe(no_mangle)]
extern "C" fn afar_text_keysym(scalar: u32) -> u32 {
    char::from_u32(scalar).and_then(text_keysym).unwrap_or(0)
}

#[repr(C)]
struct AfarNal {
    width: u16,
    height: u16,
    bytes: *mut u8,
    len: usize,
    source: u32,
    time: u32,
    order: u16,
    end: bool,
    single_image: bool,
    token: u64,
}
#[unsafe(no_mangle)]
extern "C" fn afar_video_take_nal(session: &WatchSession) -> AfarNal {
    if let Some((n, (width, height), token)) = session.take_video_nal() {
        let len = n.bytes.len();
        AfarNal {
            width,
            height,
            bytes: Box::into_raw(n.bytes.into_boxed_slice()).cast(),
            len,
            source: n.ssrc,
            time: n.timestamp,
            order: n.order,
            end: n.end_of_picture,
            single_image: n.single_image,
            token,
        }
    } else {
        AfarNal {
            width: 0,
            height: 0,
            bytes: ptr::null_mut(),
            len: 0,
            source: 0,
            time: 0,
            order: 0,
            end: false,
            single_image: false,
            token: 0,
        }
    }
}
#[unsafe(no_mangle)]
unsafe extern "C" fn afar_video_free_nal(n: AfarNal) {
    if !n.bytes.is_null() {
        unsafe { drop(Box::from_raw(ptr::slice_from_raw_parts_mut(n.bytes, n.len))) }
    }
}
#[unsafe(no_mangle)]
extern "C" fn afar_desktop_activity(session: &WatchSession, active: bool) {
    session.observe_activity(active)
}
#[unsafe(no_mangle)]
extern "C" fn afar_desktop_background(session: &WatchSession, background: bool, seconds: i32) {
    session.observe_background(
        background,
        u64::try_from(seconds).ok().map(Duration::from_secs),
    );
}
#[unsafe(no_mangle)]
extern "C" fn afar_desktop_retry(session: &WatchSession) -> bool {
    session.retry()
}
#[unsafe(no_mangle)]
extern "C" fn afar_desktop_path_changed(session: &WatchSession, online: bool) {
    session.observe_path(online)
}
#[unsafe(no_mangle)]
extern "C" fn afar_desktop_reason(session: &WatchSession) -> u8 {
    session.reason() as u8
}
#[unsafe(no_mangle)]
extern "C" fn afar_video_refresh(session: &WatchSession) {
    let mut s = session.shared.state.lock().unwrap();
    if matches!(
        s.status,
        Status::Live | Status::Checking | Status::WaitingForScreen | Status::WaitingForVideo
    ) {
        session.shared.invalidate(&mut s, Reason::ScreenStalled);
    }
}
#[unsafe(no_mangle)]
extern "C" fn afar_video_decoded(
    session: &WatchSession,
    token: u64,
    width: u16,
    height: u16,
) -> bool {
    session.video_decoded(token, (width, height))
}
#[repr(C)]
struct AfarPresentation {
    visit: u8,
    total_ms: u64,
    user_ms: u64,
    ready_ms: u64,
}
#[unsafe(no_mangle)]
extern "C" fn afar_desktop_presented(
    session: &WatchSession,
    token: u64,
    timing: &mut AfarPresentation,
) -> bool {
    if !session.presented(token) {
        return false;
    }
    let Some(p) = session.presentation() else {
        return false;
    };
    *timing = AfarPresentation {
        visit: p.visit as u8,
        total_ms: p.elapsed.as_millis() as u64,
        user_ms: p.interaction.as_millis() as u64,
        ready_ms: p.ready.as_millis() as u64,
    };
    true
}
