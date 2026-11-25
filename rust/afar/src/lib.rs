//! Portable VNC endpoint parsing and RFB desktop sessions for Afar clients.
use std::net::Ipv6Addr;
use url::Host;

pub mod apple;
mod error_report;
mod ffi;
mod rfb;

const MAX_ADDRESS_BYTES: usize = 4096;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Endpoint {
    pub host: String,
    pub port: u16,
}

#[derive(Debug, Copy, Clone, PartialEq, Eq)]
pub enum ParseError {
    InvalidAddress,
    EmbeddedCredentials,
    UnsupportedOptions,
}

impl Endpoint {
    /// Accept a host with an optional port, or a vnc:// link containing only that authority.
    pub fn parse(input: &str) -> Result<Self, ParseError> {
        Self::parse_input(input, false)
    }

    /// Require an absolute VNC link when the address came from the operating system.
    pub fn parse_link(input: &str) -> Result<Self, ParseError> {
        Self::parse_input(input, true)
    }

    fn parse_input(input: &str, require_scheme: bool) -> Result<Self, ParseError> {
        use ParseError::*;
        if input.len() > MAX_ADDRESS_BYTES {
            return Err(InvalidAddress);
        }
        let address = input.trim();
        let authority = match address.split_once("://") {
            Some((scheme, rest)) if scheme.eq_ignore_ascii_case("vnc") => {
                rest.strip_suffix('/').unwrap_or(rest)
            }
            None if !require_scheme => address,
            _ => return Err(InvalidAddress),
        };
        if authority.contains('@') {
            return Err(EmbeddedCredentials);
        }
        if authority.contains(['/', '?', '#', '\\']) {
            return Err(UnsupportedOptions);
        }
        let (host, port) = if let Some(rest) = authority.strip_prefix('[') {
            let (literal, suffix) = rest.split_once(']').ok_or(InvalidAddress)?;
            // RFC 6874 zone identifiers in links use an escaped percent delimiter.
            let (ip, zone) = literal
                .split_once("%25")
                .map_or((literal, None), |(ip, z)| (ip, Some(z)));
            let mut host = ip
                .parse::<Ipv6Addr>()
                .map_err(|_| InvalidAddress)?
                .to_string();
            if let Some(zone) = zone {
                if zone.is_empty()
                    || !zone
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || b"-._~".contains(&b))
                {
                    return Err(InvalidAddress);
                }
                host.push('%');
                host.push_str(zone);
            }
            let port = if suffix.is_empty() {
                None
            } else {
                Some(suffix.strip_prefix(':').ok_or(InvalidAddress)?)
            };
            (host, port)
        } else {
            let (name, port) = authority
                .split_once(':')
                .map_or((authority, None), |(h, p)| (h, Some(p)));
            let host = Host::parse(name).map_err(|_| InvalidAddress)?.to_string();
            let name = host.strip_suffix('.').unwrap_or(&host);
            if name.len() > 253
                || !name.split('.').all(|label| {
                    !label.is_empty()
                        && label.len() <= 63
                        && label
                            .bytes()
                            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
                })
            {
                return Err(InvalidAddress);
            }
            (host, port)
        };
        let port = match port {
            None => 5900,
            Some(s) if s.bytes().all(|b| b.is_ascii_digit()) => s
                .parse::<u16>()
                .ok()
                .filter(|&p| p != 0)
                .ok_or(InvalidAddress)?,
            Some(_) => return Err(InvalidAddress),
        };
        Ok(Self { host, port })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_supported_addresses() {
        for (input, host, port) in [
            (" Mini.Local ", "mini.local", 5900),
            ("VNC://localhost:1/", "localhost", 1),
            ("192.168.0.1:65535", "192.168.0.1", 65535),
            ("[::1]:5901", "::1", 5901),
            ("vnc://[fe80::1%25en0]/", "fe80::1%en0", 5900),
            ("vnc://caf%C3%A9.local", "xn--caf-dma.local", 5900),
        ] {
            assert_eq!(
                Endpoint::parse(input),
                Ok(Endpoint {
                    host: host.into(),
                    port
                })
            );
        }
    }

    #[test]
    fn links_require_an_authority_even_if_the_text_is_a_valid_manual_address() {
        assert!(Endpoint::parse("vnc:5901").is_ok());
        assert_eq!(
            Endpoint::parse_link("vnc:5901"),
            Err(ParseError::InvalidAddress)
        );
        assert_eq!(
            Endpoint::parse_link("VNC://mini.local"),
            Endpoint::parse("mini.local")
        );
    }

    #[test]
    fn rejects_ambiguous_or_unsupported_inputs() {
        for input in [
            "",
            "vnc://",
            "https://host",
            "vnc:host",
            "host:",
            "host:-1",
            "host:+1",
            "host:0",
            "host:65536",
            "::1",
            "[::1]bad",
            "[not-ip]",
            "vnc://[fe80::1%25]",
            "vnc://host?password=secret",
            "vnc://host#fragment",
            "vnc://user:pass@host",
            "vnc://host/path",
            "vnc://host%00",
            "vnc://host%40other",
            "host%xx",
            "host\\other",
            "a\0b",
            "a\nb",
            "a b",
            "a..b",
        ] {
            assert!(Endpoint::parse(input).is_err(), "{input:?}");
        }
    }
}

pub mod watch;
