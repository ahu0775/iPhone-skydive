// Modified by f1owerain for iPhone-skydive. See CHANGELOG.md.
// A keyboard belongs to one sharing interval on one authenticated PNG loop.
// Tokens never repeat across disconnect, stop/start or rapid foreground changes.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
#[repr(i32)]
pub(super) enum Phase { Idle = 0, Opening = 1, Ready = 2, Unavailable = 3 }

pub(super) struct Lease {
    owner: bool,
    serial: u64,
    phase: Phase,
}

impl Lease {
    pub(super) const fn new() -> Self {
        Self { owner: false, serial: 0, phase: Phase::Idle }
    }
    pub(super) fn attach(&mut self) -> bool {
        if self.owner { return false; }
        self.owner = true;
        true
    }
    pub(super) fn detach(&mut self) {
        self.owner = false;
        self.phase = Phase::Idle;
    }
    pub(super) fn begin(&mut self) -> u64 {
        if !self.owner || self.phase != Phase::Idle { return 0; }
        self.serial = self.serial.wrapping_add(1).max(1);
        self.phase = Phase::Opening;
        self.serial
    }
    pub(super) fn request(&self) -> Option<u64> {
        (self.phase == Phase::Opening).then_some(self.serial)
    }
    pub(super) fn phase(&self, token: u64) -> Phase {
        if self.serial == token { self.phase } else { Phase::Idle }
    }
    pub(super) fn complete(&mut self, token: u64, ok: bool) -> bool {
        if self.request() != Some(token) { return false; }
        self.phase = if ok { Phase::Ready } else { Phase::Unavailable };
        true
    }
    pub(super) fn fail(&mut self, token: u64) {
        if self.phase(token) == Phase::Ready { self.phase = Phase::Unavailable; }
    }
    pub(super) fn end(&mut self, token: u64) -> bool {
        if self.phase(token) == Phase::Idle { return false; }
        self.phase = Phase::Idle;
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn connection_without_sharing_never_creates_a_keyboard() {
        let mut s = Lease::new();
        assert_eq!(s.begin(), 0);
        assert!(s.attach());
        assert!(!s.attach());
        assert!(s.request().is_none());
        assert!(!s.end(0));
        s.detach();
        assert_eq!(s.begin(), 0);
    }
    #[test]
    fn late_open_cannot_take_over_another_share_or_connection() {
        let mut s = Lease::new();
        s.attach();
        let a = s.begin();
        assert_ne!(a, 0);
        assert_eq!(s.begin(), 0);
        assert!(s.end(a));
        let b = s.begin();
        assert!(!s.complete(a, true));
        assert_eq!(s.request(), Some(b));
        s.detach();
        assert!(!s.complete(b, true));
        s.attach();
        let c = s.begin();
        assert!(s.complete(c, true));
        assert!(!s.end(b));
        assert_eq!(s.phase(c), Phase::Ready);
        assert!(s.end(c));
        assert_eq!(s.phase(c), Phase::Idle);
    }
    #[test]
    fn failed_open_or_write_is_not_retried() {
        let mut s = Lease::new();
        s.attach();
        for opens in [true, false] {
            let t = s.begin();
            assert!(s.complete(t, opens));
            s.fail(t);
            assert_eq!(s.phase(t), Phase::Unavailable);
            assert!(!s.complete(t, true));
            assert!(s.request().is_none());
            assert_eq!(s.begin(), 0);
            assert!(s.end(t));
        }
    }
    #[test]
    fn quick_toggle_and_repair_dont_leak_a_registration() {
        let mut s = Lease::new();
        s.attach();
        for i in 1..=1024 {
            let t = s.begin();
            assert_eq!(t, i);
            if i % 2 == 0 { assert!(s.complete(t, true)); }
            assert!(s.end(t));
            assert!(!s.end(t));
            assert!(!s.complete(t, true));
            assert!(s.request().is_none());
        }
    }
}
