use super::{Frame, Input, Reason, Shared, Status, deadline, input::Pressed};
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
    coverage: Vec<u8>,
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
            coverage: Vec::new(),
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

    fn publish(&self, shared: &Shared, epoch: u32) {
        let mut state = shared.state.lock().unwrap();
        if !matches!(
            state.status,
            Status::Live | Status::WaitingForScreen | Status::Checking
        ) {
            return;
        }
        let Some(token) = state.recovery.issue(epoch) else {
            return;
        };
        state.recovery.ready(token);
        if let Some(frame) = state
            .frame
            .as_mut()
            .filter(|f| f.width == self.width && f.height == self.height)
            && let Some(b) = self.changed_area
        {
            // The UI still owns no reference to this pending snapshot. Bring
            // just its dirty rows up to date, preserving immutable leased frames.
            frame.token = token;
            let stride = usize::from(self.width) * 4;
            for y in b.top..b.bottom {
                let range = y * stride + b.left * 4..y * stride + b.right * 4;
                frame.pixels[range.clone()].copy_from_slice(&self.pixels[range]);
            }
        } else {
            state.frame = Some(Frame {
                token,
                width: self.width,
                height: self.height,
                pixels: self.pixels.clone().into_boxed_slice(),
            });
        }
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
    if !live {
        desktop.coverage.resize(desktop.pixels.len() / 4, 0);
    }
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
                if !live && !resized {
                    let stride = usize::from(desktop.width);
                    for row in usize::from(y)..usize::from(y) + usize::from(h) {
                        let at = row * stride + usize::from(x);
                        desktop.coverage[at..at + usize::from(w)].fill(1);
                    }
                }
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
    let epoch = shared.epoch();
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
            let (generation, event) = tokio::select! {
                biased;
                _ = &mut stop => {
                    pressed.send(&mut *writer.lock().await, Input::Release, geometry.get()).await?;
                    return Ok(());
                }
                event = shared.input.next_event() => event,
            };
            let mut output = writer.lock().await;
            if shared.input.current(generation) {
                pressed.send(&mut *output, event, geometry.get()).await?;
            }
        }
    };
    tokio::select! {
        result = read_frames(stream, desktop, &shared, &writer, &geometry, epoch) => result,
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
    mut epoch: u32,
) -> io::Result<()> {
    let mut first_frame_deadline = time::Instant::now() + Duration::from_secs(30);
    let mut baseline = false;
    let mut changes = shared.changed.subscribe();
    loop {
        let activity = Cell::new(time::Instant::now());
        let (changed, resized) = {
            // Preserve the partially consumed RFB message when an observation
            // arrives. Drain its response before requesting a new full baseline.
            let response = read_update(&mut stream, &mut desktop, baseline, &activity, shared);
            tokio::pin!(response);
            loop {
                if !shared.active() {
                    changes.changed().await.map_err(io::Error::other)?;
                    continue;
                }
                if epoch != shared.epoch() {
                    // Wake the old outstanding request (possibly incremental).
                    // Its answer is consumed and discarded, even if full-sized.
                    let mut output = writer.lock().await;
                    deadline(async {
                        set_encodings(&mut *output).await?;
                        output.write_all(&PIXEL_PROBE).await
                    })
                    .await?;
                }
                if baseline && epoch == shared.epoch() {
                    if let Some(result) =
                        monitored_update(response.as_mut(), shared, writer, &activity, &mut changes)
                            .await?
                    {
                        break result;
                    }
                } else {
                    let expires = if epoch == shared.epoch() {
                        first_frame_deadline
                    } else {
                        time::Instant::now() + Duration::from_secs(15)
                    };
                    tokio::select! {
                        biased;
                        _ = changes.changed() => continue,
                        result = time::timeout_at(expires, response.as_mut()) => break result
                            .map_err(|_| Reason::ScreenStalled.error("No complete desktop arrived. Wake the computer and check screen sharing."))??,
                    }
                }
            }
        };
        geometry.set((desktop.width, desktop.height));
        if resized {
            let mut s = shared.state.lock().unwrap();
            if matches!(
                s.status,
                Status::Live | Status::Checking | Status::WaitingForScreen
            ) {
                shared.invalidate(&mut s, Reason::ScreenStalled);
            }
        }
        let current = shared.epoch();
        if epoch != current {
            epoch = current;
            desktop.coverage.clear();
            baseline = false;
            first_frame_deadline = time::Instant::now() + Duration::from_secs(30);
        } else if changed && (baseline || !desktop.coverage.contains(&0)) {
            desktop.publish(shared, epoch);
            baseline = true;
        } else {
            time::sleep(Duration::from_millis(25)).await;
        }
        deadline(desktop.request(&mut *writer.lock().await, baseline)).await?;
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
    changes: &mut tokio::sync::watch::Receiver<()>,
) -> io::Result<Option<T>> {
    tokio::pin!(response);
    // Race notifications only against reads. Finish each outbound RFB message
    // before handling another observation, including on a congested socket.
    for (step, seconds) in [6, 1, 2, 15].into_iter().enumerate() {
        tokio::select! {
            biased;
            _ = changes.changed() => return Ok(None),
            result = until_idle(response.as_mut(), activity, Duration::from_secs(seconds)) => {
                if let Some(result) = result { return result.map(Some); }
            }
        }
        match step {
            0 => deadline(writer.lock().await.write_all(&PIXEL_PROBE)).await?,
            1 => {
                // A sleeping Mac can still read control. Repeating the agreed
                // encodings declares viewer activity without injecting input.
                let mut output = writer.lock().await;
                deadline(async {
                    set_encodings(&mut *output).await?;
                    output.write_all(&PIXEL_PROBE).await
                })
                .await?;
            }
            2 => shared.checking(),
            _ => return Err(Reason::ScreenStalled.error(
                "The remote desktop stopped responding. Wake the computer and check the network.",
            )),
        }
    }
    unreachable!()
}

// Bound active parsing time without letting OS suspension consume the budget
// on a partly received rectangle. The same future retains the parser position.
async fn message_deadline<T>(
    read: impl Future<Output = io::Result<T>>,
    shared: &Shared,
) -> io::Result<T> {
    let mut changes = shared.changed.subscribe();
    let mut epoch = shared.epoch();
    let mut expires = time::Instant::now() + Duration::from_secs(30);
    tokio::pin!(read);
    loop {
        if !shared.active() {
            changes.changed().await.map_err(io::Error::other)?;
            continue;
        }
        let current = shared.epoch();
        if epoch != current {
            epoch = current;
            expires = time::Instant::now() + Duration::from_secs(30);
        }
        tokio::select! {
            biased;
            _ = changes.changed() => continue,
            result = time::timeout_at(expires, read.as_mut()) => return result
                .map_err(|_| io::Error::new(io::ErrorKind::TimedOut, "A screen sharing message timed out."))?,
        }
    }
}

async fn read_update(
    stream: &mut (impl AsyncRead + Unpin),
    desktop: &mut Desktop,
    live: bool,
    activity: &Cell<time::Instant>,
    shared: &Shared,
) -> io::Result<(bool, bool)> {
    loop {
        match stream.read_u8().await? {
            0 => {
                activity.set(time::Instant::now());
                return message_deadline(
                    update(&mut FrameReader { stream, activity }, desktop, live),
                    shared,
                )
                .await;
            }
            2 => {} // Bell
            3 => {
                message_deadline(
                    async {
                        stream.read_exact(&mut [0; 3]).await?;
                        skip_string(stream, 1024 * 1024).await
                    },
                    shared,
                )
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
    async fn pocket_releases_sent_input_and_requires_presentation_of_identical_fresh_frame() {
        use super::super::{State, Status, input::Queue};
        use std::sync::Mutex;
        use tokio::sync::oneshot;

        let shared = Arc::new(Shared {
            changed: tokio::sync::watch::channel(()).0,
            login: Default::default(),
            cursor: Default::default(),
            video: Default::default(),
            preference: Default::default(),
            host_key: Default::default(),
            state: Mutex::new(State {
                recovery: Default::default(),
                diagnostic: None,
                status: Status::WaitingForScreen,
                frame: None,
            }),
            input: Queue::default(),
            control: true,
        });
        let session = super::super::WatchSession {
            shared: shared.clone(),
            cancel: Some(oneshot::channel().0),
        };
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
            while shared.state.lock().unwrap().frame.is_none() {
                tokio::task::yield_now().await;
            }
            let initial = session.take_frame().unwrap();
            assert!(!session.send_input(Input::Move(1, 1)));
            assert!(session.presented(initial.token));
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
            session.observe_activity(false);
            assert!(!session.send_input(Input::Move(1, 1)));
            socket.read_exact(&mut received).await.unwrap();
            assert_eq!(received, [4, 0, 0, 0, 0, 0, 0xff, 0xe1, 5, 0, 0, 0, 0, 0]);
            session.observe_activity(true);
            socket.read_exact(&mut [0; 20]).await.unwrap(); // SetEncodings
            let mut request = [0; 10];
            socket.read_exact(&mut request).await.unwrap();
            assert_eq!(request, PIXEL_PROBE);
            socket.write_all(&frame).await.unwrap(); // answers the old outstanding request
            socket.read_exact(&mut request).await.unwrap();
            assert_eq!(request[1], 0); // full refresh
            assert!(session.take_frame().is_none());
            socket.write_all(&frame).await.unwrap(); // identical fresh response
            socket.read_exact(&mut request).await.unwrap();
            let fresh = session.take_frame().unwrap();
            assert_eq!(fresh.pixels, initial.pixels);
            assert!(!session.presented(initial.token));
            assert!(!session.send_input(Input::Move(0, 0)));
            assert!(session.presented(fresh.token));
            assert!(session.send_input(Input::Move(0, 0)));
            socket.read_exact(&mut received[..6]).await.unwrap();
            assert_eq!(received[..6], [5, 0, 0, 0, 0, 0]);
            stop.send(()).unwrap();
            assert_eq!(socket.read(&mut received).await.unwrap(), 0);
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
            changed: tokio::sync::watch::channel(()).0,
            login: Default::default(),
            cursor: Default::default(),
            video: Default::default(),
            preference: Default::default(),
            host_key: Default::default(),
            state: std::sync::Mutex::new(State {
                recovery: Default::default(),
                diagnostic: None,
                status: Status::Live,
                frame: None,
            }),
            input: Queue::default(),
            control: true,
        });
        WatchSession {
            shared,
            cancel: Some(tokio::sync::oneshot::channel().0),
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
        let (_tx, mut observations) = tokio::sync::watch::channel(());
        let check = monitored_update(
            async {
                answer.await.unwrap();
                Ok(())
            },
            &session.shared,
            &writer,
            &activity,
            &mut observations,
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
        assert_eq!(session.status(), Status::Checking);
        assert!(!session.send_input(Input::Move(4, 5)));
    }

    #[tokio::test(start_paused = true)]
    async fn partial_message_survives_long_suspension_on_the_same_stream() {
        let session = live_session();
        let (mut peer, mut input) = tokio::io::duplex(4);
        let read = message_deadline(
            async {
                let mut bytes = [0; 2];
                input.read_exact(&mut bytes).await?;
                Ok(bytes)
            },
            &session.shared,
        );
        let interrupt = async {
            peer.write_u8(1).await.unwrap();
            tokio::task::yield_now().await;
            session.observe_activity(false);
            time::advance(Duration::from_secs(90)).await;
            session.observe_activity(true);
            peer.write_u8(2).await.unwrap();
        };
        let (result, ()) = tokio::join!(read, interrupt);
        assert_eq!(result.unwrap(), [1, 2]);
    }

    #[tokio::test(start_paused = true)]
    async fn progressing_raw_frame_does_not_trigger_liveness_probe() {
        let session = live_session();
        let activity = Cell::new(time::Instant::now());
        let (mut peer, mut socket) = tokio::io::duplex(128);
        let writer = tokio::sync::Mutex::new(Vec::new());
        let mut desktop = Desktop::new(1, 1).unwrap();
        let response = read_update(&mut socket, &mut desktop, true, &activity, &session.shared);
        let host = async {
            peer.write_all(&[0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0])
                .await
                .unwrap();
            for _ in 0..4 {
                time::sleep(Duration::from_secs(4)).await;
                peer.write_u8(1).await.unwrap();
            }
        };
        let (_tx, mut observations) = tokio::sync::watch::channel(());
        let (result, ()) = tokio::join!(
            monitored_update(
                response,
                &session.shared,
                &writer,
                &activity,
                &mut observations
            ),
            host
        );
        assert_eq!(result.unwrap(), Some((true, false)));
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
