//! RFB 3.8 security negotiation on an already admitted transport.
mod ard;
mod vnc;

use crypto_bigint::U1024;
use std::io;
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};
use zeroize::Zeroizing;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AuthPolicy {
    AppleAccountOnly,
    PreferAppleAllowVncPassword,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
#[repr(u8)]
pub enum LoginMethod {
    AppleAccount = 30,
    VncPassword = 2,
}

impl AuthPolicy {
    pub(crate) fn select(self, offered: &[u8]) -> io::Result<LoginMethod> {
        use LoginMethod::{AppleAccount, VncPassword};
        let preference: &[LoginMethod] = match self {
            Self::AppleAccountOnly => &[AppleAccount],
            Self::PreferAppleAllowVncPassword => &[AppleAccount, VncPassword],
        };
        preference
            .iter()
            .copied()
            .find(|method| offered.contains(&(*method as u8)))
            .ok_or_else(|| {
                io::Error::other("The server offers no sign-in method allowed for this connection.")
            })
    }
}

pub struct Credentials {
    pub username: String,
    pub password: Zeroizing<String>,
}

pub enum LoginResponse {
    AppleAccount(Credentials),
    VncPassword(Zeroizing<String>),
}

impl LoginResponse {
    pub(crate) fn method(&self) -> LoginMethod {
        match self {
            Self::AppleAccount(_) => LoginMethod::AppleAccount,
            Self::VncPassword(_) => LoginMethod::VncPassword,
        }
    }
}

// Wire state stays inside RFB. The client sees only the peer and login method.
pub(crate) enum Challenge {
    AppleAccount(U1024),
    VncPassword([u8; 16]),
}

impl Challenge {
    pub(crate) fn method(&self) -> LoginMethod {
        match self {
            Self::AppleAccount(_) => LoginMethod::AppleAccount,
            Self::VncPassword(_) => LoginMethod::VncPassword,
        }
    }

    pub(crate) async fn answer(
        self,
        stream: &mut (impl AsyncRead + AsyncWrite + Unpin),
        response: LoginResponse,
    ) -> io::Result<()> {
        match (self, response) {
            (Self::AppleAccount(peer), LoginResponse::AppleAccount(credentials)) => {
                ard::respond(stream, peer, credentials).await?;
            }
            (Self::VncPassword(nonce), LoginResponse::VncPassword(password)) => {
                let reply = vnc::response(nonce, password.as_bytes())?;
                drop(password);
                stream.write_all(reply.as_ref()).await?;
            }
            _ => {
                return Err(io::Error::other(
                    "Credentials do not match the selected sign-in method.",
                ));
            }
        }
        if stream.read_u32().await? != 0 {
            return Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "The server rejected the login. Check the credentials and screen sharing access.",
            ));
        }
        Ok(())
    }
}

/// Apple extensions are offered only when the client echoes the Apple banner.
pub(crate) async fn handshake(
    stream: &mut (impl AsyncRead + AsyncWrite + Unpin),
    allow_apple_extensions: bool,
) -> io::Result<(bool, Vec<u8>)> {
    let mut banner = [0; 12];
    stream.read_exact(&mut banner).await?;
    if banner != *b"RFB 003.889\n" && banner != *b"RFB 003.008\n" {
        return Err(io::Error::other(
            "This host does not offer a supported RFB version.",
        ));
    }
    let apple = allow_apple_extensions && banner == *b"RFB 003.889\n";
    stream
        .write_all(if apple { &banner } else { b"RFB 003.008\n" })
        .await?;
    let count = stream.read_u8().await? as usize;
    let mut offers = vec![0; count];
    stream.read_exact(&mut offers).await?;
    Ok((apple, offers))
}

pub(crate) async fn challenge(
    stream: &mut (impl AsyncRead + AsyncWrite + Unpin),
    policy: AuthPolicy,
    offers: &[u8],
) -> io::Result<Challenge> {
    let method = policy.select(offers)?;
    stream.write_u8(method as u8).await?;
    match method {
        LoginMethod::AppleAccount => Ok(Challenge::AppleAccount(ard::challenge(stream).await?)),
        LoginMethod::VncPassword => {
            let mut nonce = [0; 16];
            stream.read_exact(&mut nonce).await?;
            Ok(Challenge::VncPassword(nonce))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn method_selection_respects_policy_and_ignores_offer_order() {
        let policy = AuthPolicy::PreferAppleAllowVncPassword;
        for offers in [[2, 30], [30, 2]] {
            assert_eq!(policy.select(&offers).unwrap(), LoginMethod::AppleAccount);
        }
        assert_eq!(policy.select(&[1, 2]).unwrap(), LoginMethod::VncPassword);
        assert!(policy.select(&[1, 19]).is_err());
        assert!(AuthPolicy::AppleAccountOnly.select(&[2]).is_err());
    }

    #[tokio::test]
    async fn failed_apple_handshake_ends_a_mixed_offer_attempt() {
        let (mut client, mut peer) = tokio::io::duplex(1);
        let server = async {
            peer.write_all(b"RFB 003.008\n").await.unwrap();
            let mut banner = [0; 12];
            peer.read_exact(&mut banner).await.unwrap();
            peer.write_all(&[2, 2, 30]).await.unwrap();
            assert_eq!(peer.read_u8().await.unwrap(), 30);
            peer.write_u16(0).await.unwrap();
            assert_eq!(peer.read(&mut [0; 1]).await.unwrap(), 0);
        };
        let attempt = async move {
            let (_, offers) = handshake(&mut client, false).await.unwrap();
            assert!(
                challenge(
                    &mut client,
                    AuthPolicy::PreferAppleAllowVncPassword,
                    &offers
                )
                .await
                .is_err()
            );
        };
        tokio::join!(server, attempt);
    }
}
