//! RSA-SRP on RFB 3.889. The caller verifies the peer before sending identity.
use super::invalid;
use rsa::{Pkcs1v15Encrypt, RsaPublicKey, pkcs8::DecodePublicKey, traits::PublicKeyParts};
use sha2::{Digest, Sha256, Sha512};
use srp::{ClientG4096, Group, bigint::BoxedUint, groups::G4096, utils};
use std::io;
use subtle::ConstantTimeEq;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;
use zeroize::Zeroizing;

const OPTIONS: &[u8] =
    b"mda=SHA-512,replay_detection,conf+int=ChaCha20-Poly1305,kdf=SALTED-SHA512-PBKDF2";

pub(super) async fn identify(socket: &mut TcpStream) -> io::Result<(RsaPublicKey, [u8; 32])> {
    let (apple, methods) = crate::rfb::auth::handshake(socket, true).await?;
    if !apple || !methods.contains(&33) {
        return Err(invalid("This Mac does not offer RSA-SRP."));
    }
    identify_offered(socket).await
}

pub(super) async fn identify_offered(
    socket: &mut TcpStream,
) -> io::Result<(RsaPublicKey, [u8; 32])> {
    // This Mac can return to method selection if the type byte arrives
    // without its RSA key query. Submit the complete preface in one write.
    let mut query = vec![33];
    query.extend(envelope(0, &[], 0));
    socket.write_all(&query).await?;
    let key_response = packet(socket).await?;
    let mut fields = key_response.as_slice();
    if take(&mut fields, 4)? != [0, 1, 0, 0] {
        return Err(invalid("Invalid RSA key response."));
    }
    let der = field16(&mut fields)?;
    if fields != [0] {
        return Err(invalid("Invalid RSA key padding."));
    }
    let key =
        RsaPublicKey::from_public_key_der(der).map_err(|_| invalid("Invalid RSA host key."))?;
    if key.n().bits() != 2048 || key.e() != &rsa::BigUint::from(65537u32) {
        return Err(invalid("Unsupported RSA host key."));
    }
    Ok((key, Sha256::digest(der).into()))
}

fn envelope(kind: u16, data: &[u8], meaningful: u16) -> Vec<u8> {
    let mut msg = Vec::with_capacity(14 + data.len());
    msg.extend(((10 + data.len()) as u32).to_be_bytes());
    msg.extend(256u16.to_be_bytes());
    msg.extend(b"RSA1");
    msg.extend(kind.to_be_bytes());
    msg.extend(meaningful.to_be_bytes());
    msg.extend(data);
    msg
}
async fn packet(socket: &mut TcpStream) -> io::Result<Vec<u8>> {
    let len = socket.read_u32().await? as usize;
    if !(6..=8192).contains(&len) {
        return Err(invalid("Mac login failed or returned an invalid message."));
    }
    let mut data = vec![0; len];
    socket.read_exact(&mut data).await?;
    Ok(data)
}
fn take<'a>(src: &mut &'a [u8], n: usize) -> io::Result<&'a [u8]> {
    src.split_off(..n)
        .ok_or_else(|| invalid("Truncated Mac login message."))
}
fn field16<'a>(src: &mut &'a [u8]) -> io::Result<&'a [u8]> {
    let n = u16::from_be_bytes(take(src, 2)?.try_into().unwrap());
    take(src, n.into())
}
fn field8<'a>(src: &mut &'a [u8]) -> io::Result<&'a [u8]> {
    let n = take(src, 1)?[0];
    take(src, n.into())
}
fn sasl_payload(data: &[u8]) -> io::Result<&[u8]> {
    let mut fields = data;
    if take(&mut fields, 2)? != [0, 0] {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            "Mac rejected RSA-SRP login. Check the account and screen sharing permissions.",
        ));
    }
    let _step = take(&mut fields, 2)?;
    let outer = u16::from_be_bytes(take(&mut fields, 2)?.try_into().unwrap()) as usize;
    let inner = u32::from_be_bytes(take(&mut fields, 4)?.try_into().unwrap()) as usize;
    if fields.len() != inner || outer != fields.len() + 4 {
        return Err(invalid("Invalid SRP envelope."));
    }
    Ok(fields)
}

pub(super) async fn sign_in(
    socket: &mut TcpStream,
    key: &RsaPublicKey,
    username: &str,
    password: &str,
) -> io::Result<Zeroizing<[u8; 16]>> {
    if username.is_empty()
        || username.len() > 200
        || username.as_bytes().contains(&0)
        || password.is_empty()
    {
        return Err(invalid("Invalid Mac credentials."));
    }
    let name = username.as_bytes();
    let mut identity = Vec::with_capacity(11 + name.len());
    identity.extend(((name.len() + 7) as u32).to_be_bytes());
    identity.extend((name.len() as u32).to_be_bytes());
    identity.extend(name);
    identity.extend([0; 3]);
    let mut encrypted = key
        .encrypt(&mut rand::rngs::OsRng, Pkcs1v15Encrypt, &identity)
        .map_err(|_| invalid("Could not encrypt the account name."))?;
    encrypted.resize(640, 0);
    socket.write_all(&envelope(2, &encrypted, 256)).await?;
    let challenge = packet(socket).await?;
    let mut p = sasl_payload(&challenge)?;
    let group = G4096::generator();
    if take(&mut p, 1)? != [0]
        || field16(&mut p)? != group.params().modulus().to_be_bytes().as_ref()
        || field16(&mut p)? != [5]
    {
        return Err(invalid("Unsupported Mac SRP group."));
    }
    let salt = field8(&mut p)?;
    let b = field16(&mut p)?;
    let rounds = u64::from_be_bytes(take(&mut p, 8)?.try_into().unwrap());
    let options = field16(&mut p)?;
    if salt.len() != 32
        || b.is_empty()
        || b.len() > 512
        || !p.is_empty()
        || options != OPTIONS
        || !(1..=2_000_000).contains(&rounds)
    {
        return Err(invalid("Unsupported Mac SRP parameters."));
    }
    let modulus = group.params().modulus().to_be_bytes();
    if b.iter().all(|&v| v == 0) || (b.len() == 512 && b >= modulus.as_ref()) {
        return Err(invalid("Invalid SRP public value."));
    }
    let mut private = Zeroizing::new([0u8; 48]);
    getrandom::getrandom(private.as_mut())
        .map_err(|_| invalid("Secure randomness unavailable."))?;
    let client = ClientG4096::<Sha512>::new();
    let raw_public = client.compute_public_ephemeral(private.as_ref());
    let mut public = [0u8; 512];
    public[512 - raw_public.len()..].copy_from_slice(&raw_public);
    let mut stretched = Zeroizing::new([0u8; 128]);
    pbkdf2::pbkdf2_hmac::<Sha512>(password.as_bytes(), salt, rounds as u32, stretched.as_mut());
    let identity_hash = ClientG4096::<Sha512>::compute_identity_hash(b"", stretched.as_ref());
    let x = ClientG4096::<Sha512>::compute_x(&identity_hash, salt);
    let u = utils::compute_u_padded::<Sha512>(&group, &public, b);
    let k = utils::compute_k::<Sha512>(&group);
    let secret = client.compute_premaster_secret(
        &BoxedUint::from_be_slice_vartime(b),
        &k,
        &x,
        &BoxedUint::from_be_slice_vartime(private.as_ref()),
        &u,
    );
    let secret_bytes = Zeroizing::new(secret.to_be_bytes());
    let session_key = Zeroizing::new(<[u8; 64]>::from(Sha512::digest(secret_bytes.as_ref())));
    let proof = utils::compute_m1_rfc5054::<Sha512>(
        &group,
        false,
        b"",
        salt,
        &public,
        b,
        session_key.as_ref(),
    );
    let expected = utils::compute_m2::<Sha512>(&public, &proof, session_key.as_ref());
    let mut response = Vec::new();
    response.extend((public.len() as u16).to_be_bytes());
    response.extend(public);
    response.push(64);
    response.extend(proof.as_slice());
    response.extend((options.len() as u16).to_be_bytes());
    response.extend(options);
    let mut nonce = [0; 16];
    getrandom::getrandom(&mut nonce).map_err(|_| invalid("Secure randomness unavailable."))?;
    response.push(16);
    response.extend(nonce);
    let mut body = vec![0; 2];
    body.extend((response.len() as u16).to_be_bytes());
    body.extend(response);
    let used = body.len() as u16;
    body.resize(body.len() + 384, 0);
    socket.write_all(&envelope(2, &body, used)).await?;
    let verified = packet(socket).await?;
    let mut p = sasl_payload(&verified)?;
    let server_proof = field8(&mut p)?;
    if !bool::from(expected.as_slice().ct_eq(server_proof))
        || field8(&mut p)?.len() != 16
        || !field16(&mut p)?.is_empty()
        || take(&mut p, 4)? != [0; 4]
        || !p.is_empty()
    {
        return Err(invalid("Mac server proof was invalid."));
    }
    if socket.read_u32().await? != 0 {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            "Mac rejected sign-in. Check the account and screen sharing permissions.",
        ));
    }
    let mut wrap = Zeroizing::new([0; 16]);
    wrap.copy_from_slice(&Sha256::digest(session_key.as_ref())[..16]);
    Ok(wrap)
}
