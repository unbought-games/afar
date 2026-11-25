//! Multi-strip HEVC carries explicit decoding order. A single-stream Mac can
//! send ordinary RFC 7798 aggregates and fragments without that field.
//! Parse only authenticated RTP payloads. A missing fragment invalidates its NAL.
use super::invalid;
use std::{collections::HashMap, io};
const MAX_NAL: usize = 8 * 1024 * 1024;
pub struct VideoNal {
    pub ssrc: u32,
    pub single_image: bool,
    pub timestamp: u32,
    pub order: u16,
    pub end_of_picture: bool,
    /// HEVC NAL header and payload, without an Annex B start code.
    pub bytes: Vec<u8>,
}
struct Fragment {
    order: u16,
    time: u32,
    next: u16,
    data: Vec<u8>,
}
#[derive(Default)]
pub(super) struct Depacketizer {
    parts: HashMap<u32, Fragment>,
    // The Mini omits DONL when sending a single HEVC stream. Its initial
    // parameter-set aggregate unambiguously identifies the layout.
    no_don_source: Option<u32>,
    local_order: u16,
}
impl Depacketizer {
    pub fn packet(&mut self, p: &[u8]) -> io::Result<Vec<VideoNal>> {
        if p.len() < 12 || p[0] >> 6 != 2 || p[1] & 127 != 100 {
            return Err(invalid("Unexpected video RTP header."));
        }
        let mut offset = 12 + 4 * usize::from(p[0] & 15);
        if p[0] & 16 != 0 {
            let ext = p
                .get(offset..offset + 4)
                .ok_or_else(|| invalid("Truncated RTP extension."))?;
            offset += 4 + 4 * usize::from(u16::from_be_bytes([ext[2], ext[3]]));
        }
        let padding = if p[0] & 32 != 0 {
            usize::from(*p.last().unwrap())
        } else {
            0
        };
        let payload = p
            .get(offset..p.len().saturating_sub(padding))
            .filter(|v| v.len() >= 2)
            .ok_or_else(|| invalid("Invalid HEVC RTP payload."))?;
        let mark = p[1] & 128 != 0;
        let seq = u16::from_be_bytes([p[2], p[3]]);
        let time = u32::from_be_bytes(p[4..8].try_into().unwrap());
        let ssrc = u32::from_be_bytes(p[8..12].try_into().unwrap());
        let kind = (payload[0] >> 1) & 63;
        if kind == 48 && self.no_don_source.is_none() && parameter_sets_without_don(payload) {
            self.no_don_source = Some(ssrc);
        }
        if self.no_don_source.is_some_and(|source| source != ssrc) {
            return Err(invalid(
                "Unexpected source in a single-stream HEVC session.",
            ));
        }
        let explicit_order = self.no_don_source.is_none();
        let order_at = |offset: usize| -> io::Result<u16> {
            if !explicit_order {
                return Ok(0);
            }
            let bytes = payload
                .get(offset..offset + 2)
                .ok_or_else(|| invalid("Truncated HEVC decoding order."))?;
            Ok(u16::from_be_bytes([bytes[0], bytes[1]]))
        };
        let mut nal = |wire_order, bytes, end_of_picture| {
            let order = if explicit_order {
                wire_order
            } else {
                let order = self.local_order;
                self.local_order = order.wrapping_add(1);
                order
            };
            VideoNal {
                single_image: !explicit_order,
                timestamp: time,
                ssrc,
                order,
                bytes,
                end_of_picture,
            }
        };
        match kind {
            0..=47 => {
                self.parts.remove(&ssrc);
                let order = order_at(2)?;
                let mut bytes = payload[..2].to_vec();
                bytes.extend(&payload[if explicit_order { 4 } else { 2 }..]);
                Ok(vec![nal(order, bytes, mark)])
            }
            48 => {
                self.parts.remove(&ssrc);
                let mut order = order_at(2)?;
                let mut rest = &payload[if explicit_order { 4 } else { 2 }..];
                let mut nals = Vec::new();
                while !rest.is_empty() {
                    let len = rest
                        .split_off(..2)
                        .ok_or_else(|| invalid("Truncated HEVC aggregation."))?;
                    let size = u16::from_be_bytes(len.try_into().unwrap()) as usize;
                    if size < 2 || nals.len() >= 256 {
                        return Err(invalid("Invalid HEVC aggregate."));
                    }
                    let bytes = rest
                        .split_off(..size)
                        .ok_or_else(|| invalid("Truncated HEVC NAL."))?;
                    nals.push(nal(order, bytes.to_vec(), rest.is_empty() && mark));
                    order = order.wrapping_add(1);
                }
                Ok(nals)
            }
            49 => {
                let prefix = if explicit_order { 5 } else { 3 };
                if payload.len() <= prefix {
                    return Err(invalid("Truncated HEVC fragment."));
                }
                let flags = payload[2];
                let order = order_at(3)?;
                if flags & 0x80 != 0 {
                    if flags & 0x40 != 0
                        || (!self.parts.contains_key(&ssrc) && self.parts.len() >= 4)
                    {
                        return Err(invalid("Invalid HEVC fragment start."));
                    }
                    let mut bytes = vec![(payload[0] & 0x81) | ((flags & 63) << 1), payload[1]];
                    bytes.extend(&payload[prefix..]);
                    self.parts.insert(
                        ssrc,
                        Fragment {
                            order,
                            time,
                            next: seq.wrapping_add(1),
                            data: bytes,
                        },
                    );
                    return Ok(Vec::new());
                }
                let Some(part) = self.parts.get_mut(&ssrc) else {
                    return Ok(Vec::new());
                };
                if part.next != seq || part.order != order || part.time != time {
                    self.parts.remove(&ssrc);
                    return Ok(Vec::new());
                }
                if part.data.len() + payload.len() - prefix > MAX_NAL {
                    return Err(invalid("HEVC frame exceeds decode budget."));
                }
                part.data.extend(&payload[prefix..]);
                part.next = seq.wrapping_add(1);
                if flags & 0x40 != 0 {
                    let part = self.parts.remove(&ssrc).unwrap();
                    Ok(vec![nal(order, part.data, mark)])
                } else {
                    Ok(Vec::new())
                }
            }
            _ => Err(invalid("Unsupported HEVC packetization.")),
        }
    }
}

fn parameter_sets_without_don(payload: &[u8]) -> bool {
    let mut rest = &payload[2..];
    for kind in [32, 33, 34] {
        let Some(len) = rest.split_off(..2) else {
            return false;
        };
        let Some(nal) = rest.split_off(..usize::from(u16::from_be_bytes([len[0], len[1]]))) else {
            return false;
        };
        if nal.len() < 2 || (nal[0] >> 1) & 63 != kind || nal[1] & 7 == 0 {
            return false;
        }
    }
    rest.is_empty()
}

const REORDER_WAIT: std::time::Duration = std::time::Duration::from_millis(24);
#[derive(Default)]
struct StreamQueue {
    next: Option<u16>,
    packets: HashMap<u16, Vec<u8>>,
    gap_since: Option<tokio::time::Instant>,
}
/// Small reorder window per RTP source; decoding order spans all sources.
/// Incomplete pictures never get delivered as intact codec units.
#[derive(Default)]
pub(super) struct VideoQueue {
    streams: HashMap<u32, StreamQueue>,
    depacketizer: Depacketizer,
    pending: HashMap<u16, VideoNal>,
    pending_bytes: usize,
    next: Option<u16>,
    gap_since: Option<tokio::time::Instant>,
    need_sync: bool,
    pub request_refresh: bool,
}
impl VideoQueue {
    pub(super) fn refresh(&mut self) {
        self.streams.clear();
        self.depacketizer.parts.clear();
        self.lost();
    }
    fn lost(&mut self) {
        self.pending.clear();
        self.pending_bytes = 0;
        self.next = None;
        self.gap_since = None;
        self.need_sync = true;
        self.request_refresh = true;
    }
    pub fn insert(&mut self, packet: &[u8], now: tokio::time::Instant) -> io::Result<()> {
        let seq = u16::from_be_bytes([packet[2], packet[3]]);
        let ssrc = u32::from_be_bytes(packet[8..12].try_into().unwrap());
        let q = self.streams.entry(ssrc).or_default();
        let next = *q.next.get_or_insert(seq);
        if seq.wrapping_sub(next) >= 32768 {
            return Ok(());
        }
        if q.packets.len() >= 64 {
            q.packets.clear();
            q.next = Some(seq);
            q.gap_since = None;
            self.depacketizer.parts.remove(&ssrc);
            self.lost();
        }
        let q = self.streams.get_mut(&ssrc).unwrap();
        q.packets.entry(seq).or_insert_with(|| packet.to_vec());
        self.drain_source(ssrc, now)
    }
    fn drain_source(&mut self, source: u32, now: tokio::time::Instant) -> io::Result<()> {
        let q = self.streams.get_mut(&source).unwrap();
        let mut seq = q.next.unwrap();
        let mut complete = Vec::new();
        while let Some(packet) = q.packets.remove(&seq) {
            let previous = self.depacketizer.no_don_source;
            let nals = self.depacketizer.packet(&packet)?;
            if previous != self.depacketizer.no_don_source {
                // A late parameter-set aggregate can establish the wire layout
                // after earlier packets were lost. Start a clean ordering epoch.
                complete.clear();
                self.pending.clear();
                self.pending_bytes = 0;
                self.gap_since = None;
                self.next = None;
                self.need_sync = true;
            }
            complete.extend(nals);
            seq = seq.wrapping_add(1);
            q.gap_since = None;
        }
        q.next = Some(seq);
        if !q.packets.is_empty() {
            q.gap_since.get_or_insert(now);
        }
        for nal in complete {
            let next = *self.next.get_or_insert(nal.order);
            if nal.order.wrapping_sub(next) >= 32768 {
                continue;
            }
            if self.pending.len() >= 128 || self.pending_bytes + nal.bytes.len() > 16 * 1024 * 1024
            {
                self.lost();
                self.next = Some(nal.order);
            }
            if let std::collections::hash_map::Entry::Vacant(entry) = self.pending.entry(nal.order)
            {
                self.pending_bytes += nal.bytes.len();
                entry.insert(nal);
            }
        }
        Ok(())
    }
    pub fn take(&mut self, now: tokio::time::Instant) -> io::Result<Option<VideoNal>> {
        let expired: Vec<_> = self
            .streams
            .iter()
            .filter_map(|(&ssrc, q)| {
                q.gap_since
                    .filter(|start| now.duration_since(*start) >= REORDER_WAIT)
                    .map(|_| ssrc)
            })
            .collect();
        for ssrc in expired {
            self.lost();
            self.depacketizer.parts.remove(&ssrc);
            let q = self.streams.get_mut(&ssrc).unwrap();
            let old = q.next.unwrap();
            q.next = q
                .packets
                .keys()
                .min_by_key(|&&seq| seq.wrapping_sub(old))
                .copied();
            q.gap_since = None;
            self.drain_source(ssrc, now)?;
        }
        while let Some(next) = self.next {
            if let Some(nal) = self.pending.remove(&next) {
                self.next = Some(next.wrapping_add(1));
                self.gap_since = None;
                self.pending_bytes -= nal.bytes.len();
                let kind = (nal.bytes[0] >> 1) & 63;
                if (16..=21).contains(&kind) {
                    self.need_sync = false;
                }
                if !self.need_sync || kind >= 32 {
                    return Ok(Some(nal));
                }
                continue;
            }
            if self.pending.is_empty() {
                break;
            }
            let gap = self.gap_since.get_or_insert(now);
            if now.duration_since(*gap) < REORDER_WAIT {
                break;
            }
            self.next = self
                .pending
                .keys()
                .min_by_key(|&&order| order.wrapping_sub(next))
                .copied();
            self.gap_since = None;
            self.need_sync = true;
            self.request_refresh = true;
        }
        Ok(None)
    }
    pub fn deadline(&self) -> Option<tokio::time::Instant> {
        self.streams
            .values()
            .filter_map(|q| q.gap_since)
            .chain(self.gap_since)
            .min()
            .map(|i| i + REORDER_WAIT)
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    fn packet(seq: u16, order: u16, kind: u8) -> Vec<u8> {
        let mut v = vec![128, 228];
        v.extend(seq.to_be_bytes());
        v.extend([0; 4]);
        v.extend(8u32.to_be_bytes());
        v.extend([kind << 1, 1]);
        v.extend(order.to_be_bytes());
        v.push(1);
        v
    }
    #[test]
    fn single_stream_uses_rtp_sequence_and_preserves_all_hevc_bytes() {
        let mut queue = VideoQueue::default();
        let now = tokio::time::Instant::now();
        let mut send = |seq, payload: &[u8]| {
            let mut p = packet(seq, 0, 0);
            p.truncate(12);
            p.extend(payload);
            queue.insert(&p, now).unwrap();
        };
        send(1, &[2, 1, 0xcc, 0xdd, 1]); // video preceding the first complete configuration
        send(
            2,
            &[96, 1, 0, 3, 64, 1, 11, 0, 3, 66, 1, 12, 0, 3, 68, 1, 13],
        );
        send(4, &[98, 1, 0x40 | 19, 24, 25]);
        send(3, &[98, 1, 0x80 | 19, 21, 22, 23]);
        send(5, &[2, 1, 42]);
        for (order, bytes) in [
            vec![64, 1, 11],
            vec![66, 1, 12],
            vec![68, 1, 13],
            vec![38, 1, 21, 22, 23, 24, 25],
            vec![2, 1, 42],
        ]
        .into_iter()
        .enumerate()
        {
            let n = queue.take(now).unwrap().unwrap();
            assert_eq!(n.order, order as u16);
            assert_eq!(n.bytes, bytes);
        }
    }
    #[test]
    fn reorders_across_wrap_and_requests_a_sync_picture_after_loss() {
        let mut queue = VideoQueue::default();
        let now = tokio::time::Instant::now();
        for (seq, don, kind) in [(65534, 65534, 32), (0, 0, 34), (65535, 65535, 33)] {
            queue.insert(&packet(seq, don, kind), now).unwrap();
        }
        for expected in [65534, 65535, 0] {
            assert_eq!(queue.take(now).unwrap().unwrap().order, expected);
        }
        queue.insert(&packet(2, 2, 1), now).unwrap();
        assert!(queue.take(now).unwrap().is_none());
        let later = now + REORDER_WAIT;
        assert!(queue.take(later).unwrap().is_none());
        assert!(queue.request_refresh);
        queue.insert(&packet(3, 3, 19), later).unwrap();
        assert_eq!(queue.take(later).unwrap().unwrap().order, 3);
    }
}
