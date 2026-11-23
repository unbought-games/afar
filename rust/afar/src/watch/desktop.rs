use super::{Frame, Input, Shared, deadline, input::Pressed};
use std::{io, sync::Arc, time::Duration};
use tokio::{
    io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, BufReader},
    net::TcpStream,
    time,
};

const MAX_PIXELS: usize = 8_847_360; // Includes 4096 × 2160.
struct Desktop {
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
            width: w,
            height: h,
            pixels: vec![0; n * 4],
        })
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
    ) -> io::Result<()> {
        let stride = usize::from(self.width);
        if w == 0 || h == 0 || x + w > stride || y + h > usize::from(self.height) {
            return Err(io::Error::other("Invalid rectangle in Mac screen update."));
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
        Ok(())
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
    let mut encodings = vec![2, 0, 0, 3];
    for encoding in [0i32, -223, -224] {
        encodings.extend(encoding.to_be_bytes());
    }
    stream.get_mut().write_all(&encodings).await?;
    desktop.request(stream.get_mut(), false).await?;
    Ok(desktop)
}

async fn skip_string(stream: &mut (impl AsyncRead + Unpin), max: usize) -> io::Result<()> {
    let n = stream.read_u32().await? as usize;
    if n > max {
        return Err(io::Error::other("Mac sent too much metadata."));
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
) -> io::Result<(bool, bool)> {
    stream.read_u8().await?;
    let count = usize::from(stream.read_u16().await?);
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
            0 => {
                work += u64::from(w) * u64::from(h);
                if work > 4 * MAX_PIXELS as u64 {
                    return Err(io::Error::other("Excessive screen update size."));
                }
                desktop
                    .raw(stream, x.into(), y.into(), w.into(), h.into())
                    .await?;
                changed = true;
            }
            -224 => break, // LastRect
            -223 => {
                *desktop = Desktop::new(w, h)?;
                changed = false;
                resized = true;
            }
            _ => {
                return Err(io::Error::other(
                    "Mac selected an unsupported screen encoding.",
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
        let kind = if live {
            stream.read_u8().await?
        } else {
            time::timeout_at(first_frame_deadline, stream.read_u8())
                .await
                .map_err(|_| io::Error::other("Timed out waiting for the first screen."))??
        };
        match kind {
            0 => {
                let (changed, resized) = deadline(update(&mut stream, &mut desktop)).await?;
                geometry.set((desktop.width, desktop.height));
                if changed {
                    shared.publish(Frame {
                        width: desktop.width,
                        height: desktop.height,
                        pixels: desktop.pixels.clone().into_boxed_slice(),
                    });
                    live = true;
                    // One outstanding snapshot. Wait for presentation to take it before requesting more.
                    shared.consumed.notified().await;
                }
                time::sleep(Duration::from_millis(25)).await;
                deadline(desktop.request(&mut *writer.lock().await, !resized)).await?;
            }
            2 => {} // Bell
            3 => {
                deadline(async {
                    stream.read_exact(&mut [0; 3]).await?;
                    skip_string(&mut stream, 1024 * 1024).await
                })
                .await?
            }
            _ => return Err(io::Error::other("Unsupported Mac screen message.")),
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
        use tokio::sync::{Notify, oneshot};

        let shared = Arc::new(Shared {
            state: Mutex::new(State {
                status: Status::WaitingForScreen,
                frame: None,
            }),
            consumed: Notify::new(),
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
            socket.read_exact(&mut [0; 46]).await.unwrap(); // format, encodings, first request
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
}
