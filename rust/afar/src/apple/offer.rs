//! AVConference capability plists. The field numbers here follow offers generated
//! locally on macOS 26.6.2 for one SDR display. All stream IDs and keys are fresh.
use super::invalid;
use flate2::{Compression, write::ZlibEncoder};
use plist::{Dictionary, Value};
use prost::Message;
use std::{
    io::{self, Write},
    time::{SystemTime, UNIX_EPOCH},
};
use uuid::Uuid;
use zeroize::Zeroizing;

#[derive(Message, Clone)]
struct Level {
    #[prost(uint32, tag = "1")]
    kind: u32,
    #[prost(uint32, tag = "2")]
    direction: u32,
    #[prost(uint32, tag = "3")]
    limit: u32,
    #[prost(uint32, optional, tag = "4")]
    reserved: Option<u32>,
}
#[derive(Message, Clone)]
struct Codec {
    #[prost(uint32, tag = "1")]
    payload: u32,
    #[prost(message, repeated, tag = "2")]
    levels: Vec<Level>,
    #[prost(string, tag = "3")]
    parameters: String,
    #[prost(uint32, tag = "4")]
    codec: u32,
}
#[derive(Message, Clone)]
struct Video {
    #[prost(uint32, tag = "1")]
    source: u32,
    #[prost(uint32, optional, tag = "2")]
    direction: Option<u32>,
    #[prost(message, repeated, tag = "3")]
    codecs: Vec<Codec>,
    #[prost(uint32, tag = "4")]
    width: u32,
    #[prost(uint32, tag = "5")]
    height: u32,
    #[prost(uint32, tag = "6")]
    tiles: u32,
    #[prost(uint32, tag = "7")]
    rate_control: u32,
    #[prost(uint32, tag = "8")]
    formats: u32,
    #[prost(uint32, tag = "9")]
    sdr: u32,
    #[prost(uint32, tag = "12")]
    version: u32,
}
#[derive(Message, Clone)]
struct Audio {
    #[prost(uint32, tag = "1")]
    source: u32,
    #[prost(uint32, optional, tag = "2")]
    direction: Option<u32>,
    #[prost(uint32, optional, tag = "3")]
    channels: Option<u32>,
    #[prost(uint32, tag = "4")]
    bitrate: u32,
    #[prost(uint32, optional, tag = "5")]
    reserved: Option<u32>,
    #[prost(uint32, optional, tag = "6")]
    flags: Option<u32>,
}
#[derive(Message, Clone)]
struct Tier {
    #[prost(uint32, optional, tag = "1")]
    kind: Option<u32>,
    #[prost(uint32, optional, tag = "2")]
    rate: Option<u32>,
    #[prost(uint32, optional, tag = "3")]
    buffer: Option<u32>,
}
#[derive(Message, Clone)]
struct Capabilities {
    #[prost(uint32, tag = "1")]
    version: u32,
    #[prost(uint32, tag = "2")]
    role: u32,
    #[prost(message, optional, tag = "3")]
    audio: Option<Audio>,
    #[prost(message, optional, tag = "5")]
    video: Option<Video>,
    #[prost(string, tag = "6")]
    agent: String,
    #[prost(uint32, optional, tag = "8")]
    flags: Option<u32>,
    #[prost(message, repeated, tag = "9")]
    tiers: Vec<Tier>,
    #[prost(uint64, tag = "13")]
    timestamp: u64,
    #[prost(uint32, tag = "14")]
    clock_version: u32,
    #[prost(uint32, optional, tag = "16")]
    reserved: Option<u32>,
}
fn capabilities(video: Option<Video>, audio: Option<Audio>, call: Uuid) -> io::Result<Vec<u8>> {
    let mode = if video.is_some() { 7 } else { 8 };
    let time = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_err(io::Error::other)?;
    let ntp = ((time.as_secs() + 2_208_988_800) << 32)
        | ((u64::from(time.subsec_nanos()) << 32) / 1_000_000_000);
    let caps = Capabilities {
        version: 1,
        role: 1,
        video,
        audio,
        agent: "Afar".into(),
        flags: Some(0),
        timestamp: ntp,
        clock_version: 2,
        reserved: Some(0),
        tiers: [
            (0, 6_000_000, Some(131072)),
            (0, 20_000_000, Some(98304)),
            // The Mac chooses its maximum HEVC bitrate from these discrete tiers.
            (0, 40_000_000, Some(12288)),
            (0, 60_000_000, Some(262144)),
            (0, 75_000_000, Some(524288)),
            (0, 100_000_000, Some(1048576)),
            (4074, 0, Some(16384)),
        ]
        .into_iter()
        .map(|(k, r, b)| Tier {
            kind: Some(k),
            rate: Some(r),
            buffer: b,
        })
        .collect(),
    };
    let mut compressor = ZlibEncoder::new(Vec::new(), Compression::fast());
    compressor.write_all(&caps.encode_to_vec())?;
    let mut props = Dictionary::new();
    props.insert(
        "avcMediaStreamNegotiatorMode".into(),
        Value::Integer(mode.into()),
    );
    props.insert(
        "avcMediaStreamNegotiatorMediaBlob".into(),
        Value::Data(compressor.finish()?),
    );
    props.insert(
        "avcMediaStreamOptionCallID".into(),
        call.to_string().to_uppercase().into(),
    );
    let mut buffer = Vec::new();
    Value::Dictionary(props)
        .to_writer_binary(&mut buffer)
        .map_err(io::Error::other)?;
    Ok(buffer)
}
pub(super) struct Offer {
    pub message: Zeroizing<Vec<u8>>,
    pub receiver: Zeroizing<[u8; 46]>,
    pub sender: Zeroizing<[u8; 46]>,
    pub video_ssrc: u32,
}
impl Offer {
    pub fn new(w: u16, h: u16, local_cursor: bool) -> io::Result<Self> {
        let call = Uuid::new_v4();
        let source = rand::random::<u32>();
        let codec = Codec {
            payload: 100,
            levels: [1, 2]
                .into_iter()
                .map(|direction| Level {
                    kind: 1,
                    direction,
                    limit: 50115,
                    reserved: Some(0),
                })
                .collect(),
            parameters: "FLS;LF:-1;POS:5;EOD:1;HTS:2;RR:3;POSE:4;".into(),
            codec: 14,
        };
        let video = Video {
            source,
            direction: Some(0),
            codecs: vec![codec],
            width: w.into(),
            height: h.into(),
            tiles: 1,
            rate_control: 1,
            formats: 63,
            sdr: 1,
            version: 1,
        };
        let audio = Audio {
            source: rand::random(),
            direction: Some(0),
            channels: Some(0),
            bitrate: 1,
            reserved: Some(0),
            flags: Some(0),
        };
        let vo = capabilities(Some(video), None, call)?;
        let ao = capabilities(None, Some(audio), call)?;
        let mut message = Zeroizing::new(vec![0u8; 128]);
        let len = 128 + ao.len() + 92 + vo.len();
        message[0] = 0x1c;
        message[2..4].copy_from_slice(&((len - 4) as u16).to_be_bytes());
        message[4..6].copy_from_slice(&2u16.to_be_bytes());
        // Stream 1 supports 60 Hz. Bit 2 requests video without cursor pixels.
        let flags = 1u32 | (u32::from(local_cursor) << 2);
        message[6..10].copy_from_slice(&flags.to_be_bytes());
        message[10..12].copy_from_slice(&(ao.len() as u16).to_be_bytes());
        message[12..14].copy_from_slice(&(vo.len() as u16).to_be_bytes());
        message[20..36].copy_from_slice(call.as_bytes());
        getrandom::getrandom(&mut message[36..128])
            .map_err(|_| invalid("Secure randomness unavailable."))?;
        message.extend(ao);
        let mut receiver = Zeroizing::new([0; 46]);
        let mut sender = Zeroizing::new([0; 46]);
        for key in [&mut sender, &mut receiver] {
            getrandom::getrandom(key.as_mut())
                .map_err(|_| invalid("Secure randomness unavailable."))?;
            message.extend(key.iter());
        }
        message.extend(vo);
        Ok(Self {
            message,
            receiver,
            sender,
            video_ssrc: source,
        })
    }
}

/// Extract the negotiated canvas from a complete binary property list inside
/// an authenticated media answer. The plist trailer gives an exact end offset,
/// so no trial deserialization of every possible prefix is needed.
pub(super) fn answer_geometry(record: &[u8]) -> io::Result<Option<(u16, u16)>> {
    use std::io::{Cursor, Read};
    let mut offset = 0;
    for _ in 0..3 {
        let Some(found) = record[offset..].windows(8).position(|w| w == b"bplist00") else {
            break;
        };
        let start = offset + found;
        let data = &record[start..];
        offset = start + 8;
        for (index, trailer) in data.windows(32).enumerate().skip(8) {
            if trailer[..6] != [0; 6]
                || ![1, 2, 4, 8].contains(&trailer[6])
                || ![1, 2, 4, 8].contains(&trailer[7])
            {
                continue;
            }
            let objects = u64::from_be_bytes(trailer[8..16].try_into().unwrap());
            let table = u64::from_be_bytes(trailer[24..32].try_into().unwrap());
            if objects == 0
                || objects > 4096
                || table.checked_add(objects * u64::from(trailer[6])) != Some(index as u64)
            {
                continue;
            }
            let Ok(Value::Dictionary(dict)) = Value::from_reader(Cursor::new(&data[..index + 32]))
            else {
                continue;
            };
            offset = start + index + 32;
            if let Some(blob) = dict
                .get("avcMediaStreamNegotiatorMediaBlob")
                .and_then(Value::as_data)
            {
                let mut body = Vec::new();
                flate2::read::ZlibDecoder::new(blob)
                    .take(65537)
                    .read_to_end(&mut body)?;
                if body.len() > 65536 {
                    return Err(invalid("Mac media answer exceeds negotiation budget."));
                }
                if let Some(v) = Capabilities::decode(body.as_slice())
                    .map_err(io::Error::other)?
                    .video
                {
                    if v.width == 0 || v.height == 0 {
                        break;
                    }
                    if v.width > 4096
                        || v.height > 4096
                        || v.width * v.height > 3840 * 2160
                        || !matches!(v.tiles, 0 | 1 | 4)
                    {
                        return Err(invalid("Mac selected unsupported display geometry."));
                    }
                    if !v.codecs.iter().any(|c| c.payload == 100 && c.codec == 14) {
                        return Err(invalid("Mac did not select HEVC."));
                    }
                    return Ok(Some((v.width as u16, v.height as u16)));
                }
            }
            break;
        }
    }
    Ok(None)
}
