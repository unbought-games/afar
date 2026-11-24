use super::{
    AppleDisplay, invalid,
    offer::{Offer, answer_geometry},
    records::Records,
    video::{VideoNal, VideoQueue},
};
use rtc_srtp::{
    context::Context,
    option::{srtcp_replay_protection, srtp_replay_protection},
    protection_profile::ProtectionProfile,
};
use std::{collections::HashMap, io, sync::Arc, time::Duration};
use tokio::sync::Mutex;
use tokio::{
    net::{UdpSocket, tcp::OwnedWriteHalf},
    task::JoinHandle,
    time::{self, Instant},
};
fn crypto(key: &[u8; 46]) -> io::Result<Context> {
    Context::new(
        &key[..32],
        &key[32..],
        ProtectionProfile::Aes256CmHmacSha1_80,
        Some(srtp_replay_protection(128)),
        Some(srtcp_replay_protection(128)),
        rtc_crypto::default_provider()
            .map_err(io::Error::other)?
            .crypto(),
    )
    .map_err(io::Error::other)
}
struct ControlWriter {
    records: Records,
    stream: OwnedWriteHalf,
}
impl ControlWriter {
    async fn send(&mut self, body: &[u8]) -> io::Result<()> {
        time::timeout(
            Duration::from_secs(5),
            self.records.send(&mut self.stream, body),
        )
        .await
        .map_err(|_| io::Error::other("Mac control write timed out."))?
    }
}
#[derive(Default, Clone, Copy)]
pub struct VideoStats {
    pub received_datagrams: u64,
    pub video_packets: u64,
    pub authenticated_packets: u64,
    pub authenticated_bytes: u64,
    pub refresh_requests: u64,
}
/// A protected Apple video session. Input and HEVC delivery share the Mac login.
pub struct VideoSession {
    udp: UdpSocket,
    datagram: Box<[u8; 65536]>,
    stats: VideoStats,
    _audio: UdpSocket,
    receivers: HashMap<u32, Context>,
    receiver_key: zeroize::Zeroizing<[u8; 46]>,
    feedback: Context,
    writer: Arc<Mutex<ControlWriter>>,
    reader: Option<JoinHandle<io::Result<()>>>,
    geometry: tokio::sync::watch::Receiver<(u16, u16)>,
    video: VideoQueue,
    last_refresh: Option<Instant>,
    ssrc: u32,
    next_report: Instant,
    last_video: Instant,

    control: bool,
}
impl AppleDisplay {
    pub async fn start_video(mut self) -> io::Result<VideoSession> {
        let offer = Offer::new(self.width, self.height)?;
        let remote = self.socket.peer_addr()?;
        let mut local = self.socket.local_addr()?;
        local.set_port(remote.port());
        let audio = UdpSocket::bind(local).await?;
        audio.connect(remote).await?;
        let mut video_peer = remote;
        video_peer.set_port(
            remote
                .port()
                .checked_add(1)
                .ok_or_else(|| invalid("Invalid media port."))?,
        );
        // A loopback peer and viewer share a port namespace. The fixture uses
        // the authenticated RTCP return path for its synthetic video.
        local.set_port(if remote.ip().is_loopback() {
            0
        } else {
            video_peer.port()
        });
        let udp = UdpSocket::bind(local).await?;
        udp.connect(video_peer).await?;
        // A single intra picture arrives as a burst. Kernel limits may clamp
        // the receive buffer on a phone or inside a Linux container.
        #[cfg(any(target_os = "linux", target_vendor = "apple"))]
        {
            let _ = socket2::SockRef::from(&udp).set_recv_buffer_size(2 * 1024 * 1024);
        }

        let encodings = [1010i32, 0x451, 0, -223, -224];
        let mut list = vec![2, 0, 0, encodings.len() as u8];
        for e in encodings {
            list.extend(e.to_be_bytes());
        }
        self.tx.send(&mut self.socket, &list).await?;
        // Arm TCP metadata without pulling a full Raw desktop alongside video.
        let request = [3, 0, 0, 0, 0, 0, 0, 1, 0, 1];
        self.tx.send(&mut self.socket, &request).await?;
        let mut auto = vec![9, 0, 0, 1, 255, 255, 255, 255, 0, 0, 0, 0];
        auto.extend(self.width.to_be_bytes());
        auto.extend(self.height.to_be_bytes());
        self.tx.send(&mut self.socket, &auto).await?;
        self.tx.send(&mut self.socket, &offer.message).await?;
        let (mut reader, writer) = self.socket.into_split();
        let writer = Arc::new(Mutex::new(ControlWriter {
            stream: writer,
            records: self.tx,
        }));
        let control_writer = writer.clone();
        let mut rx = self.rx;
        let (geometry_tx, geometry) = tokio::sync::watch::channel((self.width, self.height));
        let reader = tokio::spawn(async move {
            loop {
                let record = rx.receive(&mut reader).await?;
                if let Some(mode) = answer_geometry(&record)? {
                    geometry_tx.send_replace(mode);
                }
                if record.len() >= 16 && record[..4] == [0, 0, 0, 1] {
                    match i32::from_be_bytes(record[12..16].try_into().unwrap()) {
                        0x44f => {
                            if record.len() != 52 {
                                return Err(invalid("Malformed Mac control rekey."));
                            }
                            let mut out = control_writer.lock().await;
                            rx.rotate(&record[20..])?;
                            out.records.rotate(&record[20..])?;
                        }
                        0x451 => {
                            // macOS drops automatic updates across a login-window
                            // handoff, including when the display stays the same size.
                            let mut out = control_writer.lock().await;
                            out.send(&auto).await?;
                            out.send(&request).await?;
                        }
                        _ => {}
                    }
                }
            }
        });
        Ok(VideoSession {
            udp,
            datagram: Box::new([0; 65536]),
            stats: VideoStats::default(),
            _audio: audio,
            receivers: HashMap::new(),
            receiver_key: offer.receiver,
            feedback: crypto(&offer.sender)?,
            writer,
            reader: Some(reader),
            geometry,
            video: VideoQueue::default(),
            last_refresh: None,
            ssrc: offer.video_ssrc,
            next_report: Instant::now(),
            last_video: Instant::now(),

            control: self.control,
        })
    }
}
impl VideoSession {
    pub fn stats(&self) -> VideoStats {
        self.stats
    }
    pub fn dimensions(&self) -> (u16, u16) {
        *self.geometry.borrow()
    }
    // The first RTCP report can reach the Mac before AVConference binds its
    // UDP port. The OS can deliver that ICMP refusal on the next send or recv.
    // Keep waiting under the existing first-video deadline in that case.
    fn startup_datagram<T>(&self, result: io::Result<T>) -> io::Result<Option<T>> {
        match result {
            Err(e)
                if self.stats.authenticated_packets == 0
                    && e.kind() == io::ErrorKind::ConnectionRefused =>
            {
                Ok(None)
            }
            result => result.map(Some),
        }
    }
    pub async fn next_nal(&mut self) -> io::Result<VideoNal> {
        let expiry = self.last_video + Duration::from_secs(15);
        loop {
            if let Some(nal) = self.video.take(Instant::now())? {
                if (nal.bytes[0] >> 1) & 63 <= 31 {
                    self.last_video = Instant::now();
                }
                return Ok(nal);
            }
            if self.reader.as_ref().is_none_or(|r| r.is_finished()) {
                if let Some(reader) = self.reader.take() {
                    reader.await.map_err(io::Error::other)??;
                }
                return Err(invalid("Mac closed the protected control channel."));
            }
            let now = Instant::now();
            if now.duration_since(self.last_video) >= Duration::from_secs(5) {
                self.video.request_refresh = true;
            }
            if now >= expiry {
                return Err(io::Error::new(
                    io::ErrorKind::TimedOut,
                    "Mac did not deliver authenticated HEVC video.",
                ));
            }
            if self.video.request_refresh
                && self
                    .last_refresh
                    .is_none_or(|at| now.duration_since(at) >= Duration::from_millis(250))
            {
                let mut fir = vec![0x80, 192, 0, 1];
                fir.extend(self.ssrc.to_be_bytes());
                let encrypted = self.feedback.encrypt_rtcp(&fir).map_err(io::Error::other)?;
                self.startup_datagram(self.udp.send(&encrypted).await)?;
                self.video.request_refresh = false;
                self.last_refresh = Some(now);
                self.stats.refresh_requests += 1;
            }
            if now >= self.next_report {
                let mut report = vec![0x80, 201, 0, 1];
                report.extend(self.ssrc.to_be_bytes());
                let enc = self
                    .feedback
                    .encrypt_rtcp(&report)
                    .map_err(io::Error::other)?;
                self.startup_datagram(self.udp.send(&enc).await)?;
                self.next_report = now + Duration::from_secs(1);
            }
            let Ok(size) = time::timeout_at(
                expiry
                    .min(self.next_report)
                    .min(self.video.deadline().unwrap_or(expiry)),
                self.udp.recv(&mut *self.datagram),
            )
            .await
            else {
                continue;
            };
            let Some(size) = self.startup_datagram(size)? else {
                continue;
            };
            self.stats.received_datagrams += 1;
            let wire = &self.datagram[..size];
            if wire.len() < 22 || wire[1] & 127 != 100 || wire[0] >> 6 != 2 {
                continue;
            }
            self.stats.video_packets += 1;
            let source = u32::from_be_bytes(wire[8..12].try_into().unwrap());
            let authenticated = if let Some(receiver) = self.receivers.get_mut(&source) {
                let Ok(data) = receiver.decrypt_rtp(wire) else {
                    continue;
                };
                data
            } else {
                if self.receivers.len() >= 4 {
                    continue;
                }
                let mut receiver = crypto(&self.receiver_key)?;
                let Ok(data) = receiver.decrypt_rtp(wire) else {
                    continue;
                };
                self.receivers.insert(source, receiver);
                data
            };
            self.stats.authenticated_packets += 1;
            self.stats.authenticated_bytes += wire.len() as u64;
            self.video.insert(&authenticated, Instant::now())?;
        }
    }
    pub async fn pointer(&mut self, x: u16, y: u16, buttons: u8) -> io::Result<()> {
        if !self.control {
            return Err(invalid("View-only session."));
        }
        let (width, height) = self.dimensions();
        let mut writer = self.writer.lock().await;
        let msg = writer
            .records
            .pointer(x.min(width - 1), y.min(height - 1), buttons);
        writer.send(&msg).await
    }
    pub async fn key(&mut self, keysym: u32, down: bool) -> io::Result<()> {
        if !self.control {
            return Err(invalid("View-only session."));
        }
        let mut msg = vec![4, u8::from(down), 0, 0];
        msg.extend(keysym.to_be_bytes());
        self.writer.lock().await.send(&msg).await
    }
}
impl Drop for VideoSession {
    fn drop(&mut self) {
        if let Some(reader) = &self.reader {
            reader.abort();
        }
    }
}
