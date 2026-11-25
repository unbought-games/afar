//! One virtual display, with separate desktop coordinates and encoder pixels.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Geometry {
    pub logical: (u16, u16),
    pub backing: (u16, u16),
}

impl Geometry {
    pub fn new(logical: (u16, u16), backing: (u16, u16)) -> Option<Self> {
        let valid = |(w, h): (u16, u16)| {
            w > 0 && h > 0 && w <= 4096 && h <= 4096 && u32::from(w) * u32::from(h) <= 3840 * 2160
        };
        (valid(logical) && valid(backing)).then_some(Self { logical, backing })
    }

    pub(super) fn descriptor(self, physical: Option<Self>) -> Vec<u8> {
        let mut message = vec![0; 196];
        message[0] = 0x1d;
        message[2..4].copy_from_slice(&192u16.to_be_bytes());
        message[4..8].copy_from_slice(&[0, 1, 0, 1]);
        let d = &mut message[12..];
        d[..2].copy_from_slice(&184u16.to_be_bytes());
        d[2..6].copy_from_slice(b"Afar");
        if physical.is_some() {
            d[0x7a..0x7e].copy_from_slice(&1u32.to_be_bytes());
            d[0x7e..0x82].copy_from_slice(&4u32.to_be_bytes());
        }
        let (w, h) = self.logical;
        let (bw, bh) = self.backing;
        let panel = physical.unwrap_or(self);
        // Keep panel limits and its physical identity stable when changing modes.
        // A square 2880-pixel envelope fits either orientation in the 4K budget.
        let (max_w, max_h) = if physical.is_some() {
            (2880, 2880)
        } else {
            (bw, bh)
        };
        d[0x82..0x86].copy_from_slice(&(f32::from(panel.logical.0) * 0.2646).to_be_bytes());
        d[0x86..0x8a].copy_from_slice(&(f32::from(panel.logical.1) * 0.2646).to_be_bytes());
        d[0x8a..0x8e].copy_from_slice(&u32::from(max_w).to_be_bytes());
        d[0x8e..0x92].copy_from_slice(&u32::from(max_h).to_be_bytes());
        d[0x9a..0x9c].copy_from_slice(&1u16.to_be_bytes());
        for (word, value) in d[0x9c..0xac]
            .as_chunks_mut::<4>()
            .0
            .iter_mut()
            .zip([bw, bh, w, h])
        {
            word.copy_from_slice(&u32::from(value).to_be_bytes());
        }
        d[0xac..0xb4].copy_from_slice(&60f64.to_be_bytes());
        message
    }

    pub(super) fn layout(record: &[u8]) -> Option<Self> {
        let word = |at| u16::from_be_bytes([record[at], record[at + 1]]);
        if record.len() < 28 || word(16) as usize + 18 != record.len() || word(18) != 5 {
            return None;
        }
        Self::new((word(20), word(22)), (word(24), word(26)))
    }

    pub(super) fn desktop_point(self, x: u16, y: u16) -> (u16, u16) {
        let map = |p: u16, backing: u16, logical: u16| {
            let max = u32::from(backing - 1).max(1);
            ((u32::from(p.min(backing - 1)) * u32::from(logical - 1) + max / 2) / max) as u16
        };
        (
            map(x, self.backing.0, self.logical.0),
            map(y, self.backing.1, self.logical.1),
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn layout_grant_controls_input_even_when_the_encoder_uses_another_scale() {
        let mut record = vec![0; 94];
        record[16..28].copy_from_slice(&[0, 76, 0, 5, 3, 32, 2, 88, 6, 64, 4, 176]);
        let granted = Geometry::layout(&record).unwrap();
        assert_eq!(granted.logical, (800, 600));
        assert_eq!(granted.backing, (1600, 1200));
        assert_eq!(granted.desktop_point(800, 600), (400, 300));
        assert_eq!(granted.desktop_point(1599, 1199), (799, 599));
        assert_eq!(granted.desktop_point(u16::MAX, u16::MAX), (799, 599));
        record.pop();
        assert_eq!(Geometry::layout(&record), None);
        assert!(Geometry::new((1, 1), (4096, 4096)).is_none());
    }
}
