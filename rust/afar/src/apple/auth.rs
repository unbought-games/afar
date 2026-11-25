//! RSA-SRP on RFB 3.889. The caller verifies the peer before sending identity.
use super::invalid;
use crate::error_report::ErrorReport;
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
    socket
        .write_all(&query)
        .await
        .map_err(|e| HOST_KEY.io_error("send request", e))?;
    let key_response = packet(socket, HOST_KEY).await?;
    let mut fields = Reply {
        bytes: &key_response,
        step: HOST_KEY,
    };
    if fields.value(4, "MAC-KEY-HEADER")? != [0, 1, 0, 0] {
        return Err(invalid("Invalid RSA key response."));
    }
    let der = fields.field16("MAC-KEY-DATA")?;
    if fields.bytes != [0] {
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
#[derive(Clone, Copy, Debug)]
struct LoginStep {
    action: &'static str,
    code: &'static str,
}

const HOST_KEY: LoginStep = LoginStep {
    action: "identifying the Mac",
    code: "MAC-HOST-KEY",
};
const CHALLENGE: LoginStep = LoginStep {
    action: "starting account sign-in",
    code: "MAC-ACCOUNT-CHALLENGE",
};
const VERIFY: LoginStep = LoginStep {
    action: "checking the password",
    code: "MAC-PASSWORD-VERIFY",
};

impl LoginStep {
    fn io_error(self, operation: &str, error: io::Error) -> io::Error {
        ErrorReport::error(
            error.kind(),
            format!("Afar couldn’t finish {}.", self.action),
            format!("{}, {operation}: {error}", self.code),
        )
    }
}

async fn packet(socket: &mut TcpStream, step: LoginStep) -> io::Result<Vec<u8>> {
    let len = socket
        .read_u32()
        .await
        .map_err(|e| step.io_error("read reply size", e))? as usize;
    if !(6..=8192).contains(&len) {
        return Err(ErrorReport::error(
            io::ErrorKind::InvalidData,
            format!("The Mac sent an unexpected reply while {}.", step.action),
            format!("{}, packet size {len} outside 6..=8192", step.code),
        ));
    }
    let mut data = vec![0; len];
    socket
        .read_exact(&mut data)
        .await
        .map_err(|e| step.io_error("read reply body", e))?;
    Ok(data)
}

#[derive(Debug)]
struct Reply<'a> {
    bytes: &'a [u8],
    step: LoginStep,
}

impl<'a> Reply<'a> {
    fn take(&mut self, n: usize, field: &str, part: &str) -> io::Result<&'a [u8]> {
        let remaining = self.bytes.len();
        self.bytes.split_off(..n).ok_or_else(|| {
            ErrorReport::error(
                io::ErrorKind::InvalidData,
                format!(
                    "The Mac sent an incomplete reply while {}.",
                    self.step.action
                ),
                format!(
                    "{}, {field} {part}, expected {n} bytes, received {remaining}",
                    self.step.code
                ),
            )
        })
    }

    fn value(&mut self, n: usize, field: &str) -> io::Result<&'a [u8]> {
        self.take(n, field, "value")
    }

    fn field16(&mut self, field: &str) -> io::Result<&'a [u8]> {
        let n = u16::from_be_bytes(self.take(2, field, "length")?.try_into().unwrap());
        self.value(n.into(), field)
    }

    fn field8(&mut self, field: &str) -> io::Result<&'a [u8]> {
        let n = self.take(1, field, "length")?[0];
        self.value(n.into(), field)
    }
}

fn sasl_payload(data: &[u8], step: LoginStep) -> io::Result<Reply<'_>> {
    let mut reply = Reply { bytes: data, step };
    if reply.value(2, "status")? != [0, 0] {
        return Err(ErrorReport::error(
            io::ErrorKind::PermissionDenied,
            format!(
                "The Mac denied sign-in while {}. Check the account and Screen Sharing access.",
                step.action
            ),
            format!("{}, nonzero reply status", step.code),
        ));
    }
    let _step = reply.value(2, "step")?;
    let outer = u16::from_be_bytes(reply.value(2, "outer length")?.try_into().unwrap()) as usize;
    let inner = u32::from_be_bytes(reply.value(4, "inner length")?.try_into().unwrap()) as usize;
    let actual = reply.bytes.len();
    if actual != inner || outer != actual + 4 {
        return Err(ErrorReport::error(
            io::ErrorKind::InvalidData,
            format!("The Mac sent an unexpected reply while {}.", step.action),
            format!(
                "{}, inconsistent lengths: outer {outer}, inner {inner}, payload {actual}",
                step.code
            ),
        ));
    }
    Ok(reply)
}

fn verification_payload(data: &[u8]) -> io::Result<Reply<'_>> {
    // On a rejected password proof, Screen Sharing sends an empty type-2
    // response instead of the nested SASL message used for a successful proof.
    if data == [0, 0, 0, 2, 0, 0] {
        return Err(ErrorReport::error(
            io::ErrorKind::PermissionDenied,
            "The Mac rejected the password for this account. Check the username and password and try again.",
            "MAC-PASSWORD-REJECTED\nMac Screen Sharing · RSA-SRP sign-in\nThe Mac returned an empty type-2 reply after Afar submitted the password proof.",
        ));
    }
    sasl_payload(data, VERIFY)
}

pub(super) async fn sign_in(
    socket: &mut TcpStream,
    key: &RsaPublicKey,
    username: &str,
    password: &str,
) -> io::Result<Zeroizing<[u8; 16]>> {
    if username.is_empty() {
        return Err(ErrorReport::error(
            io::ErrorKind::InvalidData,
            "Enter the Mac account username.",
            "MAC-USERNAME-EMPTY",
        ));
    }
    if username.len() > 200 {
        return Err(ErrorReport::error(
            io::ErrorKind::InvalidData,
            "The username is too long for Mac sign-in.",
            "MAC-USERNAME-LENGTH",
        ));
    }
    if username.as_bytes().contains(&0) {
        return Err(ErrorReport::error(
            io::ErrorKind::InvalidData,
            "The username contains an unsupported character.",
            "MAC-USERNAME-CHARACTER",
        ));
    }
    if password.is_empty() {
        return Err(ErrorReport::error(
            io::ErrorKind::InvalidData,
            "Enter the Mac account password.",
            "MAC-PASSWORD-EMPTY",
        ));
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
    socket
        .write_all(&envelope(2, &encrypted, 256))
        .await
        .map_err(|e| CHALLENGE.io_error("send account", e))?;
    let challenge = packet(socket, CHALLENGE).await?;
    let mut p = sasl_payload(&challenge, CHALLENGE)?;
    let group = G4096::generator();
    if p.value(1, "MAC-GROUP-TAG")? != [0] {
        return Err(ErrorReport::error(
            io::ErrorKind::InvalidData,
            "The Mac requested an unsupported sign-in method.",
            "MAC-GROUP-TAG",
        ));
    }
    if p.field16("MAC-GROUP-MODULUS")? != group.params().modulus().to_be_bytes().as_ref() {
        return Err(ErrorReport::error(
            io::ErrorKind::InvalidData,
            "The Mac requested an unsupported sign-in method.",
            "MAC-GROUP-MODULUS",
        ));
    }
    if p.field16("MAC-GROUP-GENERATOR")? != [5] {
        return Err(ErrorReport::error(
            io::ErrorKind::InvalidData,
            "The Mac requested an unsupported sign-in method.",
            "MAC-GROUP-GENERATOR",
        ));
    }
    let salt = p.field8("MAC-CHALLENGE-SALT")?;
    let b = p.field16("MAC-CHALLENGE-PUBLIC")?;
    let rounds = u64::from_be_bytes(p.value(8, "MAC-CHALLENGE-ROUNDS")?.try_into().unwrap());
    let options = p.field16("MAC-CHALLENGE-OPTIONS")?;
    for (supported, field) in [
        (salt.len() == 32, "MAC-CHALLENGE-SALT"),
        ((1..=512).contains(&b.len()), "MAC-CHALLENGE-PUBLIC"),
        (p.bytes.is_empty(), "MAC-CHALLENGE-TRAILING"),
        (options == OPTIONS, "MAC-CHALLENGE-OPTIONS"),
        ((1..=2_000_000).contains(&rounds), "MAC-CHALLENGE-ROUNDS"),
    ] {
        if !supported {
            return Err(ErrorReport::error(
                io::ErrorKind::InvalidData,
                "The Mac requested unsupported sign-in settings.",
                field,
            ));
        }
    }
    let modulus = group.params().modulus().to_be_bytes();
    if b.iter().all(|&v| v == 0) || (b.len() == 512 && b >= modulus.as_ref()) {
        return Err(invalid("Invalid SRP public value."));
    }
    let mut private = Zeroizing::new([0u8; 48]);
    getrandom::getrandom(private.as_mut()).map_err(|_| {
        ErrorReport::error(
            io::ErrorKind::InvalidData,
            "Afar couldn’t securely start sign-in.",
            "MAC-CLIENT-PRIVATE",
        )
    })?;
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
    getrandom::getrandom(&mut nonce).map_err(|_| {
        ErrorReport::error(
            io::ErrorKind::InvalidData,
            "Afar couldn’t securely finish sign-in.",
            "MAC-CLIENT-NONCE",
        )
    })?;
    response.push(16);
    response.extend(nonce);
    let mut body = vec![0; 2];
    body.extend((response.len() as u16).to_be_bytes());
    body.extend(response);
    let used = body.len() as u16;
    body.resize(body.len() + 384, 0);
    socket
        .write_all(&envelope(2, &body, used))
        .await
        .map_err(|e| VERIFY.io_error("send password proof", e))?;
    let verified = packet(socket, VERIFY).await?;
    let mut p = verification_payload(&verified)?;
    let server_proof = p.field8("MAC-VERIFY-PROOF")?;
    if !bool::from(expected.as_slice().ct_eq(server_proof)) {
        return Err(ErrorReport::error(
            io::ErrorKind::InvalidData,
            "Afar couldn’t verify the Mac’s answer to sign-in.",
            "MAC-VERIFY-PROOF",
        ));
    }
    if p.field8("MAC-VERIFY-NONCE")?.len() != 16 {
        return Err(ErrorReport::error(
            io::ErrorKind::InvalidData,
            "The Mac sent an invalid sign-in confirmation.",
            "MAC-VERIFY-NONCE",
        ));
    }
    if !p.field16("MAC-VERIFY-OPTIONS")?.is_empty() {
        return Err(ErrorReport::error(
            io::ErrorKind::InvalidData,
            "The Mac sent an unsupported sign-in confirmation.",
            "MAC-VERIFY-OPTIONS",
        ));
    }
    if p.value(4, "MAC-VERIFY-TRAILER")? != [0; 4] {
        return Err(ErrorReport::error(
            io::ErrorKind::InvalidData,
            "The Mac sent an invalid sign-in confirmation.",
            "MAC-VERIFY-TRAILER",
        ));
    }
    if !p.bytes.is_empty() {
        return Err(ErrorReport::error(
            io::ErrorKind::InvalidData,
            "The Mac sent extra data in its sign-in confirmation.",
            "MAC-VERIFY-TRAILING",
        ));
    }
    if socket
        .read_u32()
        .await
        .map_err(|e| VERIFY.io_error("read final sign-in result", e))?
        != 0
    {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            "Mac rejected sign-in. Check the account and screen sharing permissions.",
        ));
    }
    let mut wrap = Zeroizing::new([0; 16]);
    wrap.copy_from_slice(&Sha256::digest(session_key.as_ref())[..16]);
    Ok(wrap)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn empty_type_two_reply_rejects_only_the_submitted_password() {
        let denial = [0, 0, 0, 2, 0, 0];
        let error = verification_payload(&denial).unwrap_err();
        assert_eq!(error.kind(), io::ErrorKind::PermissionDenied);
        let report = ErrorReport::from_io(&error).unwrap();
        assert!(!report.message.contains("MAC-"));
        assert!(report.diagnostic.contains("MAC-PASSWORD-REJECTED"));
        assert!(report.diagnostic.contains("empty type-2 reply"));

        let challenge = sasl_payload(&denial, CHALLENGE).unwrap_err();
        assert_eq!(challenge.kind(), io::ErrorKind::InvalidData);
        assert!(
            challenge
                .to_string()
                .contains("MAC-ACCOUNT-CHALLENGE, inner length")
        );

        let incomplete = verification_payload(&[0, 0, 0, 2, 0, 4]).unwrap_err();
        assert_eq!(incomplete.kind(), io::ErrorKind::InvalidData);
        assert!(
            incomplete
                .to_string()
                .contains("MAC-PASSWORD-VERIFY, inner length")
        );
    }

    #[test]
    fn missing_field_length_and_missing_field_data_are_distinct() {
        for (bytes, detail) in [(&[][..], "length"), (&[16, 0][..], "value")] {
            let mut reply = Reply {
                bytes,
                step: VERIFY,
            };
            let error = reply.field8("MAC-VERIFY-NONCE").unwrap_err();
            assert!(
                error
                    .to_string()
                    .contains(&format!("MAC-VERIFY-NONCE {detail}"))
            );
        }
    }
}
