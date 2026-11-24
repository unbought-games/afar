use super::{Input, LoginMethod, LoginPrompt, LoginResponse, Shared, Status, input::Pressed};
use crate::{
    Endpoint,
    apple::{ApplePeer, VideoNal},
};
use std::{io, sync::Arc};
use tokio::sync::oneshot;
pub(super) async fn run(
    endpoint: Endpoint,
    answer: oneshot::Receiver<LoginResponse>,
    shared: Arc<Shared>,
    mut stop: oneshot::Receiver<()>,
) -> io::Result<()> {
    let mut media = tokio::select! {
        biased;
        _ = &mut stop => return Ok(()),
        result = connect(endpoint, answer, &shared) => result?,
    };

    let mut pressed = Pressed::default();
    loop {
        tokio::select! {
            _ = &mut stop => {
                if shared.control {
                    let size=media.dimensions();
                    pressed.send(&mut media,Input::Release,size).await?;
                }
                return Ok(());
            }
            event = shared.input.next(), if shared.control => {
                let geometry = media.dimensions();
                pressed.send(&mut media, event, geometry).await?;
            }
            result = media.next_nal() => {
                let nal = result?;
                let mode = media.dimensions();
                let mut queue = shared.video.lock().unwrap();
                if queue.bytes + nal.bytes.len() > 16 * 1024 * 1024 || queue.nals.len() >= 512 {
                    return Err(io::Error::other("Video decoder fell behind the Mac."));
                }
                queue.bytes += nal.bytes.len();
                queue.nals.push_back((nal, mode));
            }
        }
    }
}
async fn connect(
    endpoint: Endpoint,
    answer: oneshot::Receiver<LoginResponse>,
    shared: &Shared,
) -> io::Result<crate::apple::VideoSession> {
    let peer = ApplePeer::connect(&endpoint).await?;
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
    let size = (1280, 720);
    let display = session.open_display(size.0, size.1, shared.control).await?;
    display.start_video().await
}
#[derive(Default)]
pub(super) struct Queue {
    bytes: usize,
    nals: std::collections::VecDeque<(VideoNal, (u16, u16))>,
}
impl Queue {
    pub fn take(&mut self) -> Option<(VideoNal, (u16, u16))> {
        let n = self.nals.pop_front()?;
        self.bytes -= n.0.bytes.len();
        Some(n)
    }
}
