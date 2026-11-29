//! Client for Apple's high performance screen sharing extension.
mod auth;
mod cursor;
pub use cursor::{CursorImage, CursorShape};
mod display;
pub use display::Geometry;
#[cfg(all(target_os = "linux", feature = "linux-ffmpeg"))]
pub mod linux;
mod media;
mod offer;
mod records;
mod video;
use crate::Endpoint;
pub use media::{VideoSession, VideoStats};
use rsa::RsaPublicKey;
use std::{io, net::SocketAddr, time::Duration};
use tokio::{net::TcpStream, time::timeout};
pub use video::VideoNal;
use zeroize::Zeroizing;
fn invalid(message: &'static str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, message)
}

pub struct ApplePeer {
    socket: TcpStream,
    key: RsaPublicKey,
    fingerprint: [u8; 32],
}
impl ApplePeer {
    /// Fetch the host identity without transmitting credentials or a username.
    pub async fn connect(endpoint: &Endpoint) -> io::Result<Self> {
        timeout(Duration::from_secs(30), async {
            let mut socket = crate::watch::route::connect(&endpoint.host, endpoint.port).await?;
            socket.set_nodelay(true)?;
            let (key, fingerprint) = auth::identify(&mut socket).await?;
            Ok(Self {
                socket,
                key,
                fingerprint,
            })
        })
        .await
        .map_err(|_| io::Error::other("Timed out identifying Mac."))?
    }
    /// Use an explicitly selected IP route (e.g. a container behind the host VPN).
    /// Pin the RSA host key out of band before releasing the account identity.
    pub async fn connect_pinned(address: SocketAddr, pin: [u8; 32]) -> io::Result<Self> {
        timeout(Duration::from_secs(30), async {
            let mut socket = TcpStream::connect(address).await?;
            socket.set_nodelay(true)?;
            let (key, fingerprint) = auth::identify(&mut socket).await?;
            if fingerprint != pin {
                return Err(invalid("Mac host key does not match."));
            }
            Ok(Self {
                socket,
                key,
                fingerprint,
            })
        })
        .await
        .map_err(|_| io::Error::other("Timed out identifying Mac."))?
    }
    pub(crate) async fn from_offer(mut socket: TcpStream) -> io::Result<Self> {
        let (key, fingerprint) = auth::identify_offered(&mut socket).await?;
        Ok(Self {
            socket,
            key,
            fingerprint,
        })
    }

    pub fn address(&self) -> io::Result<SocketAddr> {
        self.socket.peer_addr()
    }
    pub fn fingerprint(&self) -> [u8; 32] {
        self.fingerprint
    }
    pub async fn sign_in(
        mut self,
        expected_key: [u8; 32],
        username: &str,
        password: &str,
    ) -> io::Result<AppleSession> {
        if self.fingerprint != expected_key {
            return Err(invalid("Mac host key does not match."));
        }
        let wrap = timeout(
            Duration::from_secs(30),
            auth::sign_in(&mut self.socket, &self.key, username, password),
        )
        .await
        .map_err(|_| io::Error::other("Timed out signing in to Mac."))??;
        Ok(AppleSession {
            socket: self.socket,
            wrap,
        })
    }
}
pub struct AppleSession {
    socket: TcpStream,
    wrap: Zeroizing<[u8; 16]>,
}

impl AppleSession {
    /// Start the protected control channel and request one fixed virtual display.
    pub async fn open_display(
        self,
        width: u16,
        height: u16,
        control: bool,
    ) -> io::Result<AppleDisplay> {
        let mode = Geometry::new((width, height), (width, height))
            .ok_or_else(|| invalid("Unsupported virtual display size."))?;
        self.open_mode(mode, control, false).await
    }

    pub(crate) async fn open_mode(
        mut self,
        mode: Geometry,
        control: bool,
        adaptive: bool,
    ) -> io::Result<AppleDisplay> {
        let (tx, rx) = timeout(
            Duration::from_secs(15),
            records::activate(&mut self.socket, &self.wrap, control),
        )
        .await
        .map_err(|_| io::Error::other("Timed out enabling Mac control protection."))??;
        let mut display = AppleDisplay {
            socket: self.socket,
            tx,
            rx,
            mode,
            adaptive,
            control,
        };
        display
            .tx
            .send(
                &mut display.socket,
                &mode.descriptor(adaptive.then_some(mode)),
            )
            .await?;
        Ok(display)
    }
}
pub struct AppleDisplay {
    socket: TcpStream,
    tx: records::Records,
    rx: records::Records,
    mode: Geometry,
    adaptive: bool,
    control: bool,
}
