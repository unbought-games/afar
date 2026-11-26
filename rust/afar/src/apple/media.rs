use super::{
    AppleDisplay, CursorShape, Geometry, cursor, invalid,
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
// An ICMP refusal during encoder startup or a temporary loss of the datagram
// route does not establish that the separate authenticated TCP channel died.
fn datagram_path_unavailable(kind: io::ErrorKind) -> bool {
    matches!(
        kind,
        io::ErrorKind::ConnectionRefused
            | io::ErrorKind::NetworkDown
            | io::ErrorKind::NetworkUnreachable
            | io::ErrorKind::HostUnreachable
            | io::ErrorKind::AddrNotAvailable
            | io::ErrorKind::NotConnected
    )
}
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
    pending_size: Option<Geometry>,
}
#[derive(Clone)]
struct Grant {
    mode: Geometry,
    round: u64,
    layout_revision: u64,
    offer: Arc<Offer>,
}

// A layout does not prove that the host has switched encoders. Continue admitting
// the current authenticated stream until the replacement proves its new key.
struct PendingMedia {
    grant: Grant,
    feedback: Context,
    probe: Context,
}

fn automatic_updates((width, height): (u16, u16)) -> Vec<u8> {
    let mut message = vec![9, 0, 0, 1, 255, 255, 255, 255, 0, 0, 0, 0];
    message.extend(width.to_be_bytes());
    message.extend(height.to_be_bytes());
    message
}
impl ControlWriter {
    async fn arm_updates(&mut self, size: (u16, u16), local_cursor: bool) -> io::Result<()> {
        self.send(&automatic_updates(size)).await?;
        self.send(&framebuffer_request(size, local_cursor)).await
    }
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
    grants: tokio::sync::watch::Receiver<Grant>,
    grant_updates: tokio::sync::watch::Sender<Grant>,
    active: Grant,
    input_pixels: Option<(u16, u16)>,
    panel: Geometry,
    pending: Option<PendingMedia>,
    video: VideoQueue,
    last_refresh: Option<Instant>,
    ssrc: u32,
    next_report: Instant,
    video_deadline: Instant,

    control: bool,
    cursor: Option<tokio::sync::watch::Receiver<CursorShape>>,
}
fn framebuffer_request((width, height): (u16, u16), local_cursor: bool) -> [u8; 10] {
    let mut request = [3, 0, 0, 0, 0, 0, 0, 1, 0, 1];
    if local_cursor {
        request[6..8].copy_from_slice(&width.to_be_bytes());
        request[8..10].copy_from_slice(&height.to_be_bytes());
    }
    request
}

fn video_encodings(local_cursor: bool) -> Vec<u8> {
    let mut encodings = vec![1010i32, 0x451, 0, -223, -224];
    if local_cursor {
        encodings.insert(0, cursor::ENCODING);
    }
    let mut list = vec![2, 0, 0, encodings.len() as u8];
    for encoding in encodings {
        list.extend(encoding.to_be_bytes());
    }
    list
}

// An authenticated record may contain several rectangles. Stop at an unrecognized
// boundary rather than interpreting bytes inside a payload as another rectangle.
fn control_rectangles(record: &[u8]) -> impl Iterator<Item = (i32, &[u8])> {
    let count = match record {
        [0, _, hi, lo, ..] => u16::from_be_bytes([*hi, *lo]),
        _ => 0,
    };
    let mut rest = record.get(4..).unwrap_or_default();
    (0..count).map_while(move |_| {
        let encoding = i32::from_be_bytes(rest.get(8..12)?.try_into().ok()?);
        let length = match encoding {
            -223 | -224 => 12,
            // Preserve exact length validation for standalone rekeys.
            0x44f if count == 1 => rest.len(),
            0x44f => rest.len().min(48),
            1010 | 0x451 => {
                14 + usize::from(u16::from_be_bytes(rest.get(12..14)?.try_into().ok()?))
            }
            cursor::ENCODING => {
                let id = u32::from_be_bytes(rest.get(12..16)?.try_into().ok()?);
                if id < 1000 {
                    16
                } else {
                    20usize.checked_add(
                        u32::from_be_bytes(rest.get(16..20)?.try_into().ok()?) as usize
                    )?
                }
            }
            0 => {
                let width = u16::from_be_bytes(rest[4..6].try_into().ok()?);
                let height = u16::from_be_bytes(rest[6..8].try_into().ok()?);
                usize::from(width)
                    .checked_mul(usize::from(height))?
                    .checked_mul(4)?
                    .checked_add(12)?
            }
            _ => return None,
        };
        let (rect, tail) = rest.split_at_checked(length)?;
        rest = if encoding == -224 { &[] } else { tail };
        Some((encoding, rect))
    })
}

impl AppleDisplay {
    pub async fn start_video(self) -> io::Result<VideoSession> {
        self.start_video_with_cursor(false).await
    }

    /// When enabled, render cursor_updates() independently over the video.
    pub async fn start_video_with_cursor(mut self, local_cursor: bool) -> io::Result<VideoSession> {
        let offer = Arc::new(Offer::new(
            self.mode.backing.0,
            self.mode.backing.1,
            local_cursor,
        )?);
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

        self.tx
            .send(&mut self.socket, &video_encodings(local_cursor))
            .await?;
        // Arm cursor updates after the media offer. Arming before the offer can
        // leave a real login window streaming video without any shape updates.
        self.tx.send(&mut self.socket, &offer.message).await?;
        self.tx
            .send(
                &mut self.socket,
                &framebuffer_request(self.mode.logical, local_cursor),
            )
            .await?;
        self.tx
            .send(&mut self.socket, &automatic_updates(self.mode.logical))
            .await?;
        let (mut reader, writer) = self.socket.into_split();
        let writer = Arc::new(Mutex::new(ControlWriter {
            stream: writer,
            records: self.tx,
            pending_size: None,
        }));
        let control_writer = writer.clone();
        let mut rx = self.rx;
        let active = Grant {
            mode: self.mode,
            round: 1,
            layout_revision: 0,
            offer: offer.clone(),
        };
        let (updates, grants) = tokio::sync::watch::channel(active.clone());
        let grant_updates = updates.clone();
        let mut has_apple_layout = false;
        let (cursor_tx, cursor_rx) = tokio::sync::watch::channel(CursorShape::Arrow);
        let mut cursor_cache = cursor::Cache::default();
        let reader = tokio::spawn(async move {
            loop {
                let record = rx.receive(&mut reader).await?;
                if local_cursor && let Some(shape) = cursor_cache.visibility(&record) {
                    cursor_tx.send_replace(shape);
                }
                // Serialize recovery offers and layout grants on the control writer.
                let mut out = control_writer.lock().await;
                let mut grant = updates.borrow().clone();
                for (encoding, rect) in control_rectangles(&record) {
                    match encoding {
                        cursor::ENCODING if local_cursor => {
                            if let Some(shape) = cursor_cache.update(rect) {
                                cursor_tx.send_replace(shape);
                            }
                        }
                        1010 if grant.layout_revision == 0 => {
                            if let Some(backing) = answer_geometry(&rect[12..])?
                                && backing != grant.mode.backing
                            {
                                grant.mode.logical = backing;
                                grant.mode.backing = backing;
                                updates.send_replace(grant.clone());
                            }
                        }
                        0x44f => {
                            if rect.len() != 48 {
                                return Err(invalid("Malformed Mac control rekey."));
                            }
                            rx.rotate(&rect[16..])?;
                            out.records.rotate(&rect[16..])?;
                        }
                        -223 if !has_apple_layout => {
                            let w = u16::from_be_bytes([rect[4], rect[5]]);
                            let h = u16::from_be_bytes([rect[6], rect[7]]);
                            if Geometry::new((w, h), (w, h)).is_some() {
                                grant.layout_revision += 1;
                                if let Some(preferred) = out.pending_size.take() {
                                    let backing = if preferred.logical == (w, h) {
                                        preferred.backing
                                    } else {
                                        (w, h)
                                    };
                                    let next =
                                        Arc::new(Offer::new(backing.0, backing.1, local_cursor)?);
                                    out.send(&next.message).await?;
                                    if local_cursor {
                                        out.arm_updates((w, h), true).await?;
                                    }
                                    grant.offer = next;
                                    grant.round += 1;
                                    grant.mode.backing = backing;
                                }
                                grant.mode.logical = (w, h);
                                updates.send_replace(grant.clone());
                            }
                        }
                        0x451 => {
                            // macOS drops automatic updates across a login-window
                            // handoff, including when the display stays the same size.
                            if let Some(mode) = Geometry::layout(&rect[12..]) {
                                has_apple_layout = true;
                                out.pending_size = None;
                                grant.layout_revision += 1;
                                if self.adaptive && mode.backing != grant.mode.backing {
                                    let next = Arc::new(Offer::new(
                                        mode.backing.0,
                                        mode.backing.1,
                                        local_cursor,
                                    )?);
                                    out.send(&next.message).await?;
                                    grant.offer = next;
                                    grant.round += 1;
                                }
                                grant.mode = mode;
                                updates.send_replace(grant.clone());
                            }
                            out.arm_updates(grant.mode.logical, local_cursor).await?;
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
            receiver_key: offer.receiver.clone(),
            feedback: crypto(&offer.sender)?,
            writer,
            reader: Some(reader),
            grants,
            grant_updates,
            active,
            input_pixels: None,
            panel: self.mode,
            pending: None,
            video: VideoQueue::default(),
            last_refresh: None,
            ssrc: offer.video_ssrc,
            next_report: Instant::now(),
            video_deadline: Instant::now() + Duration::from_secs(15),

            control: self.control,
            cursor: local_cursor.then_some(cursor_rx),
        })
    }
}
impl VideoSession {
    /// Each receiver sees the latest shape immediately, including before the first picture.
    pub fn cursor_updates(&self) -> Option<tokio::sync::watch::Receiver<CursorShape>> {
        let mut cursor = self.cursor.clone()?;
        cursor.mark_changed();
        Some(cursor)
    }

    /// Drop pre-return datagrams and incomplete pictures. Keep authenticated
    /// replay windows, the negotiated packet format, and the control channel.
    pub(crate) async fn refresh(&mut self) -> io::Result<()> {
        // RTCP refresh alone does not wake a sleeping screensharingd capture
        // worker. Declare viewer activity on the existing protected session.
        let logical = self.active.mode.logical;
        {
            let mut writer = self.writer.lock().await;
            writer.send(&video_encodings(self.cursor.is_some())).await?;
            writer.arm_updates(logical, self.cursor.is_some()).await?;
        }
        'drain: loop {
            for _ in 0..256 {
                match self.udp.try_recv(&mut *self.datagram) {
                    Ok(_) => {}
                    Err(e)
                        if e.kind() == io::ErrorKind::WouldBlock
                            || datagram_path_unavailable(e.kind()) =>
                    {
                        break 'drain;
                    }
                    Err(e) => return Err(e),
                }
            }
            // A long suspension can fill the kernel queue. Yield between
            // batches while draining the old generation on this same socket.
            tokio::task::yield_now().await;
        }
        self.video.refresh();
        self.video_deadline = Instant::now() + Duration::from_secs(15);
        self.last_refresh = None;
        Ok(())
    }
    pub(crate) async fn restart_video(&mut self) -> io::Result<()> {
        let mut out = self.writer.lock().await;
        let mut grant = self.grants.borrow().clone();
        if grant.round != self.active.round {
            return Ok(());
        }
        let (width, height) = grant.mode.backing;
        let offer = Arc::new(Offer::new(width, height, self.cursor.is_some())?);
        out.send(&offer.message).await?;
        if self.cursor.is_some() {
            out.arm_updates(grant.mode.logical, true).await?;
        }
        grant.offer = offer;
        grant.round += 1;
        self.grant_updates.send_replace(grant);
        Ok(())
    }
    pub fn stats(&self) -> VideoStats {
        self.stats
    }
    pub fn dimensions(&self) -> (u16, u16) {
        self.active.mode.backing
    }
    pub(crate) fn await_late_video(&mut self) {
        self.video_deadline = Instant::now() + Duration::from_secs(15);
        self.request_refresh();
    }

    pub(crate) fn request_refresh(&mut self) {
        self.video.request_refresh = true;
    }
    pub(crate) fn geometry(&self) -> Geometry {
        self.active.mode
    }

    pub(crate) fn round(&self) -> u64 {
        self.active.round
    }

    pub(crate) fn set_input_pixels(&mut self, size: (u16, u16)) {
        self.input_pixels = Some(size);
    }

    pub(crate) fn layout_revision(&self) -> u64 {
        self.active.layout_revision
    }

    pub(crate) async fn resize(&self, mode: Geometry) -> io::Result<u64> {
        let mut out = self.writer.lock().await;
        let revision = self.grants.borrow().layout_revision;
        out.send(&mode.descriptor(Some(self.panel))).await?;
        out.pending_size = Some(mode);
        Ok(revision)
    }

    fn sync_grant(&mut self) -> io::Result<()> {
        let grant = self.grants.borrow_and_update().clone();
        if grant.round == self.active.round {
            self.active = grant;
        } else if let Some(pending) = &mut self.pending
            && pending.grant.round == grant.round
        {
            pending.grant = grant;
        } else {
            // Some hosts keep sending the previous canvas after a layout grant.
            // Map its next coherent frame to the new desktop coordinate space.
            self.active.mode.logical = grant.mode.logical;
            self.video.request_refresh = true;
            self.pending = Some(PendingMedia {
                feedback: crypto(&grant.offer.sender)?,
                probe: crypto(&grant.offer.receiver)?,
                grant,
            });
            self.next_report = Instant::now();
        }
        Ok(())
    }
    // During startup and in-place encoder restarts, the Mac temporarily unbinds
    // its UDP port. TCP still owns the session. Keep the existing media deadline.
    fn media_datagram<T>(result: io::Result<T>) -> io::Result<Option<T>> {
        match result {
            Err(e) if datagram_path_unavailable(e.kind()) => Ok(None),
            result => result.map(Some),
        }
    }
    pub async fn next_nal(&mut self) -> io::Result<VideoNal> {
        let expiry = self.video_deadline;
        loop {
            if self.grants.has_changed().unwrap_or(false) {
                self.sync_grant()?;
            }
            if let Some(nal) = self.video.take(Instant::now())? {
                if (nal.bytes[0] >> 1) & 63 <= 31 {
                    self.video_deadline = Instant::now() + Duration::from_secs(15);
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
            if now + Duration::from_secs(10) >= expiry {
                self.video.request_refresh = true;
            }
            if now >= expiry {
                return Err(crate::watch::Reason::VideoUnavailable.error(
                    "The Mac did not deliver authenticated video. Check the UDP path for High Performance screen sharing."));
            }
            if self.video.request_refresh
                && self
                    .last_refresh
                    .is_none_or(|at| now.duration_since(at) >= Duration::from_millis(250))
            {
                let mut fir = vec![0x80, 192, 0, 1];
                fir.extend(self.ssrc.to_be_bytes());
                let encrypted = self.feedback.encrypt_rtcp(&fir).map_err(io::Error::other)?;
                Self::media_datagram(self.udp.send(&encrypted).await)?;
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
                Self::media_datagram(self.udp.send(&enc).await)?;
                if let Some(pending) = &mut self.pending {
                    report[4..].copy_from_slice(&pending.grant.offer.video_ssrc.to_be_bytes());
                    let next = pending
                        .feedback
                        .encrypt_rtcp(&report)
                        .map_err(io::Error::other)?;
                    Self::media_datagram(self.udp.send(&next).await)?;
                }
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
            let Some(size) = Self::media_datagram(size)? else {
                time::sleep(Duration::from_millis(100)).await;
                continue;
            };
            self.stats.received_datagrams += 1;
            let wire = &self.datagram[..size];
            if wire.len() < 22 || wire[1] & 127 != 100 || wire[0] >> 6 != 2 {
                continue;
            }
            self.stats.video_packets += 1;
            let source = u32::from_be_bytes(wire[8..12].try_into().unwrap());
            let replacement = self
                .pending
                .as_mut()
                .and_then(|next| next.probe.decrypt_rtp(wire).ok());
            let authenticated = if let Some(packet) = replacement {
                let next = self.pending.take().unwrap();
                self.receiver_key = next.grant.offer.receiver.clone();
                self.receivers.clear();
                self.receivers.insert(source, next.probe);
                self.feedback = next.feedback;
                self.ssrc = next.grant.offer.video_ssrc;
                self.active = next.grant;
                self.video = VideoQueue::default();
                self.video.request_refresh = true;
                packet
            } else if let Some(receiver) = self.receivers.get_mut(&source) {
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
        let mut writer = self.writer.lock().await;
        let grant = self.grants.borrow().clone();
        // A release must reach the host even if a grant races the user lifting
        // a finger. Other gestures wait for the renderer to catch up.
        if buttons != 0 && self.active.mode.logical != grant.mode.logical {
            return Ok(());
        }
        let space = Geometry {
            backing: self.input_pixels.unwrap_or(grant.mode.backing),
            ..grant.mode
        };
        let (x, y) = space.desktop_point(x, y);
        let msg = writer.records.pointer(x, y, buttons);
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
