use des::{
    Des,
    cipher::{BlockEncrypt, KeyInit},
};
use std::io;
use zeroize::Zeroizing;

pub(super) fn response(nonce: [u8; 16], password: &[u8]) -> io::Result<Zeroizing<[u8; 16]>> {
    if !(1..=8).contains(&password.len()) || password.contains(&0) {
        return Err(io::Error::other(
            "A VNC password must be 1–8 UTF-8 bytes with no null character.",
        ));
    }
    // Classic VNC reverses the bit order of each key byte before DES.
    let mut key = Zeroizing::new([0; 8]);
    for (dest, src) in key.iter_mut().zip(password) {
        *dest = src.reverse_bits();
    }
    let cipher = Des::new((&*key).into());
    let mut reply = Zeroizing::new(nonce);
    for block in reply.as_chunks_mut::<8>().0 {
        cipher.encrypt_block(block.into());
    }
    Ok(reply)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn challenge_response_matches_independent_des_vectors() {
        let nonce = std::array::from_fn(|i| i as u8);
        for (password, expected) in [
            (&b"abc"[..], 0x9c22b4f2088c3465a1562c4b9d6edb04_u128),
            (&b"12345678"[..], 0x83dd2b4dbd04367f28578fdd5b142740),
        ] {
            assert_eq!(*response(nonce, password).unwrap(), expected.to_be_bytes());
        }
    }

    #[test]
    fn password_limit_counts_bytes_and_rejects_truncation() {
        assert!(response([0; 16], "éééé".as_bytes()).is_ok());
        for invalid in [&b""[..], &b"abc\0def"[..], "ééééa".as_bytes()] {
            assert!(response([0; 16], invalid).is_err());
        }
    }
}
