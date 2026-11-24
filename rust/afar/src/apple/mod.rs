//! Client for Apple's high performance screen sharing extension.
mod auth;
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
        mut self,
        width: u16,
        height: u16,
        control: bool,
    ) -> io::Result<AppleDisplay> {
        if width == 0 || height == 0 || u32::from(width) * u32::from(height) > 3840 * 2160 {
            return Err(invalid("Unsupported virtual display size."));
        }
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
            width,
            height,
            control,
        };
        let mut descriptor = vec![0u8; 196];
        descriptor[0] = 0x1d;
        descriptor[2..4].copy_from_slice(&192u16.to_be_bytes());
        descriptor[4..8].copy_from_slice(&[0, 1, 0, 1]);
        let d = &mut descriptor[12..];
        d[..2].copy_from_slice(&184u16.to_be_bytes());
        d[2..6].copy_from_slice(b"Afar");
        d[0x82..0x86].copy_from_slice(&(f32::from(width) * 0.2646).to_be_bytes());
        d[0x86..0x8a].copy_from_slice(&(f32::from(height) * 0.2646).to_be_bytes());
        d[0x8a..0x8e].copy_from_slice(&u32::from(width).to_be_bytes());
        d[0x8e..0x92].copy_from_slice(&u32::from(height).to_be_bytes());
        d[0x9a..0x9c].copy_from_slice(&1u16.to_be_bytes());
        for (word, value) in d[0x9c..0xac]
            .as_chunks_mut::<4>()
            .0
            .iter_mut()
            .zip([width, height, width, height])
        {
            word.copy_from_slice(&u32::from(value).to_be_bytes());
        }
        d[0xac..0xb4].copy_from_slice(&60f64.to_be_bytes());
        display.tx.send(&mut display.socket, &descriptor).await?;
        Ok(display)
    }
}
pub struct AppleDisplay {
    socket: TcpStream,
    tx: records::Records,
    rx: records::Records,
    width: u16,
    height: u16,
    control: bool,
}
