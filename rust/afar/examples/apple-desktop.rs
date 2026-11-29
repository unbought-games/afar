//! Headless consumer of Afar's Apple extension. The password is read from a pipe.
//! Output is an Annex B HEVC stream suitable for FFmpeg's Linux software decoder.
use afar::{Endpoint, apple::ApplePeer};
use std::{
    io::{self, BufRead, IsTerminal, Write},
    net::SocketAddr,
    time::Duration,
};
use zeroize::Zeroizing;
#[tokio::main(flavor = "current_thread")]
async fn main() -> io::Result<()> {
    let mut args: Vec<_> = std::env::args().skip(1).collect();
    if let [cmd, address] = args.as_slice()
        && cmd == "identify"
    {
        let ep = Endpoint::parse(address).map_err(|_| io::Error::other("Invalid endpoint."))?;
        let peer = ApplePeer::connect(&ep).await?;
        for byte in peer.fingerprint() {
            print!("{byte:02x}");
        }
        println!();
        return Ok(());
    }
    let check_input = args.last().is_some_and(|a| a == "--check-fixture-input");
    let move_pointer = args.last().is_some_and(|a| a == "--move-pointer");
    if move_pointer {
        args.pop();
    }
    if check_input {
        if !cfg!(all(target_os = "linux", feature = "linux-ffmpeg")) {
            return Err(io::Error::other(
                "Fixture input check requires the Linux FFmpeg adapter.",
            ));
        }
        args.pop();
    }
    if args.len() != 3 || io::stdin().is_terminal() {
        return Err(io::Error::other(
            "Usage: provide password on stdin; apple-desktop IP:PORT SHA256_HOST_KEY USER > desktop.hevc",
        ));
    }
    let address: SocketAddr = args[0].parse().map_err(io::Error::other)?;
    if check_input && (!address.ip().is_loopback() || args[2] != "afar") {
        return Err(io::Error::other(
            "Fixture input is restricted to the loopback test account.",
        ));
    }
    let mut pin = [0u8; 32];
    if args[1].len() != 64 || !args[1].is_ascii() {
        return Err(io::Error::other("Expected SHA-256 host fingerprint."));
    }
    for (b, hex) in pin.iter_mut().zip(args[1].as_bytes().as_chunks::<2>().0) {
        *b = u8::from_str_radix(std::str::from_utf8(hex).unwrap(), 16).map_err(io::Error::other)?;
    }
    let mut password = Zeroizing::new(String::new());
    io::stdin().lock().read_line(&mut password)?;
    if password.ends_with('\n') {
        password.pop();
        if password.ends_with('\r') {
            password.pop();
        }
    }
    if password.is_empty() {
        return Err(io::Error::other("Missing password."));
    }
    let peer = ApplePeer::connect_pinned(address, pin).await?;
    let session = peer.sign_in(pin, &args[2], &password).await?;
    drop(password);
    eprintln!("RSA-SRP verified");
    let display = session
        .open_display(1280, 720, check_input || move_pointer)
        .await?;
    eprintln!("Protected control active");
    let mut media = display.start_video_with_cursor(move_pointer).await?;
    let mut cursor = media.cursor_updates();
    let mut stdout = io::stdout().lock();
    let mut nals = 0;
    #[cfg(all(target_os = "linux", feature = "linux-ffmpeg"))]
    let mut decoder = afar::apple::linux::LinuxDecoder::new(1280, 720)?;
    #[cfg(all(target_os = "linux", feature = "linux-ffmpeg"))]
    let mut displayed = 0u32;
    #[cfg(all(target_os = "linux", feature = "linux-ffmpeg"))]
    let mut click_visible = false;
    let started = tokio::time::Instant::now();
    let mut until = started + Duration::from_secs(16);
    while let Ok(nal) = tokio::time::timeout_at(until, media.next_nal()).await {
        let nal = nal.inspect_err(|_| {
            eprintln!(
                "Video receive counters: {} datagrams, {} video packets, {} authenticated.",
                media.stats().received_datagrams,
                media.stats().video_packets,
                media.stats().authenticated_packets
            );
        })?;
        if let Some(cursor) = &mut cursor
            && cursor.has_changed().unwrap_or(false)
        {
            match &*cursor.borrow_and_update() {
                afar::apple::CursorShape::Hidden => eprintln!("Host hid cursor"),
                afar::apple::CursorShape::Arrow => eprintln!("Local arrow cursor"),
                afar::apple::CursorShape::Image(image) => eprintln!(
                    "Remote cursor {} × {}, hotspot {:?}",
                    image.width, image.height, image.hotspot
                ),
            }
        }
        if nals == 0 {
            until = tokio::time::Instant::now() + Duration::from_secs(6);
        }
        #[cfg(all(target_os = "linux", feature = "linux-ffmpeg"))]
        if decoder.dimensions() != media.dimensions() {
            let (width, height) = media.dimensions();
            decoder = afar::apple::linux::LinuxDecoder::new(width, height)?;
        }
        #[cfg(all(target_os = "linux", feature = "linux-ffmpeg"))]
        if let Some(frame) = decoder.push(&nal)? {
            displayed += 1;
            if check_input && displayed == 2 {
                media.pointer(640, 360, 1).await?;
                media.pointer(640, 360, 0).await?;
            }
            if check_input && displayed > 2 {
                let center = &frame[(360 * 1280 + 640) * 4..][..3];
                click_visible |= center
                    .iter()
                    .zip([85u8, 187, 34])
                    .all(|(a, b)| a.abs_diff(b) < 15);
            }
        }
        if move_pointer && matches!(nals, 30 | 100) {
            let (width, height) = media.dimensions();
            let (x, y) = if nals == 30 {
                (width / 4, height / 4)
            } else {
                (width - width / 4, height - height / 3)
            };
            media.pointer(x, y, 0).await?;
            eprintln!("Sent pointer move to ({x}, {y}).");
        }
        stdout.write_all(&[0, 0, 0, 1])?;
        stdout.write_all(&nal.bytes)?;
        nals += 1;
    }
    if nals == 0 {
        return Err(io::Error::other("No HEVC data received from the Mini."));
    }
    #[cfg(all(target_os = "linux", feature = "linux-ffmpeg"))]
    {
        if check_input && !click_visible {
            return Err(io::Error::other(
                "Linux did not display the fixture response to a click.",
            ));
        }
        if displayed == 0 {
            return Err(io::Error::other("Linux did not decode a complete desktop."));
        }
        eprintln!("Decoded {displayed} complete desktops with libavcodec.");
    }
    let stats = media.stats();
    eprintln!(
        "Received {nals} HEVC NAL units, {:.2} Mbit/s authenticated video, {} refresh requests.",
        stats.authenticated_bytes as f64 * 8.0 / 1_000_000.0 / started.elapsed().as_secs_f64(),
        stats.refresh_requests
    );
    Ok(())
}
