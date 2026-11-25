//! Interactive and view-only remote desktop sessions.
use crate::rfb::auth;
pub use auth::{AuthPolicy, Credentials, LoginMethod, LoginResponse};
mod desktop;
mod ffi;
mod high_performance;
mod input;
pub use input::{Input, Wheel, text_keysym};
pub(crate) mod route;

use crate::Endpoint;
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
    Closed(String),
}
struct State {
    status: Status,
    frame: Option<Frame>,
}
struct Shared {
    video: Mutex<high_performance::Queue>,
    preference: Mutex<Option<crate::apple::Geometry>>,
    host_key: Mutex<Option<[u8; 32]>>,
    state: Mutex<State>,
    input: input::Queue,
    control: bool,
}
impl Shared {
    fn set(&self, status: Status) {
        let mut s = self.state.lock().unwrap();
        s.status = status;
        s.frame = None;
    }
    fn checking(&self) {
        let mut state = self.state.lock().unwrap();
        state.status = Status::Checking;
        // Discard pending input before releasing keys and buttons already sent.
        self.input.push(Input::Release);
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

enum ConnectionProfile {
    Standard(AuthPolicy),
    HighPerformance,
    Automatic,
}

enum Negotiated {
    Desktop(tokio::net::TcpStream, auth::Challenge),
    Video(crate::apple::ApplePeer),
}

impl ConnectionProfile {
    async fn negotiate(self, endpoint: &Endpoint) -> io::Result<Negotiated> {
        use crate::apple::ApplePeer;
        use tokio::net::TcpStream;
        let (mut socket, policy, allow_extensions) = match self {
            Self::HighPerformance => {
                return Ok(Negotiated::Video(ApplePeer::connect(endpoint).await?));
            }
            Self::Automatic => (
                TcpStream::connect((endpoint.host.as_str(), endpoint.port)).await?,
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
        let (apple, offers) = auth::handshake(&mut socket, allow_extensions).await?;
        if apple && offers.contains(&33) {
            return Ok(Negotiated::Video(ApplePeer::from_offer(socket).await?));
        }
        let challenge = auth::challenge(&mut socket, policy, &offers).await?;
        Ok(Negotiated::Desktop(socket, challenge))
    }
}

pub struct WatchSession {
    shared: Arc<Shared>,
    login: Option<oneshot::Sender<LoginResponse>>,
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
        Self::start_mode(endpoint, true, ConnectionProfile::Automatic)
    }
    fn start_mode(
        endpoint: Endpoint,
        control: bool,
        profile: ConnectionProfile,
    ) -> io::Result<Self> {
        let shared = Arc::new(Shared {
            video: Mutex::default(),
            preference: Mutex::default(),
            host_key: Mutex::default(),
            input: input::Queue::default(),
            control,
            state: Mutex::new(State {
                status: Status::Connecting,
                frame: None,
            }),
        });
        let (login, answer) = oneshot::channel();
        let (cancel, mut stop) = oneshot::channel();
        let worker = shared.clone();
        std::thread::Builder::new()
            .name("afar-watch".into())
            .spawn(move || {
                let run = || -> io::Result<()> {
                    let runtime = tokio::runtime::Builder::new_current_thread()
                        .enable_all()
                        .build()?;
                    runtime.block_on(async {
                        let negotiated = tokio::select! {
                            biased;
                            _ = &mut stop => return Ok(()),
                            result = deadline(profile.negotiate(&endpoint)) => result?,
                        };
                        let (socket, challenge) = match negotiated {
                            Negotiated::Video(peer) => return high_performance::run(peer, answer, worker.clone(), stop).await,
                            Negotiated::Desktop(socket, challenge) => (socket, challenge),
                        };
                        let socket = tokio::select! {
                            biased;
                            _ = &mut stop => return Ok(()),
                            result = authenticate(socket, challenge, answer, worker.clone()) => result?,
                        };
                        desktop::watch(socket, worker.clone(), stop).await
                    })
                };
                let reason = run().err().map(|e| e.to_string()).unwrap_or_default();
                worker.set(Status::Closed(reason));
            })?;
        Ok(Self {
            shared,
            login: Some(login),
            cancel: Some(cancel),
        })
    }

    pub fn status(&self) -> Status {
        self.shared.state.lock().unwrap().status.clone()
    }
    pub fn confirm(&mut self, credentials: Credentials) -> bool {
        self.confirm_login(LoginResponse::AppleAccount(credentials))
    }

    pub fn confirm_login(&mut self, credentials: LoginResponse) -> bool {
        self.cancel.is_some()
            && matches!(self.status(), Status::ConfirmPeer(prompt) if prompt.method == credentials.method())
            && self
                .login
                .take()
                .is_some_and(|tx| tx.send(credentials).is_ok())
    }
    pub fn take_frame(&self) -> Option<Frame> {
        self.shared.state.lock().unwrap().frame.take()
    }
    pub fn send_input(&self, input: Input) -> bool {
        let state = self.shared.state.lock().unwrap();
        if self.cancel.is_none() || !self.shared.control || state.status != Status::Live {
            return false;
        }
        if matches!(input, Input::Button {button, ..} if !(1..=3).contains(&button)) {
            return false;
        }
        self.shared.input.push(input)
    }

    pub fn disconnect(&mut self) {
        if let Some(tx) = self.cancel.take() {
            let _ = tx.send(());
        }
    }
}

impl Drop for WatchSession {
    fn drop(&mut self) {
        self.disconnect();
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
        wait(|| matches!(simulated_mac.status(), Status::Live).then_some(()));
        assert_eq!((x11_frame.width, x11_frame.height), (1024, 768));
        assert!(matches!(x11.status(), Status::Live));

        x11.disconnect();
        wait(|| matches!(x11.status(), Status::Closed(_)).then_some(()));
        let update = wait(|| {
            simulated_mac
                .take_frame()
                .filter(|frame| frame.pixels[32 * 4..33 * 4] == [0, 255, 0, 0])
        });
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
