//! Apple's chained control records. State belongs to one direction of a session.
use super::invalid;
use aes::{
    Aes128,
    cipher::{BlockDecrypt, BlockEncrypt, KeyInit},
};
use sha1::{Digest, Sha1};
use std::io;
use subtle::ConstantTimeEq;
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};
use zeroize::Zeroizing;

const TRAILER: usize = 20;
pub(super) struct Records {
    cipher: Aes128,
    chain: [u8; 16],
    sequence: u32,
}
impl Records {
    pub fn new(key: &[u8; 16], iv: [u8; 16]) -> Self {
        Self {
            cipher: Aes128::new(key.into()),
            chain: iv,
            sequence: 0,
        }
    }
    // Rekey material is wrapped by the current epoch's block cipher. Keep
    // the message counters monotonic while replacing both chaining vectors.
    pub fn rotate(&mut self, wrapped: &[u8]) -> io::Result<()> {
        if wrapped.len() != 32 {
            return Err(invalid("Invalid Mac rekey."));
        }
        let mut key = Zeroizing::new([0u8; 16]);
        key.copy_from_slice(&wrapped[..16]);
        self.chain.copy_from_slice(&wrapped[16..]);
        self.cipher.decrypt_block((&mut *key).into());
        self.cipher.decrypt_block((&mut self.chain).into());
        self.cipher = Aes128::new((&*key).into());
        Ok(())
    }
    fn check_size(body: usize) -> io::Result<usize> {
        let padded = body
            .checked_add(2 + TRAILER)
            .and_then(|n| n.checked_next_multiple_of(16));
        padded
            .filter(|&n| n <= u16::MAX.into())
            .ok_or_else(|| invalid("Apple control record is too large."))
    }
    fn digest(&self, bytes: &[u8]) -> [u8; 20] {
        Sha1::new()
            .chain_update(self.sequence.to_be_bytes())
            .chain_update(bytes)
            .finalize()
            .into()
    }
    fn advance(&mut self) -> io::Result<()> {
        self.sequence = self
            .sequence
            .checked_add(1)
            .ok_or_else(|| invalid("Apple control sequence exhausted."))?;
        Ok(())
    }
    /// macOS expects pointer coordinates in an encrypted event inside the control record.
    pub fn pointer(&self, x: u16, y: u16, buttons: u8) -> [u8; 18] {
        let mut event = [0u8; 16];
        event[10] = 0xff;
        event[11] = (buttons & !6) | ((buttons & 2) << 1) | ((buttons & 4) >> 1);
        event[12..14].copy_from_slice(&x.to_be_bytes());
        event[14..16].copy_from_slice(&y.to_be_bytes());
        self.cipher.encrypt_block((&mut event).into());
        let mut message = [0u8; 18];
        message[0] = 0x10;
        message[2..].copy_from_slice(&event);
        message
    }
    pub async fn send(
        &mut self,
        out: &mut (impl AsyncWrite + Unpin),
        body: &[u8],
    ) -> io::Result<()> {
        let len = Self::check_size(body.len())?;
        let mut data = Zeroizing::new(vec![0; len]);
        data[..2].copy_from_slice(&(body.len() as u16).to_be_bytes());
        data[2..2 + body.len()].copy_from_slice(body);
        getrandom::getrandom(&mut data[2 + body.len()..len - TRAILER])
            .map_err(|_| invalid("Secure randomness unavailable."))?;
        let tag = self.digest(&data[..len - TRAILER]);
        data[len - TRAILER..].copy_from_slice(&tag);
        for block in data.as_chunks_mut::<16>().0 {
            for (dst, prev) in block.iter_mut().zip(self.chain) {
                *dst ^= prev;
            }
            self.cipher.encrypt_block(block.into());
            self.chain = *block;
        }
        self.advance()?;
        out.write_u16(len as u16).await?;
        out.write_all(&data).await
    }
    pub async fn receive(
        &mut self,
        input: &mut (impl AsyncRead + Unpin),
    ) -> io::Result<Zeroizing<Vec<u8>>> {
        let len = usize::from(input.read_u16().await?);
        if len < 32 || !len.is_multiple_of(16) {
            return Err(invalid("Invalid Apple control record."));
        }
        let mut data = Zeroizing::new(vec![0; len]);
        input.read_exact(&mut data).await?;
        for block in data.as_chunks_mut::<16>().0 {
            let next = *block;
            self.cipher.decrypt_block(block.into());
            for (dst, prev) in block.iter_mut().zip(self.chain) {
                *dst ^= prev;
            }
            self.chain = next;
        }
        let tag = self.digest(&data[..len - TRAILER]);
        let size = u16::from_be_bytes([data[0], data[1]]) as usize;
        if !bool::from(tag.ct_eq(&data[len - TRAILER..]))
            || Self::check_size(size).ok() != Some(len)
        {
            return Err(invalid("Invalid Apple control record."));
        }
        self.advance()?;
        data.copy_within(2..size + 2, 0);
        data.truncate(size);
        Ok(data)
    }
}

pub(super) async fn activate(
    stream: &mut (impl AsyncRead + AsyncWrite + Unpin),
    wrap: &[u8; 16],
    control: bool,
) -> io::Result<(Records, Records)> {
    stream.write_u8(0xc1).await?;
    let mut init = [0; 20];
    stream.read_exact(&mut init).await?;
    let name_len = stream.read_u32().await? as usize;
    if name_len > 4096 {
        return Err(invalid("Excessive Mac display name."));
    }
    stream.read_exact(&mut vec![0; name_len]).await?;
    // ViewerInfo v1 identifies a screen viewer, followed by its version and
    // protocol capability bitmap. The OS compatibility tuple is a wire value.
    let mut viewer = vec![0x21, 0, 0, 62, 0, 1];
    for word in [2u32, 0, 1, 0, 15, 3, 0] {
        viewer.extend(word.to_be_bytes());
    }
    let mut mask = [0u8; 32];
    for bit in [0, 2, 3, 20, 30, 31, 32, 35, 81] {
        mask[bit / 8] |= 0x80 >> (bit % 8);
    }
    viewer.extend(mask);
    stream.write_all(&viewer).await?;
    stream
        .write_all(&[0x12, 0, 0, 1, 0, 1, 0, 1, 0, 0, 0, 1])
        .await?;
    let mut header = [0; 16];
    stream.read_exact(&mut header).await?;
    if header != [0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 0x4f] {
        return Err(invalid("Expected Mac control protection."));
    }
    let _generation = stream.read_u32().await?;
    let cipher = Aes128::new(wrap.into());
    let mut key = Zeroizing::new([0; 16]);
    let mut iv = [0; 16];
    stream.read_exact(key.as_mut()).await?;
    stream.read_exact(&mut iv).await?;
    cipher.decrypt_block((&mut *key).into());
    cipher.decrypt_block((&mut iv).into());
    stream
        .write_all(&[0x0a, 0, 0, u8::from(control), 0x12, 0, 0, 2, 0, 1, 0, 0])
        .await?;
    Ok((Records::new(&key, iv), Records::new(&key, iv)))
}
#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test]
    async fn consecutive_records_validate_sequence_and_cipher_chaining() {
        let (mut encoder, mut decoder) = (
            Records::new(&[7; 16], [3; 16]),
            Records::new(&[7; 16], [3; 16]),
        );
        let mut wire = Vec::new();
        encoder.send(&mut wire, b"first message").await.unwrap();
        encoder.send(&mut wire, b"second").await.unwrap();
        let mut input = wire.as_slice();
        assert_eq!(
            decoder.receive(&mut input).await.unwrap().as_slice(),
            b"first message"
        );
        let mut corrupt = input.to_vec();
        *corrupt.last_mut().unwrap() ^= 1;
        assert!(decoder.receive(&mut corrupt.as_slice()).await.is_err());
    }
}
