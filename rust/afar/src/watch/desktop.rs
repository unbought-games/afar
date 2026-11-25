use super::{Frame, Input, Shared, Status, deadline, input::Pressed};
use std::{
    cell::Cell,
    future::Future,
    io,
    pin::Pin,
    sync::Arc,
    task::{Context, Poll},
    time::Duration,
};
use tokio::{
    io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, BufReader, ReadBuf},
    net::TcpStream,
    time,
};

const PIXEL_PROBE: [u8; 10] = [3, 0, 0, 0, 0, 0, 0, 1, 0, 1];
const MAX_PIXELS: usize = 8_847_360; // Includes 4096 × 2160.
#[derive(Copy, Clone)]
struct Bounds {
    left: usize,
    top: usize,
    right: usize,
    bottom: usize,
}

struct Desktop {
    inflater: flate2::Decompress,
    changed_area: Option<Bounds>,
    width: u16,
    height: u16,
    pixels: Vec<u8>,
}

impl Desktop {
    fn new(w: u16, h: u16) -> io::Result<Self> {
        let n = usize::from(w) * usize::from(h);
        if n == 0 || n > MAX_PIXELS {
            return Err(io::Error::other(
                "Desktop dimensions exceed the view-only memory limit.",
            ));
        }
        Ok(Self {
            inflater: flate2::Decompress::new(true),
            changed_area: None,
            width: w,
            height: h,
            pixels: vec![0; n * 4],
        })
    }

    fn changed(&mut self, left: usize, top: usize, width: usize, height: usize) {
        let right = left + width;
        let bottom = top + height;
        self.changed_area = Some(match self.changed_area {
            None => Bounds {
                left,
                top,
                right,
                bottom,
            },
            Some(b) => Bounds {
                left: left.min(b.left),
                top: top.min(b.top),
                right: right.max(b.right),
                bottom: bottom.max(b.bottom),
            },
        });
    }

    fn publish(&self, shared: &Shared) {
        let mut state = shared.state.lock().unwrap();
        if let Some(frame) = state
            .frame
            .as_mut()
            .filter(|f| f.width == self.width && f.height == self.height)
            && let Some(b) = self.changed_area
        {
            // The UI still owns no reference to this pending snapshot. Bring
            // just its dirty rows up to date, preserving immutable leased frames.
            let stride = usize::from(self.width) * 4;
            for y in b.top..b.bottom {
                let range = y * stride + b.left * 4..y * stride + b.right * 4;
                frame.pixels[range.clone()].copy_from_slice(&self.pixels[range]);
            }
        } else {
            state.frame = Some(Frame {
                width: self.width,
                height: self.height,
                pixels: self.pixels.clone().into_boxed_slice(),
            });
        }
        state.status = Status::Live;
    }

    async fn compressed(
        &mut self,
        stream: &mut (impl AsyncRead + Unpin),
        x: usize,
        y: usize,
        w: usize,
        h: usize,
    ) -> io::Result<bool> {
        let stride = usize::from(self.width) * 4;
        if w == 0 || h == 0 || x + w > usize::from(self.width) || y + h > usize::from(self.height) {
            return Err(io::Error::other("Invalid compressed rectangle."));
        }
        let row = w * 4;
        let expected = row * h;
        let mut left = stream.read_u32().await? as usize;
        if left == 0 || left > expected + expected / 16 + 1024 {
            return Err(io::Error::other(
                "Compressed rectangle exceeds its byte budget.",
            ));
        }
        let mut input = [0u8; 8192];
        let mut output = [0u8; 8192];
        let mut written = 0;
        let mut damage = false;
        while left > 0 {
            let size = left.min(input.len());
            stream.read_exact(&mut input[..size]).await?;
            left -= size;
            let mut src = &input[..size];
            loop {
                let (before_in, before_out) = (self.inflater.total_in(), self.inflater.total_out());
                let status = self
                    .inflater
                    .decompress(src, &mut output, flate2::FlushDecompress::Sync)
                    .map_err(io::Error::other)?;
                let used = (self.inflater.total_in() - before_in) as usize;
                let count = (self.inflater.total_out() - before_out) as usize;
                src = &src[used..];
                if written + count > expected {
                    return Err(io::Error::other(
                        "Compressed rectangle expanded beyond its bounds.",
                    ));
                }
                let mut chunk = &output[..count];
                while !chunk.is_empty() {
                    let offset = written % row;
                    let n = chunk.len().min(row - offset);
                    let start = (y + written / row) * stride + x * 4 + offset;
                    let dst = &mut self.pixels[start..start + n];
                    damage |= expected != 4 || *dst != chunk[..n];
                    dst.copy_from_slice(&chunk[..n]);
                    written += n;
                    chunk = &chunk[n..];
                }
                if status == flate2::Status::StreamEnd {
                    if !src.is_empty() || left != 0 {
                        return Err(io::Error::other(
                            "Unexpected data after compressed rectangle.",
                        ));
                    }
                    self.inflater.reset(true);
                    break;
                }
                if src.is_empty() && count < output.len() {
                    break;
                }
                if count == 0 && used == 0 {
                    return Err(io::Error::other("Invalid compressed screen data."));
                }
            }
        }
        if written != expected {
            return Err(io::Error::other("Incomplete compressed screen rectangle."));
        }
        Ok(damage)
    }

    async fn request(
        &self,
        socket: &mut (impl AsyncWrite + Unpin),
        incremental: bool,
    ) -> io::Result<()> {
        let mut msg = [3, u8::from(incremental), 0, 0, 0, 0, 0, 0, 0, 0];
        msg[6..8].copy_from_slice(&self.width.to_be_bytes());
        msg[8..].copy_from_slice(&self.height.to_be_bytes());
        socket.write_all(&msg).await
    }

    async fn raw(
        &mut self,
        stream: &mut (impl AsyncRead + Unpin),
        x: usize,
        y: usize,
        w: usize,
        h: usize,
    ) -> io::Result<bool> {
        let stride = usize::from(self.width);
        if w == 0 || h == 0 || x + w > stride || y + h > usize::from(self.height) {
            return Err(io::Error::other("Invalid rectangle in screen update."));
        }
        if w == 1 && h == 1 {
            // Idle probes on a static desktop should not copy and redraw the entire screen.
            let start = (y * stride + x) * 4;
            let pixel = &mut self.pixels[start..start + 4];
            let mut next = [0; 4];
            stream.read_exact(&mut next).await?;
            let changed = *pixel != next;
            pixel.copy_from_slice(&next);
            return Ok(changed);
        }
        if w == stride {
            stream
                .read_exact(&mut self.pixels[y * stride * 4..(y + h) * stride * 4])
                .await?;
        } else {
            for row in y..y + h {
                let start = (row * stride + x) * 4;
                stream
                    .read_exact(&mut self.pixels[start..start + w * 4])
                    .await?;
            }
        }
        Ok(true)
    }
}

async fn initialize(stream: &mut BufReader<TcpStream>) -> io::Result<Desktop> {
    stream.get_mut().write_u8(1).await?; // Share the existing console.
    let w = stream.read_u16().await?;
    let h = stream.read_u16().await?;
    let mut format = [0; 16];
    stream.read_exact(&mut format).await?;
    skip_string(stream, 4096).await?;
    let desktop = Desktop::new(w, h)?;
    // 32-bit little-endian true color, B G R X in memory.
    stream
        .get_mut()
        .write_all(&[
            0, 0, 0, 0, 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0,
        ])
        .await?;
    set_encodings(stream.get_mut()).await?;
    desktop.request(stream.get_mut(), false).await?;
    Ok(desktop)
}

async fn set_encodings(writer: &mut (impl AsyncWrite + Unpin)) -> io::Result<()> {
    let mut encodings = vec![2, 0, 0, 4];
    for encoding in [6i32, 0, -223, -224] {
        encodings.extend(encoding.to_be_bytes());
    }
    writer.write_all(&encodings).await
}

async fn skip_string(stream: &mut (impl AsyncRead + Unpin), max: usize) -> io::Result<()> {
    let n = stream.read_u32().await? as usize;
    if n > max {
        return Err(io::Error::other("Server sent too much metadata."));
    }
    let mut scratch = [0; 2048];
    let mut left = n;
    while left > 0 {
        let size = left.min(scratch.len());
        stream.read_exact(&mut scratch[..size]).await?;
        left -= size;
    }
    Ok(())
}

async fn update(
    stream: &mut (impl AsyncRead + Unpin),
    desktop: &mut Desktop,
    live: bool,
) -> io::Result<(bool, bool)> {
    stream.read_u8().await?;
    let count = usize::from(stream.read_u16().await?);
    desktop.changed_area = None;
    let mut changed = false;
    let mut resized = false;
    let mut work = 0;
    for i in 0..count {
        if i >= 8192 {
            return Err(io::Error::other("Excessive rectangle count."));
        }
        let x = stream.read_u16().await?;
        let y = stream.read_u16().await?;
        let w = stream.read_u16().await?;
        let h = stream.read_u16().await?;
        match stream.read_i32().await? {
            encoding @ (0 | 6) => {
                work += u64::from(w) * u64::from(h);
                if work > 4 * MAX_PIXELS as u64 {
                    return Err(io::Error::other("Excessive screen update size."));
                }
                let damage = if encoding == 6 {
                    desktop
                        .compressed(stream, x.into(), y.into(), w.into(), h.into())
                        .await?
                } else {
                    desktop
                        .raw(stream, x.into(), y.into(), w.into(), h.into())
                        .await?
                };
                if damage || !live || resized {
                    desktop.changed(x.into(), y.into(), w.into(), h.into());
                    changed = true;
                }
            }
            -224 => break, // LastRect
            -223 => {
                let mut next = Desktop::new(w, h)?;
                // The zlib history belongs to the connection across resizes.
                std::mem::swap(&mut desktop.inflater, &mut next.inflater);
                *desktop = next;
                changed = false;
                resized = true;
            }
            _ => {
                return Err(io::Error::other(
                    "Server selected an unsupported screen encoding.",
                ));
            }
        }
    }
    Ok((changed, resized))
}

pub(super) async fn watch(
    socket: TcpStream,
    shared: Arc<Shared>,
    mut stop: tokio::sync::oneshot::Receiver<()>,
) -> io::Result<()> {
    let mut stream = BufReader::new(socket);
    let desktop = tokio::select! {
        _ = &mut stop => return Ok(()),
        result = deadline(initialize(&mut stream)) => result?,
    };
    let (stream, writer) = tokio::io::split(stream);
    let writer = tokio::sync::Mutex::new(writer);
    let geometry = std::cell::Cell::new((desktop.width, desktop.height));
    let controls = async {
        let mut pressed = Pressed::default();
        loop {
            let event = tokio::select! {
                biased;
                _ = &mut stop => {
                    pressed.send(&mut *writer.lock().await, Input::Release, geometry.get()).await?;
                    return Ok(());
                }
                event = shared.input.next() => event,
            };
            pressed
                .send(&mut *writer.lock().await, event, geometry.get())
                .await?;
        }
    };
    tokio::select! {
        result = read_frames(stream, desktop, &shared, &writer, &geometry) => result,
        result = controls => result,
    }
    .map_err(|err| match err.kind() {
        io::ErrorKind::UnexpectedEof
        | io::ErrorKind::ConnectionReset
        | io::ErrorKind::ConnectionAborted
        | io::ErrorKind::BrokenPipe => {
            io::Error::new(err.kind(), "The screen sharing connection closed.")
        }
        _ => err,
    })
}

async fn read_frames(
    mut stream: impl AsyncRead + Unpin,
    mut desktop: Desktop,
    shared: &Shared,
    writer: &tokio::sync::Mutex<impl AsyncWrite + Unpin>,
    geometry: &std::cell::Cell<(u16, u16)>,
) -> io::Result<()> {
    let first_frame_deadline = time::Instant::now() + Duration::from_secs(30);
    let mut live = false;
    loop {
        let activity = Cell::new(time::Instant::now());
        let response = read_update(&mut stream, &mut desktop, live, &activity);
        let (changed, resized) = if live {
            monitored_update(response, shared, writer, &activity).await?
        } else {
            time::timeout_at(first_frame_deadline, response)
                .await
                .map_err(|_| io::Error::other("Timed out waiting for the first screen."))??
        };
        geometry.set((desktop.width, desktop.height));
        if resized {
            shared.state.lock().unwrap().frame = None;
        }
        if changed {
            desktop.publish(shared);
            live = true;
        } else if !resized {
            // Some servers answer empty requests immediately on a static desktop.
            time::sleep(Duration::from_millis(25)).await;
        }
        deadline(desktop.request(&mut *writer.lock().await, !resized)).await?;
    }
}

// Only framebuffer bytes count as progress. A busy clipboard or Bell stream
// cannot disguise a stalled screen; a large Raw frame can arrive progressively.
struct FrameReader<'a, R> {
    stream: &'a mut R,
    activity: &'a Cell<time::Instant>,
}
impl<R: AsyncRead + Unpin> AsyncRead for FrameReader<'_, R> {
    fn poll_read(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        let before = buf.filled().len();
        let result = Pin::new(&mut *self.stream).poll_read(cx, buf);
        if buf.filled().len() > before {
            self.activity.set(time::Instant::now());
        }
        result
    }
}

async fn until_idle<F: Future>(
    mut task: Pin<&mut F>,
    activity: &Cell<time::Instant>,
    limit: Duration,
) -> Option<F::Output> {
    let started = time::Instant::now();
    loop {
        let observed = activity.get();
        if let Ok(result) = time::timeout_at(observed.max(started) + limit, task.as_mut()).await {
            return Some(result);
        }
        if observed == activity.get() {
            return None;
        }
    }
}

// Keep one parser future across all deadlines. Cancelling a partially read
// rectangle or clipboard message would lose the byte position in the RFB stream.
async fn monitored_update<T>(
    response: impl Future<Output = io::Result<T>>,
    shared: &Shared,
    writer: &tokio::sync::Mutex<impl AsyncWrite + Unpin>,
    activity: &Cell<time::Instant>,
) -> io::Result<T> {
    tokio::pin!(response);
    if let Some(result) = until_idle(response.as_mut(), activity, Duration::from_secs(6)).await {
        return result;
    }
    // Incremental requests may stay unanswered forever on a static desktop.
    // A non-incremental request for one pixel requires fresh framebuffer data.
    let probe = async {
        writer.lock().await.write_all(&PIXEL_PROBE).await?;
        response.await
    };
    tokio::pin!(probe);
    if let Some(result) = until_idle(probe.as_mut(), activity, Duration::from_secs(1)).await {
        return result;
    }
    // On macOS 26.3.1 screensharingd keeps reading the socket while its
    // framebuffer worker waits for display wake. SetEncodings declares viewer
    // activity on that host. Repeat the negotiated list once, then request a
    // pixel; only an actual framebuffer reply restores the live state.
    let wake = async {
        let mut output = writer.lock().await;
        set_encodings(&mut *output).await?;
        output.write_all(&PIXEL_PROBE).await
    };
    let recovery = async {
        let ((), result) = tokio::try_join!(wake, probe)?;
        Ok(result)
    };
    tokio::pin!(recovery);
    // Give an ordinary display wake the rest of the original three-second
    // probe grace period before pausing input or showing a connection warning.
    if let Some(result) = until_idle(recovery.as_mut(), activity, Duration::from_secs(2)).await {
        return result;
    }
    shared.checking();
    let result = until_idle(recovery.as_mut(), activity, Duration::from_secs(15))
        .await
        .ok_or_else(|| {
            io::Error::new(
                io::ErrorKind::TimedOut,
                "The remote desktop stopped responding.",
            )
        })?;
    if result.is_ok() {
        shared.state.lock().unwrap().status = super::Status::Live;
    }
    result
}

async fn read_update(
    stream: &mut (impl AsyncRead + Unpin),
    desktop: &mut Desktop,
    live: bool,
    activity: &Cell<time::Instant>,
) -> io::Result<(bool, bool)> {
    loop {
        match stream.read_u8().await? {
            0 => {
                activity.set(time::Instant::now());
                return deadline(update(&mut FrameReader { stream, activity }, desktop, live))
                    .await;
            }
            2 => {} // Bell
            3 => {
                deadline(async {
                    stream.read_exact(&mut [0; 3]).await?;
                    skip_string(stream, 1024 * 1024).await
                })
                .await?;
            }
            _ => return Err(io::Error::other("Unsupported screen sharing message.")),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rejects_empty_or_oversize_desktops_before_allocating() {
        assert!(Desktop::new(0, 1024).is_err());
        assert!(Desktop::new(u16::MAX, u16::MAX).is_err());
    }

    #[tokio::test]
    async fn input_and_release_reach_peer_while_frame_is_unconsumed() {
        use super::super::{State, Status, input::Queue};
        use std::sync::Mutex;
        use tokio::sync::oneshot;

        let shared = Arc::new(Shared {
            video: Default::default(),
            preference: Default::default(),
            host_key: Default::default(),
            state: Mutex::new(State {
                status: Status::WaitingForScreen,
                frame: None,
            }),
            input: Queue::default(),
            control: true,
        });
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let (client, server) = tokio::join!(
            TcpStream::connect(listener.local_addr().unwrap()),
            listener.accept()
        );
        let (stop, stopped) = oneshot::channel();
        let peer = async {
            let mut socket = server.unwrap().0;
            assert_eq!(socket.read_u8().await.unwrap(), 1);
            // ServerInit: a single pixel, empty desktop name.
            let mut init = [0; 24];
            init[1] = 1;
            init[3] = 1;
            socket.write_all(&init).await.unwrap();
            socket.read_exact(&mut [0; 50]).await.unwrap(); // format, encodings, first request
            let mut frame = [0; 20];
            frame[3] = 1;
            frame[9] = 1;
            frame[11] = 1;
            socket.write_all(&frame).await.unwrap();
            while shared.state.lock().unwrap().status != Status::Live {
                tokio::task::yield_now().await;
            }
            shared.input.push(Input::Key {
                keysym: 0xffe1,
                down: true,
            });
            shared.input.push(Input::Button {
                x: 0,
                y: 0,
                button: 1,
                down: true,
            });
            let mut incremental = [0; 10];
            socket.read_exact(&mut incremental).await.unwrap();
            assert_eq!(incremental, [3, 1, 0, 0, 0, 0, 0, 1, 0, 1]);
            let mut received = [0; 14];
            socket.read_exact(&mut received).await.unwrap();
            assert_eq!(received, [4, 1, 0, 0, 0, 0, 0xff, 0xe1, 5, 1, 0, 0, 0, 0]);
            stop.send(()).unwrap();
            socket.read_exact(&mut received).await.unwrap();
            assert_eq!(received, [4, 0, 0, 0, 0, 0, 0xff, 0xe1, 5, 0, 0, 0, 0, 0]);
        };
        time::timeout(Duration::from_secs(3), async {
            let (result, ()) = tokio::join!(watch(client.unwrap(), shared.clone(), stopped), peer);
            result.unwrap();
        })
        .await
        .unwrap();
    }

    fn live_session() -> super::super::WatchSession {
        use super::super::{State, Status, WatchSession, input::Queue};
        let shared = Arc::new(Shared {
            video: Default::default(),
            preference: Default::default(),
            host_key: Default::default(),
            state: std::sync::Mutex::new(State {
                status: Status::Live,
                frame: None,
            }),
            input: Queue::default(),
            control: true,
        });
        WatchSession {
            shared,
            cancel: Some(tokio::sync::oneshot::channel().0),
            login: None,
        }
    }

    #[tokio::test(start_paused = true)]
    async fn quiet_desktop_delayed_probe_pauses_input_until_same_session_replies() {
        use super::super::Status;
        let session = live_session();
        let activity = Cell::new(time::Instant::now());
        let (mut peer, socket) = tokio::io::duplex(128);
        let writer = tokio::sync::Mutex::new(socket);
        let (reply, answer) = tokio::sync::oneshot::channel();
        let check = monitored_update(
            async {
                answer.await.unwrap();
                Ok(())
            },
            &session.shared,
            &writer,
            &activity,
        );
        let host = async {
            let mut probe = [0; 10];
            peer.read_exact(&mut probe).await.unwrap();
            assert_eq!(probe, [3, 0, 0, 0, 0, 0, 0, 1, 0, 1]);
            assert_eq!(session.status(), Status::Live);
            assert!(session.send_input(Input::Move(2, 3)));
            let mut encodings = [0; 20];
            peer.read_exact(&mut encodings).await.unwrap();
            assert_eq!(
                encodings,
                [
                    2, 0, 0, 4, 0, 0, 0, 6, 0, 0, 0, 0, 255, 255, 255, 33, 255, 255, 255, 32
                ]
            );
            peer.read_exact(&mut probe).await.unwrap();
            assert_eq!(probe, PIXEL_PROBE);
            assert_eq!(session.status(), Status::Live);
            time::sleep(Duration::from_secs(3)).await;
            assert_eq!(session.status(), Status::Checking);
            assert!(!session.send_input(Input::Move(3, 4)));
            assert!(session.shared.input.next().await == Input::Release);
            reply.send(()).unwrap();
        };
        let (result, ()) =
            time::timeout(Duration::from_secs(30), async { tokio::join!(check, host) })
                .await
                .expect("timed out waiting for the display wake exchange");
        result.unwrap();
        assert_eq!(session.status(), Status::Live);
        assert!(session.send_input(Input::Move(4, 5)));
        assert!(session.shared.input.next().await == Input::Move(4, 5));
    }

    #[tokio::test(start_paused = true)]
    async fn progressing_raw_frame_does_not_trigger_liveness_probe() {
        let session = live_session();
        let activity = Cell::new(time::Instant::now());
        let (mut peer, mut socket) = tokio::io::duplex(128);
        let writer = tokio::sync::Mutex::new(Vec::new());
        let mut desktop = Desktop::new(1, 1).unwrap();
        let response = read_update(&mut socket, &mut desktop, true, &activity);
        let host = async {
            peer.write_all(&[0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0])
                .await
                .unwrap();
            for _ in 0..4 {
                time::sleep(Duration::from_secs(4)).await;
                peer.write_u8(1).await.unwrap();
            }
        };
        let (result, ()) = tokio::join!(
            monitored_update(response, &session.shared, &writer, &activity),
            host
        );
        assert_eq!(result.unwrap(), (true, false));
        assert!(writer.into_inner().is_empty());
    }

    #[tokio::test]
    async fn rejects_rectangle_outside_screen_before_reading_pixels() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let (_client, server) = tokio::join!(
            TcpStream::connect(listener.local_addr().unwrap()),
            listener.accept()
        );
        let mut stream = BufReader::new(server.unwrap().0);
        let mut desktop = Desktop::new(5, 3).unwrap();
        assert!(desktop.raw(&mut stream, 4, 0, 2, 1).await.is_err());
        assert!(desktop.raw(&mut stream, 0, 2, 1, 2).await.is_err());
    }
    #[tokio::test]
    async fn zlib_history_spans_rectangles_and_decoding_is_bounded() {
        use std::io::Write;
        let mut encoder = flate2::write::ZlibEncoder::new(Vec::new(), flate2::Compression::fast());
        let mut desktop = Desktop::new(64, 64).unwrap();
        let pixels: Vec<u8> = (0..64 * 64 * 4).map(|i| (i % 251) as u8).collect();
        encoder.write_all(&pixels).unwrap();
        encoder.flush().unwrap();
        let first = encoder.get_ref().len();
        let wire = |block: &[u8]| {
            let mut bytes = (block.len() as u32).to_be_bytes().to_vec();
            bytes.extend(block);
            bytes
        };
        assert!(
            desktop
                .compressed(&mut wire(encoder.get_ref()).as_slice(), 0, 0, 64, 64)
                .await
                .unwrap()
        );
        assert_eq!(desktop.pixels, pixels);
        // The second compressed rectangle references the previous dictionary.
        encoder.write_all(&pixels[100..420]).unwrap();
        encoder.flush().unwrap();
        assert!(
            desktop
                .compressed(
                    &mut wire(&encoder.get_ref()[first..]).as_slice(),
                    3,
                    4,
                    8,
                    10
                )
                .await
                .unwrap()
        );
        assert_eq!(&desktop.pixels[(4 * 64 + 3) * 4..][..32], &pixels[100..132]);
        let mut other = Desktop::new(1, 1).unwrap();
        assert!(
            other
                .compressed(
                    &mut wire(&encoder.get_ref()[..first]).as_slice(),
                    0,
                    0,
                    1,
                    1
                )
                .await
                .is_err()
        );
    }
}
