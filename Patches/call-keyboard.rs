// Modified by f1owerain for iPhone-skydive. See CHANGELOG.md.
// Do not register on the touch service. Closing this separate HID client
// removes the keyboard even when the phone remains connected for touch.
use super::{keyboard_lease::{Lease, Phase}, tcp, RsdHandshake,
            UniversalHidServiceClient, KeyboardServiceConfiguration};
use idevice::RsdService;
use std::{sync::Mutex, time::Duration};

static STATE: Mutex<Lease> = Mutex::new(Lease::new());
pub(super) static WAKE: tokio::sync::Notify = tokio::sync::Notify::const_new();

pub(super) struct Owner;
impl Owner {
    pub(super) fn attach() -> Option<Self> {
        if STATE.lock().ok()?.attach() { Some(Self) } else { None }
    }
    pub(super) fn request(&self) -> Option<u64> { STATE.lock().ok()?.request() }
    pub(super) fn complete(&self, token: u64, ok: bool) -> bool {
        STATE.lock().is_ok_and(|mut s| s.complete(token, ok))
    }
    pub(super) fn fail(&self, token: u64) {
        if let Ok(mut s) = STATE.lock() { s.fail(token); }
    }
}
impl Drop for Owner {
    fn drop(&mut self) {
        if let Ok(mut s) = STATE.lock() { s.detach(); }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn skydive_keyboard_begin() -> u64 {
    let token = STATE.lock().map_or(0, |mut s| s.begin());
    if token != 0 { WAKE.notify_one(); }
    token
}
#[unsafe(no_mangle)]
pub extern "C" fn skydive_keyboard_status(token: u64) -> i32 {
    STATE.lock().map_or(Phase::Idle, |s| s.phase(token)) as i32
}
#[unsafe(no_mangle)]
pub extern "C" fn skydive_keyboard_end(token: u64) {
    if STATE.lock().is_ok_and(|mut s| s.end(token)) { WAKE.notify_one(); }
}

type Client = UniversalHidServiceClient<Box<dyn idevice::ReadWrite>>;
pub(super) struct Keyboard { pub token: u64, pub client: Client, pub service: u64 }
impl Keyboard {
    pub(super) fn active(&self) -> bool {
        skydive_keyboard_status(self.token) == Phase::Ready as i32
    }
}

// Pinned by the existing PNG loop across screenshots. Cancellation drops both
// in-progress registration and any open keyboard. No background task survives.
pub(super) async fn open(token: Option<u64>, mut adapter: tcp::handle::AdapterHandle,
                         mut handshake: RsdHandshake) -> (u64, Option<Keyboard>) {
    let Some(token) = token else { return std::future::pending().await; };
    let keyboard = tokio::time::timeout(Duration::from_millis(1250), async {
        let mut client = UniversalHidServiceClient::connect_rsd(&mut adapter, &mut handshake).await.ok()?;
        if skydive_keyboard_status(token) != Phase::Opening as i32 { return None; }
        let service = client.create_keyboard_service(&KeyboardServiceConfiguration::default()).await.ok()?;
        tokio::time::sleep(Duration::from_millis(300)).await;
        Some(Keyboard { token, client, service })
    }).await.ok().flatten();
    (token, keyboard)
}
