//! Recovery and presentation accounting shared by native clients. Times are
//! monotonic offsets from connect, return to foreground, or loss of transport.
use std::{io, time::Duration};
use tokio::time::Instant;

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Visit {
    Cold,
    Resume,
    Reconnect,
}

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Reason {
    None,
    Inactive,
    NetworkChanged,
    ScreenStalled,
    TransportLost,
    CredentialsRejected,
    TrustChanged,
    VideoUnavailable,
    Protocol,
    Cancelled,
    BackgroundLimit,
    InputReset,
}
impl Reason {
    pub(crate) fn error(self, message: &'static str) -> io::Error {
        io::Error::other(Failure(self, message))
    }

    pub(super) fn classify(e: &io::Error) -> Self {
        if let Some(f) = e.get_ref().and_then(|e| e.downcast_ref::<Failure>()) {
            return f.0;
        }
        match e.kind() {
            io::ErrorKind::PermissionDenied => Self::CredentialsRejected,
            io::ErrorKind::UnexpectedEof
            | io::ErrorKind::ConnectionReset
            | io::ErrorKind::BrokenPipe
            | io::ErrorKind::ConnectionAborted
            | io::ErrorKind::NotConnected
            | io::ErrorKind::ConnectionRefused
            | io::ErrorKind::HostUnreachable
            | io::ErrorKind::NetworkUnreachable
            | io::ErrorKind::TimedOut => Self::TransportLost,
            _ => Self::Protocol,
        }
    }
}
#[derive(Debug)]
struct Failure(Reason, &'static str);
impl std::fmt::Display for Failure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.1)
    }
}
impl std::error::Error for Failure {}

#[derive(Clone, Copy, Debug)]
pub struct Presentation {
    pub visit: Visit,
    pub elapsed: Duration,
    pub interaction: Duration,
    pub ready: Duration,
}

pub(super) struct BackgroundGrace {
    limit: Duration,
    started: Instant,
    #[cfg(all(target_vendor = "apple", not(test)))]
    started_ns: u64,
}

impl BackgroundGrace {
    pub fn new(limit: Duration) -> Self {
        Self {
            limit,
            started: Instant::now(),
            #[cfg(all(target_vendor = "apple", not(test)))]
            started_ns: Self::continuous_ns(),
        }
    }
    // Darwin's continuous monotonic clock includes device sleep.
    #[cfg(all(target_vendor = "apple", not(test)))]
    fn continuous_ns() -> u64 {
        let mut time = nix::libc::timespec {
            tv_sec: 0,
            tv_nsec: 0,
        };
        // CLOCK_MONOTONIC_RAW is available on every supported Apple deployment target.
        unsafe { nix::libc::clock_gettime(nix::libc::CLOCK_MONOTONIC_RAW, &mut time) };
        (time.tv_sec as u64) * 1_000_000_000 + time.tv_nsec as u64
    }
    pub fn remaining(&self) -> Duration {
        let elapsed = self.started.elapsed();
        #[cfg(all(target_vendor = "apple", not(test)))]
        let elapsed = elapsed.max(Duration::from_nanos(
            Self::continuous_ns().saturating_sub(self.started_ns),
        ));
        self.limit.saturating_sub(elapsed)
    }
}

pub(super) struct Recovery {
    pub epoch: u32,
    pub active: bool,
    pub background: Option<BackgroundGrace>,
    pub online: bool,
    pub reason: Reason,
    pub visit: Visit,
    pub ever_presented: bool,
    pub presentation: Option<Presentation>,
    started: Instant,
    ready: Option<Instant>,
    pub last_ready: Option<Instant>,
    prompt: Option<Instant>,
    interaction: Duration,
    issued: u32,
    ready_tokens: std::collections::VecDeque<u64>,
    retries: usize,
}

impl Default for Recovery {
    fn default() -> Self {
        Self {
            epoch: 1,
            active: true,
            background: None,
            online: true,
            reason: Reason::None,
            visit: Visit::Cold,
            ever_presented: false,
            presentation: None,
            started: Instant::now(),
            ready: None,
            last_ready: None,
            prompt: None,
            interaction: Duration::ZERO,
            issued: 0,
            ready_tokens: Default::default(),
            retries: 0,
        }
    }
}

impl Recovery {
    pub fn invalidate(&mut self, reason: Reason) {
        if self.presentation.is_some() {
            self.visit = Visit::Resume;
            self.restart_clock();
        }
        self.reason = reason;
        self.epoch += 1;
        self.issued = 0;
        self.ready_tokens.clear();
        self.ready = None;
        self.last_ready = None;
        self.presentation = None;
    }
    pub fn restart_clock(&mut self) {
        self.started = Instant::now();
        self.interaction = Duration::ZERO;
    }
    pub fn prompt_open(&mut self) {
        self.prompt = Some(Instant::now());
    }
    pub fn prompt_closed(&mut self) {
        if let Some(start) = self.prompt.take() {
            self.interaction += start.elapsed();
        }
    }

    pub fn issue(&mut self, epoch: u32) -> Option<u64> {
        if epoch != self.epoch || !self.active {
            return None;
        }
        self.issued += 1;
        Some((u64::from(epoch) << 32) | u64::from(self.issued))
    }
    pub fn ready(&mut self, token: u64) -> bool {
        if !self.valid(token) {
            return false;
        }
        let now = Instant::now();
        self.last_ready = Some(now);
        if self.presentation.is_none() {
            self.ready.get_or_insert(now);
            if self.ready_tokens.len() == 64 {
                self.ready_tokens.pop_front();
            }
            self.ready_tokens.push_back(token);
        }
        true
    }
    fn valid(&self, token: u64) -> bool {
        self.active
            && (token >> 32) == u64::from(self.epoch)
            && (1..=self.issued).contains(&(token as u32))
    }
    pub fn presented(&mut self, token: u64) -> bool {
        if !self.valid(token) || !self.ready_tokens.contains(&token) || self.presentation.is_some()
        {
            return false;
        }
        let Some(ready) = self.ready else {
            return false;
        };
        self.presentation = Some(Presentation {
            visit: self.visit,
            elapsed: self.started.elapsed(),
            interaction: self.interaction,
            ready: ready.duration_since(self.started),
        });
        self.reason = Reason::None;
        self.ever_presented = true;
        self.retries = 0;
        true
    }
    pub fn manual_retry(&mut self) {
        self.invalidate(Reason::TransportLost);
        self.visit = Visit::Reconnect;
        self.retries = 0;
    }
    pub fn retry_delay(&mut self, reason: Reason) -> Option<Duration> {
        if !self.ever_presented || !matches!(reason, Reason::TransportLost | Reason::ScreenStalled)
        {
            return None;
        }
        let delay = *[250, 1000, 3000].get(self.retries)?;
        self.invalidate(reason);
        self.visit = Visit::Reconnect;
        self.retries += 1;
        Some(Duration::from_millis(delay))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test(start_paused = true)]
    async fn presentation_requires_a_ready_picture_from_this_visit() {
        let mut state = Recovery::default();
        state.prompt_open();
        tokio::time::advance(Duration::from_secs(3)).await;
        state.prompt_closed();
        let header = state.issue(state.epoch).unwrap();
        let first = state.issue(state.epoch).unwrap();
        assert!(!state.presented(first));
        assert!(state.ready(first));
        assert!(!state.presented(header));
        tokio::time::advance(Duration::from_millis(40)).await;
        assert!(state.presented(first));
        let timing = state.presentation.unwrap();
        assert_eq!(timing.visit, Visit::Cold);
        assert_eq!(timing.interaction, Duration::from_secs(3));
        assert_eq!(timing.elapsed - timing.ready, Duration::from_millis(40));

        state.invalidate(Reason::NetworkChanged);
        let unchanged_picture = state.issue(state.epoch).unwrap();
        assert!(state.ready(unchanged_picture));
        assert!(!state.presented(first));
        assert!(state.presented(unchanged_picture));
        assert_eq!(state.presentation.unwrap().visit, Visit::Resume);
        assert!(!state.presented(unchanged_picture));
    }
    #[test]
    fn retries_require_a_prior_presentation_and_stop_after_three_transports() {
        let mut state = Recovery::default();
        assert!(state.retry_delay(Reason::TransportLost).is_none());
        let first = state.issue(state.epoch).unwrap();
        state.ready(first);
        state.presented(first);
        for reason in [
            Reason::CredentialsRejected,
            Reason::TrustChanged,
            Reason::VideoUnavailable,
            Reason::Protocol,
        ] {
            assert!(state.retry_delay(reason).is_none());
        }
        for ms in [250, 1000, 3000] {
            assert_eq!(
                state.retry_delay(Reason::TransportLost),
                Some(Duration::from_millis(ms))
            );
            assert!(!state.presented(first));
        }
        assert!(state.retry_delay(Reason::TransportLost).is_none());
        let reconnected = state.issue(state.epoch).unwrap();
        assert!(state.ready(reconnected));
        assert!(state.presented(reconnected));
        assert_eq!(state.presentation.unwrap().visit, Visit::Reconnect);
        assert_eq!(
            state.retry_delay(Reason::TransportLost),
            Some(Duration::from_millis(250))
        );
    }
}
