use std::{
    io,
    net::{IpAddr, SocketAddr},
};
use tokio::net::TcpStream;

fn tail_address(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v) => u32::from(v) >> 22 == u32::from_be_bytes([100, 64, 0, 0]) >> 22,
        IpAddr::V6(v) => v.segments()[..3] == [0xfd7a, 0x115c, 0xa1e0],
    }
}

pub(crate) async fn connect(host: &str, port: u16) -> io::Result<TcpStream> {
    let addresses = tokio::net::lookup_host((host, port)).await?;
    let mut last = io::Error::other(
        "Use the remote desktop’s Tailscale IP or MagicDNS name and enable Tailscale.",
    );
    for address in addresses {
        #[cfg(any(
            test,
            all(target_os = "ios", target_env = "sim"),
            all(target_os = "macos", debug_assertions)
        ))]
        if address.ip().is_loopback() {
            return TcpStream::connect(address).await;
        }
        if tail_address(address.ip()) {
            match connect_tunnel(address).await {
                Ok(stream) => return Ok(stream),
                Err(error) => last = error,
            }
        }
    }
    Err(last)
}

// Pin the socket to the OS tunnel carrying a local tailnet address. A DNS
// suffix or CGNAT address alone cannot establish this. The user confirms the
// VPN and remote peer before the login is submitted.
#[cfg(any(target_vendor = "apple", target_os = "linux"))]
async fn connect_tunnel(address: SocketAddr) -> io::Result<TcpStream> {
    use nix::{ifaddrs::getifaddrs, net::if_::if_nametoindex};
    use socket2::SockRef;
    use std::num::NonZeroU32;
    use tokio::net::TcpSocket;

    let mut candidate = None;
    for interface in getifaddrs()? {
        #[cfg(target_vendor = "apple")]
        let is_tunnel = interface.interface_name.starts_with("utun");
        #[cfg(target_os = "linux")]
        let is_tunnel = interface.interface_name == "tailscale0";
        if !is_tunnel {
            continue;
        }
        let Some(addr) = interface.address else {
            continue;
        };
        let ip = if address.is_ipv4() {
            addr.as_sockaddr_in().map(|a| IpAddr::V4(a.ip()))
        } else {
            addr.as_sockaddr_in6().map(|a| IpAddr::V6(a.ip()))
        };
        let Some(ip) = ip.filter(|ip| tail_address(*ip)) else {
            continue;
        };
        let index = NonZeroU32::new(if_nametoindex(interface.interface_name.as_str())?)
            .ok_or_else(|| io::Error::other("Missing tunnel interface."))?;
        if let Some((prior, _)) = candidate
            && prior != index
        {
            return Err(io::Error::other(
                "Multiple VPNs have tailnet addresses. Select your Tailscale VPN.",
            ));
        }
        candidate = Some((index, ip));
    }
    let (_index, _local) = candidate
        .ok_or_else(|| io::Error::other("Enable Tailscale on this device and try again."))?;
    let socket = if address.is_ipv4() {
        TcpSocket::new_v4()?
    } else {
        TcpSocket::new_v6()?
    };
    #[cfg(target_os = "linux")]
    SockRef::from(&socket).bind_device(Some(b"tailscale0"))?;
    #[cfg(target_vendor = "apple")]
    if address.is_ipv4() {
        SockRef::from(&socket).bind_device_by_index_v4(Some(_index))?;
    } else {
        SockRef::from(&socket).bind_device_by_index_v6(Some(_index))?;
    }
    // macOS App Sandbox denies an explicit bind(2) for a client-only app.
    // IP_BOUND_IF still pins the outbound connect to the selected tunnel.
    #[cfg(not(target_os = "macos"))]
    socket.bind(SocketAddr::new(_local, 0))?;
    let stream = socket.connect(address).await?;
    if !tail_address(stream.local_addr()?.ip()) {
        return Err(io::Error::other(
            "The connection did not use a Tailscale address.",
        ));
    }
    Ok(stream)
}

#[cfg(not(any(target_vendor = "apple", target_os = "linux")))]
async fn connect_tunnel(_: SocketAddr) -> io::Result<TcpStream> {
    Err(io::Error::new(
        io::ErrorKind::Unsupported,
        "Tailnet interface binding is currently available on Apple devices and Linux.",
    ))
}
