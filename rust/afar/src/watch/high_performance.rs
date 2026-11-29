use super::{
    Input, LoginMethod, LoginPrompt, LoginResponse, Reason, Shared, Status, input::Pressed,
};
use crate::apple::{ApplePeer, VideoNal};
use std::{io, sync::Arc};
use tokio::sync::oneshot;
pub(super) async fn run(
    peer: ApplePeer,
    answer: oneshot::Receiver<LoginResponse>,
    shared: Arc<Shared>,
    mut stop: oneshot::Receiver<()>,
    local_cursor: bool,
) -> io::Result<()> {
    let mut epoch = shared.epoch();
    let (mut media, mut requested) = tokio::select! {
        biased;
        _ = &mut stop => return Ok(()),
        result = connect(peer, answer, &shared, local_cursor) => result?,
    };

    *shared.cursor.lock().unwrap() = media.cursor_updates();
    let mut pressed = Pressed::default();
    let mut changes = shared.changed.subscribe();
    let mut last_media = None;
    let mut awaiting_layout = None;
    let mut restart_requested = false;
    let mut last_picture = tokio::time::Instant::now();
    let mut awaiting_presentation = last_picture;
    let mut health = tokio::time::interval(std::time::Duration::from_secs(1));
    loop {
        let active = shared.active();
        if active && epoch != shared.epoch() {
            epoch = shared.epoch();
            media.refresh().await?;
            *shared.video.lock().unwrap() = Queue::default();
            last_picture = tokio::time::Instant::now();
            awaiting_presentation = last_picture;
        }
        let source = (media.round(), media.geometry());
        let coherent = active
            && shared.state.lock().unwrap().status == Status::Live
            && last_media == Some(source);
        let preference = *shared.preference.lock().unwrap();
        if coherent && awaiting_layout.is_some_and(|revision| media.layout_revision() > revision) {
            awaiting_layout = None;
        }
        if coherent
            && media.layout_revision() > 0
            && awaiting_layout.is_none()
            && let Some(next) = preference.filter(|p| Some(*p) != requested)
        {
            if next != media.geometry() {
                awaiting_layout = Some(media.resize(next).await?);
            }
            requested = Some(next);
        }
        tokio::select! {
            biased;
            _ = &mut stop => {
                if shared.control {
                    let size=media.dimensions();
                    pressed.send(&mut media,Input::Release,size).await?;
                }
                return Ok(());
            }
            (generation, event) = shared.input.next_event(), if shared.control => {
                let geometry = shared.video.lock().unwrap().decoded.unwrap_or(media.dimensions());
                media.set_input_pixels(geometry);
                let current = shared.state.lock().unwrap().status == Status::Live
                    && last_media == Some((media.round(), media.geometry()));
                if shared.input.current(generation) && (current || matches!(event, Input::Release)) {
                    pressed.send(&mut media, event, geometry).await?;
                }
            }
            _ = changes.changed() => {}
            _ = health.tick(), if active => {
                let should_restart = {
                    let mut s = shared.state.lock().unwrap();
                    if s.status == Status::Live {
                        restart_requested = false;
                        let decoder_stalled = s.recovery.last_ready.is_some_and(|at| at.elapsed().as_secs() >= 6);
                        if decoder_stalled || last_picture.elapsed().as_secs() >= 6 {
                            shared.invalidate(&mut s, Reason::ScreenStalled);
                        }
                    } else if awaiting_presentation.elapsed().as_secs() >= 18 {
                        shared.waiting_for_video(&mut s);
                    }
                    s.recovery.ever_presented && s.status != Status::Live && !restart_requested
                        && awaiting_presentation.elapsed().as_secs() >= 5
                };
                if should_restart {
                    restart_requested = true;
                    media.restart_video().await?;
                }
            }
            // While the OS gives us runtime, maintain authenticated RTCP and
            // the replay window in the background. Do not queue codec work.
            result = media.next_nal() => {
                let nal = match result {
                    Ok(nal) => nal,
                    Err(error) if Reason::classify(&error) == Reason::VideoUnavailable => {
                        if active { shared.waiting_for_video(&mut shared.state.lock().unwrap()); }
                        media.await_late_video();
                        continue;
                    }
                    Err(error) => return Err(error),
                };
                if !active { continue; }
                if nal.end_of_picture && (nal.bytes[0] >> 1) & 63 <= 31 { last_picture = tokio::time::Instant::now(); }
                let mode = media.dimensions();
                let mut s = shared.state.lock().unwrap();
                let source = (media.round(), media.geometry());
                if last_media.is_some_and(|old| old != source) {
                    shared.invalidate(&mut s, Reason::ScreenStalled);
                    epoch = s.recovery.epoch;
                    *shared.video.lock().unwrap() = Queue::default();
                    awaiting_presentation = tokio::time::Instant::now();
                }
                last_media = Some(source);
                let Some(token) = s.recovery.issue(epoch) else { continue };
                let mut queue = shared.video.lock().unwrap();
                if queue.bytes + nal.bytes.len() > 16 * 1024 * 1024 || queue.nals.len() >= 512 {
                    // Drop this decode generation and wait for a sync picture
                    // on the same protected session. Never retain a partial canvas.
                    shared.invalidate(&mut s, Reason::VideoUnavailable);
                    s.status = Status::WaitingForVideo;
                    *queue = Queue::default();
                    drop(queue);
                    drop(s);
                    continue;
                }
                queue.bytes += nal.bytes.len();
                queue.nals.push_back((nal, mode, token));
            }
        }
    }
}
async fn connect(
    peer: ApplePeer,
    answer: oneshot::Receiver<LoginResponse>,
    shared: &Shared,
    local_cursor: bool,
) -> io::Result<(crate::apple::VideoSession, Option<crate::apple::Geometry>)> {
    let pin = peer.fingerprint();
    *shared.host_key.lock().unwrap() = Some(pin);
    shared.set(Status::ConfirmPeer(LoginPrompt {
        peer: peer.address()?,
        method: LoginMethod::AppleAccount,
    }));
    let Ok(LoginResponse::AppleAccount(credentials)) = answer.await else {
        return Err(io::Error::other("Apple account sign-in canceled."));
    };
    shared.set(Status::Authenticating);
    let session = peer
        .sign_in(pin, &credentials.username, &credentials.password)
        .await?;
    drop(credentials);
    shared.set(Status::WaitingForScreen);
    let preference = *shared.preference.lock().unwrap();
    let display = match preference {
        Some(mode) => session.open_mode(mode, shared.control, true).await?,
        None => session.open_display(1280, 720, shared.control).await?,
    };
    Ok((
        display.start_video_with_cursor(local_cursor).await?,
        preference,
    ))
}
#[derive(Default)]
pub(super) struct Queue {
    pub(super) decoded: Option<(u16, u16)>,
    bytes: usize,
    nals: std::collections::VecDeque<(VideoNal, (u16, u16), u64)>,
}
impl Queue {
    pub fn take(&mut self) -> Option<(VideoNal, (u16, u16), u64)> {
        let n = self.nals.pop_front()?;
        self.bytes -= n.0.bytes.len();
        Some(n)
    }
}
