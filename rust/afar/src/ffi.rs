use crate::{Endpoint, MAX_ADDRESS_BYTES, ParseError};
use std::{
    ffi::{CString, c_char},
    ptr, slice, str,
};

#[repr(C)]
pub struct AfarEndpointResult {
    host: *mut c_char,
    port: u16,
    error: u8,
}

// The caller owns the input bytes for this call and releases the returned host once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn afar_parse_endpoint(
    bytes: *const u8,
    len: usize,
    require_scheme: bool,
) -> AfarEndpointResult {
    let result = if bytes.is_null() || len > MAX_ADDRESS_BYTES {
        Err(ParseError::InvalidAddress)
    } else {
        str::from_utf8(unsafe { slice::from_raw_parts(bytes, len) })
            .map_err(|_| ParseError::InvalidAddress)
            .and_then(if require_scheme {
                Endpoint::parse_link
            } else {
                Endpoint::parse
            })
    };
    match result {
        Ok(endpoint) => AfarEndpointResult {
            // Validated hosts cannot contain interior NUL bytes.
            host: CString::new(endpoint.host).unwrap().into_raw(),
            port: endpoint.port,
            error: 0,
        },
        Err(error) => AfarEndpointResult {
            host: ptr::null_mut(),
            port: 0,
            error: match error {
                ParseError::InvalidAddress => 1,
                ParseError::EmbeddedCredentials => 2,
                ParseError::UnsupportedOptions => 3,
            },
        },
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn afar_free_host(host: *mut c_char) {
    if !host.is_null() {
        drop(unsafe { CString::from_raw(host) });
    }
}
