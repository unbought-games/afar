use super::Credentials;
use aes::{
    Aes128,
    cipher::{BlockEncrypt, KeyInit},
};
use crypto_bigint::{
    Encoding, U256, U1024, impl_modulus,
    modular::constant_mod::{Residue, ResidueParams},
};
use md5::{Digest, Md5};
use std::io;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;
use zeroize::{Zeroize, Zeroizing};

// RFC 2409 group 2, as offered by the target Mac. Accept only this known
// group in the first profile; never exponentiate arbitrary peer-supplied groups.
impl_modulus!(
    MacGroup,
    U1024,
    "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7EDEE386BFB5A899FA5AE9F24117C4B1FE649286651ECE65381FFFFFFFFFFFFFFFF"
);
type Element = Residue<MacGroup, { U1024::LIMBS }>;

pub(super) async fn challenge(socket: &mut TcpStream) -> io::Result<U1024> {
    let mut banner = [0; 12];
    socket.read_exact(&mut banner).await?;
    if banner != *b"RFB 003.889\n" && banner != *b"RFB 003.008\n" {
        return Err(io::Error::other(
            "This host does not offer a supported Mac Screen Sharing version.",
        ));
    }
    socket.write_all(b"RFB 003.008\n").await?;
    let count = socket.read_u8().await? as usize;
    let mut offers = vec![0; count];
    socket.read_exact(&mut offers).await?;
    if !offers.contains(&30) {
        return Err(io::Error::other(
            "This host does not offer Apple type 30 login.",
        ));
    }
    socket.write_u8(30).await?;
    if socket.read_u16().await? != 2 || socket.read_u16().await? != 128 {
        return Err(io::Error::other("Unsupported Mac login key parameters."));
    }
    let mut group = [0; 128];
    let mut peer = [0; 128];
    socket.read_exact(&mut group).await?;
    socket.read_exact(&mut peer).await?;
    let peer = U1024::from_be_slice(&peer);
    if group != MacGroup::MODULUS.to_be_bytes()
        || peer <= U1024::ONE
        || peer >= MacGroup::MODULUS.wrapping_sub(&U1024::ONE)
    {
        return Err(io::Error::other("Invalid or unsupported Mac login key."));
    }
    Ok(peer)
}

pub(super) async fn login(
    socket: &mut TcpStream,
    peer: U1024,
    credentials: Credentials,
) -> io::Result<()> {
    let mut payload = Zeroizing::new([0u8; 128]);
    let mut seed = Zeroizing::new([0u8; 32]);
    getrandom::getrandom(payload.as_mut())
        .and_then(|_| getrandom::getrandom(seed.as_mut()))
        .map_err(|_| io::Error::other("Secure randomness unavailable."))?;
    seed[0] |= 0x80;
    for (field, value) in payload
        .as_chunks_mut::<64>()
        .0
        .iter_mut()
        .zip([&credentials.username, &*credentials.password])
    {
        if value.is_empty() || value.len() > 63 || value.as_bytes().contains(&0) {
            return Err(io::Error::other(
                "Mac login requires a username and password of 1–63 UTF-8 bytes each.",
            ));
        }
        field[..value.len()].copy_from_slice(value.as_bytes());
        field[value.len()] = 0;
    }
    drop(credentials);
    let private = Zeroizing::new(U256::from_be_slice(seed.as_ref()));
    let public = Element::new(&U1024::from(2u8))
        .pow(&private)
        .retrieve()
        .to_be_bytes();
    let secret = Zeroizing::new(Element::new(&peer).pow(&private).retrieve().to_be_bytes());
    let mut key = Md5::digest(secret.as_ref());
    let cipher = Aes128::new(&key);
    key.as_mut_slice().zeroize();
    for block in payload.as_chunks_mut::<16>().0 {
        cipher.encrypt_block(block.into());
    }
    socket.write_all(payload.as_ref()).await?;
    socket.write_all(&public).await?;
    if socket.read_u32().await? != 0 {
        return Err(io::Error::other(
            "Mac login was rejected. Check the account, password, and Screen Sharing access.",
        ));
    }
    Ok(())
}
