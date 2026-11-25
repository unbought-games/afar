use super::{Input, LoginMethod, LoginPrompt, LoginResponse, Shared, Status, input::Pressed};
use crate::apple::{ApplePeer, VideoNal};
use std::{io, sync::Arc};
use tokio::sync::oneshot;
pub(super) async fn run(
    peer: ApplePeer,
    answer: oneshot::Receiver<LoginResponse>,
    shared: Arc<Shared>,
    mut stop: oneshot::Receiver<()>,
) -> io::Result<()> {
    let (mut media, mut requested) = tokio::select! {
        biased;
        _ = &mut stop => return Ok(()),
        result = connect(peer, answer, &shared) => result?,
    };

    let mut pressed = Pressed::default();
    let mut awaiting_layout = None;
    let mut last_media = None;
    let mut presentation = 0;
    loop {
        let preference = *shared.preference.lock().unwrap();
        let (coherent, decoded) = {
            let queue = shared.video.lock().unwrap();
            (
                queue.current.is_some()
                    && queue.presented == queue.current
                    && last_media == Some((media.round(), media.geometry())),
                queue.decoded,
            )
        };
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
            _ = &mut stop => {
                if shared.control {
                    let size=media.dimensions();
                    pressed.send(&mut media,Input::Release,size).await?;
                }
                return Ok(());
            }
            event = shared.input.next(), if shared.control => {
                let geometry = if coherent { decoded } else { media.dimensions() };
                media.set_input_pixels(geometry);
                let current = last_media == Some((media.round(), media.geometry()));
                if (coherent && current) || matches!(event, Input::Release) {
                    pressed.send(&mut media, event, geometry).await?;
                }
            }
            result = media.next_nal() => {
                let nal = match result {
                    Err(e) if e.kind() == io::ErrorKind::TimedOut && awaiting_layout.is_some() => {
                        // A slow encoder or unanswered resize leaves the protected
                        // connection intact. Resume input after fresh video returns.
                        shared.checking();
                        let mut queue = shared.video.lock().unwrap();
                        queue.presented = None;
                        queue.recover = true;
                        queue.nals.clear();
                        queue.bytes = 0;
                        media.await_late_resize();
                        continue;
                    }
                    other => other?,
                };
                let mode = media.dimensions();
                let source = (media.round(), media.geometry());
                let mut queue = shared.video.lock().unwrap();
                let overflow = queue.bytes + nal.bytes.len() > 16 * 1024 * 1024 || queue.nals.len() >= 512;
                if last_media != Some(source) || overflow || queue.recover {
                    // A blocked or replaced local renderer can drop work without
                    // closing the remote session. Restart at a fresh sync picture.
                    shared.input.push(Input::Release);
                    presentation += 1;
                    queue.nals.clear();
                    queue.bytes = 0;
                    queue.current = Some((presentation, mode));
                    if overflow || queue.recover { media.request_refresh(); }
                    queue.recover = false;
                    last_media = Some(source);
                }
                let stamp = (presentation, mode);
                queue.bytes += nal.bytes.len();
                queue.nals.push_back((nal, stamp));
            }
        }
    }
}
async fn connect(
    peer: ApplePeer,
    answer: oneshot::Receiver<LoginResponse>,
    shared: &Shared,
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
    Ok((display.start_video().await?, preference))
}
type FrameStamp = (u64, (u16, u16));
#[derive(Default)]
pub(super) struct Queue {
    pub(super) recover: bool,
    pub(super) current: Option<FrameStamp>,
    pub(super) presented: Option<FrameStamp>,
    pub(super) decoded: (u16, u16),
    bytes: usize,
    nals: std::collections::VecDeque<(VideoNal, FrameStamp)>,
}
impl Queue {
    pub fn take(&mut self) -> Option<(VideoNal, FrameStamp)> {
        let n = self.nals.pop_front()?;
        self.bytes -= n.0.bytes.len();
        Some(n)
    }
}
