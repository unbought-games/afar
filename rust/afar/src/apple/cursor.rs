//! Cursor shapes arrive on protected control, independently of video and motion.
use flate2::{Decompress, FlushDecompress};
use std::{collections::VecDeque, sync::Arc};

pub(super) const ENCODING: i32 = 0x450;

/// Display this shape at the viewer's local pointer location.
#[derive(Clone, Debug)]
pub enum CursorShape {
    Arrow,
    Hidden,
    Image(Arc<CursorImage>),
}

#[derive(Debug)]
pub struct CursorImage {
    pub width: u16,
    pub height: u16,
    pub hotspot: (u16, u16),
    /// Top-down premultiplied BGRA pixels, four bytes per pixel.
    pub bgra: Vec<u8>,
}

#[derive(Default)]
pub(super) struct Cache {
    images: VecDeque<(u32, Arc<CursorImage>)>,
    selected: Option<u32>,
    hidden: bool,
}

impl Cache {
    /// ScreenSharing.framework dispatches these MiscStateChange commands
    /// independently of the shape cache. Showing restores the latest selection.
    pub fn visibility(&mut self, record: &[u8]) -> Option<CursorShape> {
        let hidden = match record {
            [0x14, 0, 0, 4, 0, 1, 0, 11] => true,
            [0x14, 0, 0, 4, 0, 1, 0, 12] => false,
            _ => return None,
        };
        if self.hidden == hidden {
            return None;
        }
        self.hidden = hidden;
        if hidden {
            return Some(CursorShape::Hidden);
        }
        let selected = self.images.iter().find(|e| Some(e.0) == self.selected);
        Some(selected.map_or(CursorShape::Arrow, |e| CursorShape::Image(e.1.clone())))
    }

    // Keep optional metadata bounded independently of desktop memory. An unknown
    // SELECT (including an evicted ID) leaves the current shape in place.
    pub fn update(&mut self, rect: &[u8]) -> Option<CursorShape> {
        let word = |at| u16::from_be_bytes([rect[at], rect[at + 1]]);
        let id = u32::from_be_bytes(rect.get(12..16)?.try_into().ok()?);
        if id < 1000 {
            // Built-in system cursors have no length or pixel payload.
            if rect.len() != 16 || self.selected == Some(id) {
                return None;
            }
            self.selected = Some(id);
            return (!self.hidden).then_some(CursorShape::Arrow);
        }
        let len = u32::from_be_bytes(rect.get(16..20)?.try_into().ok()?) as usize;
        let data = &rect[20..];
        if data.len() != len {
            return None;
        }
        let image = if data.is_empty() {
            if self.selected == Some(id) {
                return None;
            }
            self.images.iter().find(|entry| entry.0 == id)?.1.clone()
        } else {
            let (w, h) = (word(4), word(6));
            if !(1..=256).contains(&w) || !(1..=256).contains(&h) {
                return None;
            }
            let count = usize::from(w) * usize::from(h);
            // Apple's independent zlib streams can end in Z_SYNC_FLUSH.
            let mut pixels = vec![0; count * 5 + 1];
            let mut z = Decompress::new(true);
            z.decompress(data, &mut pixels, FlushDecompress::Sync)
                .ok()?;
            if z.total_out() != (count * 5) as u64 || z.total_in() != len as u64 {
                return None;
            }
            let (bgra, alpha) = pixels.split_at_mut(count * 4);
            for (pixel, a) in bgra.as_chunks_mut::<4>().0.iter_mut().zip(alpha) {
                pixel[3] = *a;
            }
            pixels.truncate(count * 4);
            let image = Arc::new(CursorImage {
                width: w,
                height: h,
                hotspot: (word(0).min(w - 1), word(2).min(h - 1)),
                bgra: pixels,
            });
            self.images.retain(|entry| entry.0 != id);
            if self.images.len() == 64 {
                self.images.pop_front();
            }
            self.images.push_back((id, image.clone()));
            image
        };
        self.selected = Some(id);
        (!self.hidden).then_some(CursorShape::Image(image))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use flate2::{Compression, write::ZlibEncoder};
    use std::io::Write;

    fn rect(id: u32, width: u16, data: &[u8]) -> Vec<u8> {
        let mut rect = vec![0, 1, 0, 0];
        rect.extend(width.to_be_bytes());
        rect.extend(1u16.to_be_bytes());
        rect.extend(ENCODING.to_be_bytes());
        rect.extend(id.to_be_bytes());
        rect.extend((data.len() as u32).to_be_bytes());
        rect.extend(data);
        rect
    }

    #[test]
    fn cache_restores_shape_hotspot_and_visibility() {
        let mut z = ZlibEncoder::new(Vec::new(), Compression::fast());
        z.write_all(&[9, 8, 7, 0, 4, 3, 2, 0, 255, 127]).unwrap();
        z.flush().unwrap();
        let mut cache = Cache::default();
        let CursorShape::Image(first) = cache.update(&rect(1007, 2, z.get_ref())).unwrap() else {
            panic!()
        };
        assert_eq!(first.bgra, [9, 8, 7, 255, 4, 3, 2, 127]);
        assert_eq!(first.hotspot, (1, 0));
        assert!(cache.update(&rect(1010, 2, &[])).is_none());
        assert!(matches!(
            cache.visibility(&[20, 0, 0, 4, 0, 1, 0, 11]),
            Some(CursorShape::Hidden)
        ));
        assert!(cache.update(&rect(1008, 2, z.get_ref())).is_none());
        assert!(cache.update(&rect(1007, 0, &[])).is_none());
        let Some(CursorShape::Image(restored)) = cache.visibility(&[20, 0, 0, 4, 0, 1, 0, 12])
        else {
            panic!()
        };
        assert!(Arc::ptr_eq(&first, &restored));
        assert!(cache.update(&rect(1007, 0, &[])).is_none());
    }

    #[test]
    fn rejects_truncation_oversize_and_wrong_pixel_counts() {
        let mut cache = Cache::default();
        let mut z = ZlibEncoder::new(Vec::new(), Compression::fast());
        z.write_all(&[0; 15]).unwrap();
        let data = z.finish().unwrap();
        for width in [0, 2, 4, 257, u16::MAX] {
            assert!(cache.update(&rect(1000, width, &data)).is_none());
        }
        let complete = rect(1000, 3, &data);
        for end in 0..complete.len() {
            assert!(cache.update(&complete[..end]).is_none());
        }
    }
}
