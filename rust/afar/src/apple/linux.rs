//! CPU HEVC decode for Linux clients, backed by the system's libavcodec.
//! A single decoder owns reference pictures shared by the Mac's display strips.
use super::{VideoNal, invalid};
use ffmpeg_next as ff;
use std::io;

pub struct LinuxDecoder {
    decoder: ff::decoder::Video,
    scaler: Option<ff::software::scaling::Context>,
    converted: ff::frame::Video,
    compressed: Vec<u8>,
    width: u32,
    height: u32,
    canvas: Vec<u8>,
    base_source: Option<u32>,
    seen: u8,
}

impl LinuxDecoder {
    pub fn new(width: u16, height: u16) -> io::Result<Self> {
        let pixels = usize::from(width) * usize::from(height);
        if pixels == 0 || pixels > 3840 * 2160 {
            return Err(invalid("Display exceeds decoder budget."));
        }
        ff::init().map_err(io::Error::other)?;
        let codec = ff::decoder::find(ff::codec::Id::HEVC)
            .ok_or_else(|| invalid("FFmpeg HEVC decoder unavailable."))?;
        let mut context = ff::codec::context::Context::new_with_codec(codec);
        // Set FFmpeg's allocation limit before opening the codec or reading an SPS.
        unsafe {
            (*context.as_mut_ptr()).max_pixels = 3840 * 2160;
        }
        let decoder = context.decoder().video().map_err(io::Error::other)?;
        Ok(Self {
            decoder,
            scaler: None,
            converted: ff::frame::Video::empty(),
            compressed: vec![],
            width: width.into(),
            height: height.into(),
            canvas: vec![0; pixels * 4],
            base_source: None,
            seen: 0,
        })
    }
    pub fn dimensions(&self) -> (u16, u16) {
        (self.width as u16, self.height as u16)
    }

    /// Returns the current complete BGRA desktop. Rows have width × 4 bytes.
    pub fn push(&mut self, nal: &VideoNal) -> io::Result<Option<&[u8]>> {
        if nal.bytes.len() < 2 || self.compressed.len() + nal.bytes.len() > 8 * 1024 * 1024 {
            return Err(invalid("Invalid HEVC access unit."));
        }
        let kind = (nal.bytes[0] >> 1) & 63;
        self.compressed.extend_from_slice(&[0, 0, 0, 1]);
        self.compressed.extend_from_slice(&nal.bytes);
        if (16..=21).contains(&kind) {
            self.base_source = Some(nal.ssrc);
        }
        if !nal.end_of_picture || kind > 31 {
            return Ok(None);
        }
        let mut packet = ff::Packet::copy(&self.compressed);
        self.compressed.clear();
        let Some(base) = self.base_source else {
            return Ok(None);
        };
        packet.set_pts(Some(i64::from(nal.ssrc)));
        self.decoder
            .send_packet(&packet)
            .map_err(io::Error::other)?;
        let mut image = ff::frame::Video::empty();
        match self.decoder.receive_frame(&mut image) {
            Ok(()) => {}
            Err(ff::Error::Other {
                errno: ff::error::EAGAIN,
            }) => return Ok(None),
            Err(e) => return Err(io::Error::other(e)),
        }
        let source = image
            .pts()
            .ok_or_else(|| invalid("Missing decoded strip identity."))? as u32;
        let slot = source.wrapping_sub(base);
        if image.width() != self.width || image.height() == 0 || image.height() > self.height {
            return Err(invalid("Mac changed the negotiated display geometry."));
        }
        let tiles = if image.height() == self.height { 1 } else { 4 };
        let rows = self.height.div_ceil(tiles);
        if slot >= tiles || image.height() < rows || image.height() > rows.next_multiple_of(64) {
            return Err(invalid("Unrecognized Mac display strip dimensions."));
        }
        let rebuild = self.scaler.as_ref().is_none_or(|s| {
            s.input().format != image.format() || s.input().height != image.height()
        });
        if rebuild {
            self.scaler = Some(
                ff::software::scaling::Context::get(
                    image.format(),
                    image.width(),
                    image.height(),
                    ff::format::Pixel::BGRA,
                    image.width(),
                    image.height(),
                    ff::software::scaling::Flags::BILINEAR,
                )
                .map_err(io::Error::other)?,
            );
            self.converted = ff::frame::Video::empty();
        }
        self.scaler
            .as_mut()
            .unwrap()
            .run(&image, &mut self.converted)
            .map_err(io::Error::other)?;
        let stride = self.width as usize * 4;
        let start = slot * rows;
        let visible = (self.height - start).min(rows) as usize;
        for (dest, src) in self.canvas[start as usize * stride..]
            .chunks_exact_mut(stride)
            .take(visible)
            .zip(self.converted.data(0).chunks(self.converted.stride(0)))
        {
            dest.copy_from_slice(&src[..stride]);
        }
        self.seen |= 1 << slot;
        Ok((self.seen == (1 << tiles) - 1).then_some(self.canvas.as_slice()))
    }
}
