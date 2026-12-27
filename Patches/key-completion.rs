// SkyPhone has one active phone control loop. Bind a one-shot completion
// to the actual queued key, so disposal on suspension also wakes the caller.
type KeyCallback = extern "C" fn(u64, bool);
static NEXT_KEY: std::sync::Mutex<Option<KeyCompletion>> = std::sync::Mutex::new(None);
use std::sync::atomic::{AtomicU64 as KeyTicket, Ordering as KeyOrder};
static ACTIVE_KEY: KeyTicket = KeyTicket::new(0);

// The queue may outlive a Swift wait. Invalidate *before* a mode change
// instead of letting a queued paste fall through to a different keyboard.
#[unsafe(no_mangle)]
pub extern "C" fn skydive_invalidate_keys() {
    ACTIVE_KEY.store(0, KeyOrder::Release);
}

pub(crate) struct KeyCompletion {
    id: u64,
    callback: Option<KeyCallback>,
}

impl KeyCompletion {
    pub(crate) fn current(&self) -> bool {
        self.id != 0 && ACTIVE_KEY.load(KeyOrder::Acquire) == self.id
    }
    pub(crate) fn released(mut self) {
        if let Some(callback) = self.callback.take() { callback(self.id, true); }
    }
}
impl Drop for KeyCompletion {
    fn drop(&mut self) {
        if let Some(callback) = self.callback.take() { callback(self.id, false); }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn skydive_track_key(id: u64, callback: KeyCallback) -> bool {
    let Ok(mut slot) = NEXT_KEY.lock() else { return false };
    if id == 0 || slot.is_some() { return false; }
    ACTIVE_KEY.store(id, KeyOrder::Release);
    *slot = Some(KeyCompletion { id, callback: Some(callback) });
    true
}

#[unsafe(no_mangle)]
pub extern "C" fn skydive_cancel_key(id: u64) {
    let _ = ACTIVE_KEY.compare_exchange(id, 0, KeyOrder::AcqRel, KeyOrder::Acquire);
    if let Ok(mut slot) = NEXT_KEY.lock() {
        if slot.as_ref().is_some_and(|key| key.id == id) { slot.take(); }
    }
}

#[cfg(test)]
#[test]
fn release_and_discard_signal_only_the_queued_key() {
    use std::sync::atomic::{AtomicU64, Ordering};
    static RESULT: AtomicU64 = AtomicU64::new(0);
    extern "C" fn complete(id: u64, success: bool) {
        RESULT.store(id * 10 + u64::from(success), Ordering::SeqCst);
    }
    assert!(skydive_track_key(1, complete));
    assert!(!skydive_track_key(2, complete));
    let key = NEXT_KEY.lock().unwrap().take().unwrap();
    assert!(key.current());
    assert_eq!(RESULT.load(Ordering::SeqCst), 0);
    key.released();
    assert_eq!(RESULT.load(Ordering::SeqCst), 11);
    assert!(skydive_track_key(2, complete));
    skydive_cancel_key(1);
    assert_eq!(RESULT.load(Ordering::SeqCst), 11);
    let delayed = NEXT_KEY.lock().unwrap().take().unwrap();
    assert!(delayed.current());
    skydive_invalidate_keys();
    assert!(!delayed.current());
    drop(delayed);
    assert_eq!(RESULT.load(Ordering::SeqCst), 20);
    assert!(skydive_track_key(3, complete));
    let expired = NEXT_KEY.lock().unwrap().take().unwrap();
    skydive_cancel_key(3);
    assert!(!expired.current());
    drop(expired);
    assert_eq!(RESULT.load(Ordering::SeqCst), 30);
}
