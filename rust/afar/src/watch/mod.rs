//! Interactive and view-only remote desktop sessions.
use crate::rfb::auth;
pub use auth::{AuthPolicy, Credentials, LoginMethod, LoginResponse};
mod desktop;
mod ffi;
mod high_performance;
mod input;
mod recovery;
pub use input::{Input, Wheel, text_keysym};
use recovery::Recovery;
pub use recovery::{Presentation, Reason, Visit};
pub(crate) mod route;

use crate::{Endpoint, error_report::ErrorReport};
use std::{
    future::Future,
    io,
    sync::{Arc, Mutex},
    time::Duration,
};
use tokio::sync::oneshot;
#[derive(Clone, PartialEq, Eq, Debug)]
pub struct LoginPrompt {
    pub peer: std::net::SocketAddr,
    pub method: LoginMethod,
}
pub struct Frame {
    pub token: u64,
    pub width: u16,
    pub height: u16,
    pub pixels: Box<[u8]>,
}
#[derive(Clone, PartialEq, Eq, Debug)]
pub enum Status {
    Connecting,
    ConfirmPeer(LoginPrompt),
    Authenticating,
    WaitingForScreen,
    Live,
    Checking,
    Retrying,
    AwaitingRetry(String),
    WaitingForVideo,
    Closed(String),
}
struct State {
    recovery: Recovery,
    status: Status,
    diagnostic: Option<String>,
    frame: Option<Frame>,
}
impl State {
    fn failure_message(&mut self, error: &io::Error, fallback: Option<&str>) -> String {
        if let Some(report) = ErrorReport::from_io(error) {
            self.diagnostic = Some(report.diagnostic.clone());
            return report.message.clone();
        }
        self.diagnostic = fallback.map(|_| error.to_string());
        fallback
            .map(str::to_owned)
            .unwrap_or_else(|| error.to_string())
    }
}
struct Shared {
    cursor: Mutex<Option<tokio::sync::watch::Receiver<crate::apple::CursorShape>>>,
    video: Mutex<high_performance::Queue>,
    preference: Mutex<Option<crate::apple::Geometry>>,
    host_key: Mutex<Option<[u8; 32]>>,
    state: Mutex<State>,
    input: input::Queue,
    control: bool,
    changed: tokio::sync::watch::Sender<()>,
    login: Mutex<Option<oneshot::Sender<LoginResponse>>>,
}
impl Shared {
    fn new(control: bool) -> Self {
        Self {
            cursor: Mutex::default(),
            video: Mutex::default(),
            preference: Mutex::default(),
            host_key: Mutex::default(),
            input: input::Queue::default(),
            control,
            changed: tokio::sync::watch::channel(()).0,
            login: Mutex::default(),
            state: Mutex::new(State {
                recovery: Recovery::default(),
                status: Status::Connecting,
                diagnostic: None,
                frame: None,
            }),
        }
    }
    fn set(&self, status: Status) {
        let mut s = self.state.lock().unwrap();
        if matches!(s.status, Status::Closed(_)) {
            return;
        }
        match &status {
            Status::ConfirmPeer(_) => s.recovery.prompt_open(),
            Status::Authenticating => s.recovery.prompt_closed(),
            _ => {}
        }
        s.status = status;
        s.frame = None;
    }

    fn invalidate(&self, state: &mut State, reason: Reason) {
        state.recovery.invalidate(reason);
        state.frame = None;
        state.status = Status::Checking;
        self.input.push(Input::Release);
        self.changed.send_replace(());
    }
    fn expire_background(&self, s: &mut State) -> bool {
        if s.recovery
            .background
            .as_ref()
            .is_some_and(|grace| grace.remaining().is_zero())
        {
            s.recovery.background = None;
            s.recovery.invalidate(Reason::BackgroundLimit);
            s.diagnostic = None;
            s.status = Status::Closed(String::new());
            s.frame = None;
            self.input.push(Input::Release);
            self.changed.send_replace(());
            return true;
        }
        false
    }

    async fn wait_for_close(&self, user: &mut oneshot::Receiver<()>) {
        let mut changes = self.changed.subscribe();
        loop {
            let remaining = {
                let mut s = self.state.lock().unwrap();
                if matches!(s.status, Status::Closed(_)) || self.expire_background(&mut s) {
                    return;
                }
                s.recovery
                    .background
                    .as_ref()
                    .map(|grace| grace.remaining())
            };
            tokio::select! {
                _ = &mut *user => return,
                _ = changes.changed() => {},
                _ = async {
                    if let Some(delay) = remaining { tokio::time::sleep(delay).await }
                    else { std::future::pending().await }
                } => {}
            }
        }
    }

    fn checking(&self) {
        let mut state = self.state.lock().unwrap();
        if state.status == Status::Live {
            self.invalidate(&mut state, Reason::ScreenStalled);
        }
    }
    fn waiting_for_video(&self, s: &mut State) {
        if !matches!(s.status, Status::WaitingForVideo | Status::Closed(_)) {
            self.invalidate(s, Reason::VideoUnavailable);
            s.status = Status::WaitingForVideo;
        }
    }
    fn epoch(&self) -> u32 {
        self.state.lock().unwrap().recovery.epoch
    }
    fn active(&self) -> bool {
        self.state.lock().unwrap().recovery.active
    }
    fn can_retry(&self) -> bool {
        let s = self.state.lock().unwrap();
        s.recovery.active && s.recovery.online && !matches!(s.status, Status::AwaitingRetry(_))
    }
}

async fn deadline<T>(f: impl Future<Output = io::Result<T>>) -> io::Result<T> {
    tokio::time::timeout(Duration::from_secs(30), f)
        .await
        .map_err(|_| {
            io::Error::new(
                io::ErrorKind::TimedOut,
                "Screen sharing connection timed out.",
            )
        })?
}

#[derive(Clone, Copy)]
enum ConnectionProfile {
    Standard(AuthPolicy),
    HighPerformance,
    Automatic { local_cursor: bool },
}

enum Negotiated {
    Desktop(tokio::net::TcpStream, auth::Challenge),
    Video(crate::apple::ApplePeer),
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum PeerIdentity {
    Standard(std::net::SocketAddr, LoginMethod),
    Protected([u8; 32]),
}
fn trust_changed() -> io::Error {
    Reason::TrustChanged.error("The computer’s identity or sign-in method changed. Verify the computer before starting a new connection.")
}

impl Negotiated {
    fn identity(&self) -> io::Result<PeerIdentity> {
        match self {
            Self::Video(peer) => Ok(PeerIdentity::Protected(peer.fingerprint())),
            Self::Desktop(socket, challenge) => Ok(PeerIdentity::Standard(
                socket.peer_addr()?,
                challenge.method(),
            )),
        }
    }
}
impl ConnectionProfile {
    async fn negotiate(
        self,
        endpoint: &Endpoint,
        expected: Option<PeerIdentity>,
    ) -> io::Result<Negotiated> {
        use crate::apple::ApplePeer;
        use tokio::net::TcpStream;
        let (mut socket, policy, allow_extensions) = match self {
            Self::HighPerformance => {
                return Ok(Negotiated::Video(ApplePeer::connect(endpoint).await?));
            }
            Self::Automatic { .. } => (
                TcpStream::connect((endpoint.host.as_str(), endpoint.port)).await
                    .map_err(|_| Reason::TransportLost.error("Couldn’t reach the computer. Check its address and network connection."))?,
                AuthPolicy::PreferAppleAllowVncPassword,
                true,
            ),
            Self::Standard(policy) => (
                route::connect(&endpoint.host, endpoint.port).await?,
                policy,
                false,
            ),
        };
        socket.set_nodelay(true)?;
        #[cfg(any(target_vendor = "apple", target_os = "linux"))]
        if allow_extensions {
            // A sleeping display can stay silent. Detect a dead control socket independently.
            let keepalive = socket2::TcpKeepalive::new()
                .with_time(Duration::from_secs(15))
                .with_interval(Duration::from_secs(5))
                .with_retries(3);
            socket2::SockRef::from(&socket).set_tcp_keepalive(&keepalive)?;
        }
        let (apple, offers) = auth::handshake(&mut socket, allow_extensions).await?;
        if apple && offers.contains(&33) {
            return Ok(Negotiated::Video(ApplePeer::from_offer(socket).await?));
        }
        if let Some(expected) = expected {
            let PeerIdentity::Standard(addr, method) = expected else {
                return Err(trust_changed());
            };
            if socket.peer_addr()? != addr || policy.select(&offers).ok() != Some(method) {
                return Err(trust_changed());
            }
        }
        let challenge = auth::challenge(&mut socket, policy, &offers).await?;
        Ok(Negotiated::Desktop(socket, challenge))
    }
}

pub struct WatchSession {
    shared: Arc<Shared>,
    cancel: Option<oneshot::Sender<()>>,
}

impl WatchSession {
    pub fn start(endpoint: Endpoint) -> io::Result<Self> {
        Self::start_with_control(endpoint, false)
    }

    pub fn start_with_control(endpoint: Endpoint, control: bool) -> io::Result<Self> {
        Self::start_with_auth(endpoint, control, AuthPolicy::AppleAccountOnly)
    }

    pub fn start_with_auth(
        endpoint: Endpoint,
        control: bool,
        policy: AuthPolicy,
    ) -> io::Result<Self> {
        Self::start_mode(endpoint, control, ConnectionProfile::Standard(policy))
    }
    pub fn start_high_performance(endpoint: Endpoint, control: bool) -> io::Result<Self> {
        Self::start_mode(endpoint, control, ConnectionProfile::HighPerformance)
    }
    pub fn connect(endpoint: Endpoint) -> io::Result<Self> {
        Self::start_mode(
            endpoint,
            true,
            ConnectionProfile::Automatic {
                local_cursor: false,
            },
        )
    }
    /// Interactive Apple sessions request a separate cursor. Poll take_cursor()
    /// for shape changes and apply them at local input speed.
    pub fn connect_with_local_cursor(endpoint: Endpoint) -> io::Result<Self> {
        Self::start_mode(
            endpoint,
            true,
            ConnectionProfile::Automatic { local_cursor: true },
        )
    }
    pub fn take_cursor(&self) -> Option<crate::apple::CursorShape> {
        let mut slot = self.shared.cursor.lock().unwrap();
        let rx = slot.as_mut()?;
        if !rx.has_changed().unwrap_or(false) {
            return None;
        }
        Some(rx.borrow_and_update().clone())
    }
    fn start_mode(
        endpoint: Endpoint,
        control: bool,
        profile: ConnectionProfile,
    ) -> io::Result<Self> {
        let shared = Arc::new(Shared::new(control));
        let (cancel, mut stop) = oneshot::channel();
        let worker = shared.clone();
        std::thread::Builder::new()
            .name("afar-watch".into())
            .spawn(move || {
                let result = tokio::runtime::Builder::new_current_thread()
                    .enable_all()
                    .build()
                    .and_then(|rt| {
                        rt.block_on(run_session(&endpoint, profile, &worker, &mut stop))
                    });
                if let Err(error) = result {
                    let mut state = worker.state.lock().unwrap();
                    if !matches!(state.status, Status::Closed(_)) {
                        state.recovery.reason = Reason::classify(&error);
                        let fallback = (state.recovery.reason == Reason::TransportLost).then_some(
                            "The connection to the computer ended. Check the network and screen sharing, then try again.");
                        let detail = state.failure_message(&error, fallback);
                        state.status = Status::Closed(detail);
                        state.frame = None;
                    }
                }
            })?;
        Ok(Self {
            shared,
            cancel: Some(cancel),
        })
    }

    /// Local layout and display geometry changes do not constitute loss of focus.
    pub fn observe_activity(&self, active: bool) {
        let mut s = self.shared.state.lock().unwrap();
        if s.recovery.active == active || matches!(s.status, Status::Closed(_)) {
            return;
        }
        s.recovery.active = active;
        if active
            && s.recovery.ever_presented
            && matches!(s.status, Status::Checking | Status::Retrying)
        {
            s.recovery.restart_clock();
        }
        if matches!(
            s.status,
            Status::Live | Status::Checking | Status::WaitingForScreen | Status::WaitingForVideo
        ) {
            self.shared.invalidate(&mut s, Reason::Inactive);
        } else {
            self.shared.changed.send_replace(());
        }
    }
    /// Only a real transition to the background starts an optional user-selected
    /// disconnect deadline. Focus changes leave the retention policy alone.
    pub fn observe_background(&self, background: bool, limit: Option<Duration>) {
        let mut s = self.shared.state.lock().unwrap();
        if matches!(s.status, Status::Closed(_)) || self.shared.expire_background(&mut s) {
            return;
        }
        if !background {
            s.recovery.background = None;
        } else if s.recovery.background.is_none() {
            s.recovery.background = limit.map(recovery::BackgroundGrace::new);
        }
        self.shared.expire_background(&mut s);
        self.shared.changed.send_replace(());
    }

    pub fn retry(&self) -> bool {
        let mut s = self.shared.state.lock().unwrap();
        if !matches!(s.status, Status::AwaitingRetry(_)) {
            return false;
        }
        s.recovery.prompt_closed();
        s.recovery.manual_retry();
        s.status = Status::Retrying;
        self.shared.changed.send_replace(());
        true
    }
    /// An interface or availability change prompts revalidation on the same socket.
    pub fn observe_path(&self, online: bool) {
        let mut s = self.shared.state.lock().unwrap();
        s.recovery.online = online;
        if matches!(
            s.status,
            Status::Live | Status::Checking | Status::WaitingForScreen | Status::WaitingForVideo
        ) {
            self.shared.invalidate(&mut s, Reason::NetworkChanged);
        } else {
            self.shared.changed.send_replace(());
        }
    }
    pub fn reason(&self) -> Reason {
        self.shared.state.lock().unwrap().recovery.reason
    }
    pub fn presentation(&self) -> Option<Presentation> {
        self.shared.state.lock().unwrap().recovery.presentation
    }
    pub fn presented(&self, token: u64) -> bool {
        let mut s = self.shared.state.lock().unwrap();
        if matches!(
            s.status,
            Status::WaitingForScreen | Status::Checking | Status::WaitingForVideo
        ) && s.recovery.presented(token)
        {
            s.status = Status::Live;
            return true;
        }
        false
    }
    pub fn status(&self) -> Status {
        self.shared.state.lock().unwrap().status.clone()
    }
    pub fn confirm(&mut self, credentials: Credentials) -> bool {
        self.confirm_login(LoginResponse::AppleAccount(credentials))
    }

    pub fn confirm_login(&mut self, credentials: LoginResponse) -> bool {
        self.cancel.is_some()
            && self.shared.active()
            && matches!(self.status(), Status::ConfirmPeer(prompt) if prompt.method == credentials.method())
            && self
                .shared
                .login
                .lock()
                .unwrap()
                .take()
                .is_some_and(|tx| tx.send(credentials).is_ok())
    }
    /// Codec providers use the token of the final contributing NAL for a coherent canvas.
    pub fn take_video_nal(&self) -> Option<(crate::apple::VideoNal, (u16, u16), u64)> {
        self.shared.video.lock().unwrap().take()
    }
    pub fn video_decoded(&self, token: u64, pixels: (u16, u16)) -> bool {
        let mut state = self.shared.state.lock().unwrap();
        if !state.recovery.ready(token) {
            return false;
        }
        self.shared.video.lock().unwrap().decoded = Some(pixels);
        true
    }
    pub fn take_frame(&self) -> Option<Frame> {
        self.shared.state.lock().unwrap().frame.take()
    }
    pub fn send_input(&self, input: Input) -> bool {
        let mut state = self.shared.state.lock().unwrap();
        if self.cancel.is_none() || !self.shared.control || state.status != Status::Live {
            return false;
        }
        if matches!(input, Input::Button {button, ..} if !(1..=3).contains(&button)) {
            return false;
        }
        if self.shared.input.push(input) {
            return true;
        }
        // Losing a key-up or button-up would leave remote input latched.
        self.shared.invalidate(&mut state, Reason::InputReset);
        false
    }

    pub fn disconnect(&mut self) {
        if let Some(tx) = self.cancel.take() {
            let mut state = self.shared.state.lock().unwrap();
            state.recovery.invalidate(Reason::Cancelled);
            state.diagnostic = None;
            state.status = Status::Closed(String::new());
            state.frame = None;
            self.shared.input.push(Input::Release);
            let _ = tx.send(());
        }
    }
}

impl Drop for WatchSession {
    fn drop(&mut self) {
        self.disconnect();
    }
}

// Every new transport starts with a new one-shot login challenge. Only a
// previously presented session may retry, and credentials never cross attempts.
async fn run_session(
    endpoint: &Endpoint,
    profile: ConnectionProfile,
    shared: &Arc<Shared>,
    stop: &mut oneshot::Receiver<()>,
) -> io::Result<()> {
    let close = shared.wait_for_close(stop);
    tokio::pin!(close);
    let mut previous_peer = None;
    let mut retried_initial_socket = false;
    let mut observations = shared.changed.subscribe();
    loop {
        let (login, answer) = oneshot::channel();
        *shared.login.lock().unwrap() = Some(login);
        let (cancel, mut cancelled) = oneshot::channel();
        let attempt = async {
            let negotiated = tokio::select! {
                biased;
                _ = &mut cancelled => return Ok(()),
                result = deadline(profile.negotiate(endpoint, previous_peer)) => result?,
            };
            let identity = negotiated.identity()?;
            if previous_peer.is_some_and(|expected| expected != identity) {
                return Err(trust_changed());
            }
            previous_peer = Some(identity);
            match negotiated {
                Negotiated::Video(peer) => {
                    let local_cursor =
                        matches!(profile, ConnectionProfile::Automatic { local_cursor: true });
                    high_performance::run(peer, answer, shared.clone(), cancelled, local_cursor)
                        .await
                }
                Negotiated::Desktop(socket, challenge) => {
                    let socket = tokio::select! {
                        biased;
                        _ = &mut cancelled => return Ok(()),
                        result = authenticate(socket, challenge, answer, shared.clone()) => result?,
                    };
                    desktop::watch(socket, shared.clone(), cancelled).await
                }
            }
        };
        tokio::pin!(attempt);
        let error = tokio::select! {
            biased;
            _ = &mut close => {
                let _ = cancel.send(());
                // A connected writer gets a short opportunity to release held input.
                // Dropping the future also cancels login, negotiation or a stuck write.
                drop(shared.login.lock().unwrap().take());
                let _ = tokio::time::timeout(Duration::from_millis(150), attempt).await;
                return Ok(());
            }
            result = &mut attempt => match result { Ok(()) => return Ok(()), Err(e) => e },
        };
        let delay = {
            let mut s = shared.state.lock().unwrap();
            if matches!(s.status, Status::Closed(_)) {
                return Ok(());
            }
            let reason = Reason::classify(&error);
            let delay = if s.status == Status::Connecting
                && !s.recovery.ever_presented
                && !retried_initial_socket
                && reason == Reason::TransportLost
            {
                // A waking Mac can accept TCP and close it before its first
                // challenge. No identity or password has been sent at this point.
                retried_initial_socket = true;
                Some(Duration::from_millis(250))
            } else if s.status == Status::Authenticating {
                None
            } else {
                s.recovery.retry_delay(reason)
            };
            if delay.is_some() {
                s.status = Status::Retrying;
            } else if s.recovery.ever_presented
                && !matches!(reason, Reason::TrustChanged | Reason::Protocol)
            {
                s.recovery.invalidate(reason);
                let fallback = (reason == Reason::TransportLost)
                    .then_some("Couldn’t reach the computer. Check the network, then try again.");
                let message = s.failure_message(&error, fallback);
                s.recovery.prompt_open();
                s.status = Status::AwaitingRetry(message);
            } else {
                return Err(error);
            }
            s.frame = None;
            shared.input.push(Input::Release);
            *shared.video.lock().unwrap() = Default::default();
            *shared.cursor.lock().unwrap() = None;
            delay
        };
        tokio::select! {
            biased;
            _ = &mut close => return Ok(()),
            _ = async {
                if let Some(delay) = delay { tokio::time::sleep(delay).await; }
                while !shared.can_retry() { let _ = observations.changed().await; }
            } => {}
        }
    }
}

async fn authenticate(
    mut socket: tokio::net::TcpStream,
    challenge: auth::Challenge,
    answer: oneshot::Receiver<LoginResponse>,
    shared: Arc<Shared>,
) -> io::Result<tokio::net::TcpStream> {
    let peer = socket.peer_addr()?;
    shared.set(Status::ConfirmPeer(LoginPrompt {
        peer,
        method: challenge.method(),
    }));
    let credentials = answer.await.map_err(|_| io::Error::other("Canceled."))?;
    shared.set(Status::Authenticating);
    deadline(challenge.answer(&mut socket, credentials)).await?;
    shared.set(Status::WaitingForScreen);
    Ok(socket)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{
        io::{Read, Write},
        net::TcpListener,
        thread,
        time::Instant,
    };

    fn until(session: &WatchSession, predicate: impl Fn(&Status) -> bool) -> Status {
        let limit = Instant::now() + Duration::from_secs(8);
        loop {
            let status = session.status();
            if predicate(&status) {
                return status;
            }
            assert!(
                Instant::now() < limit,
                "unexpected session state: {status:?}"
            );
            thread::sleep(Duration::from_millis(10));
        }
    }

    #[tokio::test(start_paused = true)]
    async fn background_grace_is_opt_in_and_survives_focus_changes() {
        let (cancel, mut stop) = oneshot::channel();
        let session = WatchSession {
            shared: Arc::new(Shared::new(true)),
            cancel: Some(cancel),
        };
        session.observe_activity(false);
        session.observe_background(true, None);
        tokio::time::advance(Duration::from_secs(3600)).await;
        session.observe_background(false, None);
        session.observe_activity(true);
        assert!(!matches!(session.status(), Status::Closed(_)));

        let minute = Some(Duration::from_secs(60));
        session.observe_background(true, minute);
        tokio::time::advance(Duration::from_secs(59)).await;
        session.observe_background(false, minute);
        assert!(!matches!(session.status(), Status::Closed(_)));
        session.observe_background(true, minute);
        session.observe_background(true, minute);
        // The timer also ends the attempt if there is no foreground callback.
        session.shared.wait_for_close(&mut stop).await;
        assert_eq!(session.reason(), Reason::BackgroundLimit);
        assert!(matches!(session.status(), Status::Closed(_)));
    }

    #[tokio::test]
    async fn reconnect_refuses_weaker_offers_before_selecting_a_method() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let endpoint = Endpoint::parse(&addr.to_string()).unwrap();
        for expected in [
            PeerIdentity::Protected([1; 32]),
            PeerIdentity::Standard(addr, LoginMethod::AppleAccount),
        ] {
            let peer = async {
                let (mut socket, _) = listener.accept().await.unwrap();
                socket.write_all(b"RFB 003.008\n").await.unwrap();
                socket.read_exact(&mut [0; 12]).await.unwrap();
                socket.write_all(&[1, 2]).await.unwrap();
                // No weaker auth selection or credentials on this socket.
                assert_eq!(socket.read(&mut [0; 1]).await.unwrap(), 0);
            };
            let (result, ()) = tokio::join!(
                ConnectionProfile::Automatic {
                    local_cursor: false
                }
                .negotiate(&endpoint, Some(expected)),
                peer
            );
            assert_eq!(
                Reason::classify(&result.err().unwrap()),
                Reason::TrustChanged
            );
        }
    }

    #[tokio::test]
    async fn offline_reconnect_waits_for_a_route_and_cancel_stops_login_or_backoff() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        for restore in [false, true] {
            let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            let endpoint = Endpoint::parse(&listener.local_addr().unwrap().to_string()).unwrap();
            let shared = Arc::new(Shared::new(true));
            let (cancel, mut stop) = oneshot::channel();
            let mut session = WatchSession {
                shared: shared.clone(),
                cancel: Some(cancel),
            };
            // Previously presented connection, with an outage already reported.
            {
                let mut s = shared.state.lock().unwrap();
                s.recovery.ever_presented = true;
                s.recovery.online = false;
            }
            let peer = async {
                drop(listener.accept().await.unwrap());
                while session.status() != Status::Retrying {
                    tokio::task::yield_now().await;
                }
                assert!(
                    tokio::time::timeout(Duration::from_millis(400), listener.accept())
                        .await
                        .is_err()
                );
                if restore {
                    session.observe_path(true);
                    let (mut socket, _) = listener.accept().await.unwrap();
                    socket.write_all(b"RFB 003.008\n").await.unwrap();
                    socket.read_exact(&mut [0; 12]).await.unwrap();
                    socket.write_all(&[1, 2]).await.unwrap();
                    assert_eq!(socket.read_u8().await.unwrap(), 2);
                    socket.write_all(&[0; 16]).await.unwrap();
                    while !matches!(session.status(), Status::ConfirmPeer(_)) {
                        tokio::task::yield_now().await;
                    }
                    session.disconnect();
                    assert_eq!(socket.read(&mut [0; 16]).await.unwrap(), 0);
                } else {
                    session.disconnect();
                    session.observe_path(true);
                }
                assert_eq!(session.reason(), Reason::Cancelled);
                assert!(
                    tokio::time::timeout(Duration::from_millis(100), listener.accept())
                        .await
                        .is_err()
                );
            };
            let (result, ()) = tokio::time::timeout(Duration::from_secs(5), async {
                tokio::join!(
                    run_session(
                        &endpoint,
                        ConnectionProfile::Automatic {
                            local_cursor: false
                        },
                        &shared,
                        &mut stop
                    ),
                    peer
                )
            })
            .await
            .expect("fixture did not complete the reconnect exchange");
            result.unwrap();
        }
    }
    #[test]
    fn refuses_other_login_methods_without_sending_credentials() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let peer = thread::spawn(move || {
            let (mut socket, _) = listener.accept().unwrap();
            socket
                .set_read_timeout(Some(Duration::from_secs(4)))
                .unwrap();
            socket.write_all(b"RFB 003.008\n").unwrap();
            let mut banner = [0; 12];
            socket.read_exact(&mut banner).unwrap();
            assert_eq!(&banner, b"RFB 003.008\n");
            socket.write_all(&[2, 1, 2]).unwrap();
            assert_eq!(socket.read(&mut [0; 1]).unwrap(), 0);
        });
        let s = WatchSession::start(Endpoint {
            host: "127.0.0.1".into(),
            port,
        })
        .unwrap();
        let closed = until(&s, |s| matches!(s, Status::Closed(_)));
        assert!(matches!(closed, Status::Closed(s) if s.contains("no sign-in method")));
        peer.join().unwrap();
    }

    #[test]
    fn dropping_session_closes_a_stalled_handshake() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let s = WatchSession::start(Endpoint {
            host: "127.0.0.1".into(),
            port: listener.local_addr().unwrap().port(),
        })
        .unwrap();
        let (mut socket, _) = listener.accept().unwrap();
        socket
            .set_read_timeout(Some(Duration::from_secs(3)))
            .unwrap();
        socket.write_all(b"RFB").unwrap();
        drop(s);
        match socket.read(&mut [0; 1]) {
            Ok(0) => {}
            Err(e) if e.kind() == io::ErrorKind::ConnectionReset => {}
            other => panic!("expected connection to close: {other:?}"),
        }
    }

    /// Opt-in, read-only compatibility check. Stops before submitting any login.
    #[test]
    #[ignore = "requires an explicitly selected Mac on the local tailnet"]
    fn mac_offers_watch_login() {
        let host = std::env::var("AFAR_WATCH_HOST").unwrap();
        let session = WatchSession::start(Endpoint::parse(&host).unwrap()).unwrap();
        let status = until(&session, |s| {
            matches!(s, Status::ConfirmPeer(_) | Status::Closed(_))
        });
        assert!(matches!(status, Status::ConfirmPeer(_)), "{status:?}");
    }
}

#[cfg(test)]
mod fixture_tests {
    use super::*;
    use std::{env, thread, time::Instant};
    use zeroize::Zeroizing;

    fn wait<T>(mut poll: impl FnMut() -> Option<T>) -> T {
        let limit = Instant::now() + Duration::from_secs(6);
        loop {
            if let Some(value) = poll() {
                return value;
            }
            assert!(Instant::now() < limit, "timed out waiting for fixture");
            thread::sleep(Duration::from_millis(5));
        }
    }

    #[test]
    fn ordinary_lan_is_not_a_tailnet_route() {
        let session = WatchSession::start(Endpoint::parse("192.0.2.1").unwrap()).unwrap();
        wait(|| match session.status() {
            Status::Closed(s) => {
                assert!(s.contains("Tailscale"));
                Some(())
            }
            _ => None,
        });
    }

    fn fixture_session(address: &str, credentials: LoginResponse) -> WatchSession {
        let mut session = WatchSession::start_with_auth(
            Endpoint::parse(address).unwrap(),
            false,
            AuthPolicy::PreferAppleAllowVncPassword,
        )
        .unwrap();
        let prompt = wait(|| match session.status() {
            Status::ConfirmPeer(prompt) => Some(prompt),
            Status::Closed(reason) => panic!("fixture closed before login: {reason}"),
            _ => None,
        });
        assert_eq!(prompt.method, credentials.method());
        assert_eq!(prompt.peer.to_string(), address);
        if prompt.method == LoginMethod::VncPassword {
            assert!(!session.confirm(Credentials {
                username: "account".into(),
                password: Zeroizing::new("unused".into())
            }));
        }
        assert!(session.confirm_login(credentials));
        session
    }

    fn x11_login() -> LoginResponse {
        LoginResponse::VncPassword(Zeroizing::new(env::var("VNC_PASSWORD").unwrap()))
    }

    #[test]
    #[ignore = "requires the Docker x11vnc desktop"]
    fn x11_rejects_wrong_password() {
        let session = fixture_session(
            "127.0.0.1:5901",
            LoginResponse::VncPassword(Zeroizing::new("wrong".into())),
        );
        wait(|| match session.status() {
            Status::Closed(reason) => {
                assert!(reason.contains("rejected"), "{reason}");
                Some(())
            }
            _ => None,
        });
    }

    #[test]
    #[ignore = "requires the Docker x11vnc desktop"]
    fn local_x11_desktop() {
        let mut session = fixture_session("127.0.0.1:5901", x11_login());
        let frame = wait(|| {
            assert!(
                !matches!(session.status(), Status::Closed(_)),
                "{:?}",
                session.status()
            );
            session.take_frame()
        });
        assert_eq!((frame.width, frame.height), (1024, 768));
        assert!(
            !session.send_input(Input::Move(10, 10)),
            "view-only session accepted input"
        );
        assert!(frame.pixels.as_chunks::<4>().0.iter().any(|p| p[0] != 0));
        session.disconnect();
    }

    #[test]
    #[ignore = "requires both the type 30 fixture and the Docker X11 desktop"]
    fn two_servers_have_independent_sessions() {
        let mut x11 = fixture_session("127.0.0.1:5901", x11_login());
        let x11_frame = wait(|| x11.take_frame());
        let simulated_mac = fixture_session(
            "127.0.0.1:5902",
            LoginResponse::AppleAccount(Credentials {
                username: env::var("ARD_USERNAME").unwrap(),
                password: Zeroizing::new(env::var("ARD_PASSWORD").unwrap()),
            }),
        );
        assert!(x11.presented(x11_frame.token));
        let first = wait(|| simulated_mac.take_frame());
        assert!(simulated_mac.presented(first.token));
        assert_eq!((x11_frame.width, x11_frame.height), (1024, 768));
        assert!(matches!(x11.status(), Status::Live));

        x11.disconnect();
        wait(|| matches!(x11.status(), Status::Closed(_)).then_some(()));
        let update = if first.pixels[128..132] == [0, 255, 0, 0] {
            first
        } else {
            wait(|| {
                simulated_mac
                    .take_frame()
                    .filter(|frame| frame.pixels[32 * 4..33 * 4] == [0, 255, 0, 0])
            })
        };
        assert_eq!((update.width, update.height), (64, 64));
        assert!(matches!(simulated_mac.status(), Status::Live));
    }

    #[test]
    #[ignore = "requires the local e2e/ard_server.py fixture"]
    fn login_first_frame_incremental_frame_and_disconnect() {
        let endpoint = Endpoint::parse("127.0.0.1:5902").unwrap();
        for accepted in [false, true] {
            let mut session = WatchSession::start(endpoint.clone()).unwrap();
            wait(|| matches!(session.status(), Status::ConfirmPeer(_)).then_some(()));
            let password = if accepted {
                env::var("ARD_PASSWORD").unwrap()
            } else {
                "wrong".into()
            };
            assert!(session.confirm(Credentials {
                username: env::var("ARD_USERNAME").unwrap(),
                password: Zeroizing::new(password)
            }));
            if !accepted {
                wait(|| match session.status() {
                    Status::Closed(s) => {
                        assert!(s.contains("rejected"));
                        Some(())
                    }
                    _ => None,
                });
                continue;
            }
            let first = wait(|| session.take_frame());
            assert_eq!((first.width, first.height), (64, 64));
            // The network worker may commit the second update before this
            // consumer polls for the first time. Both snapshots must be coherent.
            let initial_right: [u8; 4] = first.pixels[128..132].try_into().unwrap();
            assert!(matches!(initial_right, [0, 0, 255, 0] | [0, 255, 0, 0]));
            let verify = |frame: &Frame, right: [u8; 4]| {
                for row in frame.pixels.as_chunks::<256>().0 {
                    assert!(
                        row[..128]
                            .as_chunks::<4>()
                            .0
                            .iter()
                            .all(|pixel| *pixel == [0, 0, 255, 0])
                    );
                    assert!(
                        row[128..]
                            .as_chunks::<4>()
                            .0
                            .iter()
                            .all(|pixel| *pixel == right)
                    );
                }
            };
            verify(&first, initial_right);
            if initial_right == [0, 0, 255, 0] {
                verify(&wait(|| session.take_frame()), [0, 255, 0, 0]);
            }
            session.disconnect();
            wait(|| matches!(session.status(), Status::Closed(_)).then_some(()));
        }
    }
}
