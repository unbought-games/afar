//! User-facing copy and technical context travel separately through the UI bridge.
use std::{fmt, io};

#[derive(Debug)]
pub(crate) struct ErrorReport {
    pub message: String,
    pub diagnostic: String,
}

impl ErrorReport {
    pub fn error(
        kind: io::ErrorKind,
        message: impl Into<String>,
        diagnostic: impl Into<String>,
    ) -> io::Error {
        io::Error::new(
            kind,
            Self {
                message: message.into(),
                diagnostic: diagnostic.into(),
            },
        )
    }

    pub fn from_io(error: &io::Error) -> Option<&Self> {
        error.get_ref()?.downcast_ref()
    }
}

impl fmt::Display for ErrorReport {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{} ({})", self.message, self.diagnostic)
    }
}

impl std::error::Error for ErrorReport {}
