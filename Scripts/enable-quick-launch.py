"""Patch only the disposable glide-pairing build tree."""
from pathlib import Path

src = Path('Rust/DeviceHubFFI/src')
protocol = src / 'protocol.rs'
text = protocol.read_text()
anchor = """    let mut next_capture = tokio::time::Instant::now();
    let result = 'probe: loop {"""
insert = """    let mut next_capture = tokio::time::Instant::now();
    // An adapter clone shares the authenticated tunnel. Keep the launch future
    // pinned across screenshots and drop it with the input loop on disconnect.
    let launch_adapter = adapter.clone();
    let launch_handshake = handshake.clone();
    let new_launch_worker = || quick_launch::serve(launch_adapter.clone(), launch_handshake.clone());
    let launches = new_launch_worker();
    tokio::pin!(launches);
    let result = 'probe: loop {"""
# Only the control loop services app launches. Geometry repair also watches cancellation.
select = """                (monitor, ready) = &mut foreground => {
                    foreground.set(monitor.next_change());
                    foreground_ready = ready;
                    invalidated = true;
                }"""
suspend = "            if invalidated && controls.suspend_input() {"
if any(text.count(token) != 1 for token in (anchor, select, suspend)):
    raise SystemExit('Unexpected screenshot loop')
text = text.replace(anchor, insert).replace(select, select + """
                _ = &mut launches, if !input_suspended => unreachable!("launch worker never completes"),""")
text = text.replace(suspend, suspend + """
                // This queue is independent of ControlGate. Drop its owner,
                // clear pending requests and only poll again after a fresh frame.
                launches.set(new_launch_worker());""")
(src / 'quick_launch.rs').write_bytes((Path(__file__).resolve().parents[1] / 'Patches/quick-launch.rs').read_bytes())
protocol.write_text(text + '\ninclude!("quick_launch.rs");\n')

# Attach the release acknowledgement inside the disposable native transport.
(src / 'key_completion.rs').write_bytes((Path(__file__).resolve().parents[1] / 'Patches/key-completion.rs').read_bytes())
session = src / 'session.rs'
def replace_once(text, before, after):
    if text.count(before) != 1:
        raise SystemExit('Unexpected keyboard path: ' + before)
    return text.replace(before, after)
text = replace_once(session.read_text(), '    Keyboard(KeyboardIntent),',
                    '    Keyboard(KeyboardIntent, Option<KeyCompletion>),')
text = replace_once(text, 'self.enqueue_input(generation, ControlCommand::Keyboard(intent), "keyboard_input")',
    '''let completion = if matches!(&intent, KeyboardIntent::Tap { .. }) {
            NEXT_KEY.lock().ok().and_then(|mut slot| slot.take())
        } else { None };
        self.enqueue_input(generation, ControlCommand::Keyboard(intent, completion), "keyboard_input")''')
session.write_text(text + '\ninclude!("key_completion.rs");\n')
text = protocol.read_text().replace('ControlCommand::Keyboard(_)', 'ControlCommand::Keyboard(_, _)')
text = replace_once(text, 'ControlCommand::Keyboard(KeyboardIntent::Tap { .. })',
                    'ControlCommand::Keyboard(KeyboardIntent::Tap { .. }, _)')
text = replace_once(text, 'ControlCommand::Keyboard(KeyboardIntent::Tap { usage: 4, modifiers: 0 })',
                    'ControlCommand::Keyboard(KeyboardIntent::Tap { usage: 4, modifiers: 0 }, None)')
text = replace_once(text, 'ControlCommand::Keyboard(intent) =>', 'ControlCommand::Keyboard(intent, completion) =>')
# The phone uses the PNG loop. Neither initial connection nor input repair
# should make the OS believe an external keyboard has been attached.
(src / 'phone_keys.rs').write_bytes((Path(__file__).resolve().parents[1] / 'Patches/phone-keys.rs').read_bytes())
text = replace_once(text, '''    let mut keyboard_service_id = stage(INPUT_TIMEOUT, input_service_connection_failed(),
        universal_hid.create_keyboard_service(&KeyboardServiceConfiguration::default())).await?;
    tokio::time::sleep(Duration::from_millis(300)).await;''',
    '    let keyboard_service_id = None; // never register a keyboard on the touch connection')
text = replace_once(text, '''                let keyboard = hid.create_keyboard_service(&KeyboardServiceConfiguration::default()).await.ok()?;
                tokio::time::sleep(Duration::from_millis(300)).await;
''', '')
text = replace_once(text, 'Some((hid, buttons, keyboard, surface))', 'Some((hid, buttons, surface))')
text = replace_once(text, '(universal_hid, indigo_hid, keyboard_service_id, touch) = new;',
                         '(universal_hid, indigo_hid, touch) = new;')
# Keep the separate legacy video transport and its held-key cleanup intact.
text = replace_once(text, '''    let keyboard_service_id = stage(
        INPUT_TIMEOUT,''', '''    let keyboard_service_id = Some(stage(
        INPUT_TIMEOUT,''')
text = replace_once(text, '''        universal_hid.create_keyboard_service(&KeyboardServiceConfiguration::default()),
    )
    .await?;''', '''        universal_hid.create_keyboard_service(&KeyboardServiceConfiguration::default()),
    )
    .await?);''')
if text.count("keyboard_service_id: u64,") != 6:
    raise SystemExit("Unexpected keyboard service layout")
text = text.replace("keyboard_service_id: u64,", "keyboard_service_id: Option<u64>,")
text = replace_once(text, '''struct HidKeyboardStateSink<'a> {
    universal_hid: &'a mut UniversalHidServiceClient<Box<dyn idevice::ReadWrite>>,
    keyboard_service_id: Option<u64>,''', '''struct HidKeyboardStateSink<'a> {
    universal_hid: &'a mut UniversalHidServiceClient<Box<dyn idevice::ReadWrite>>,
    keyboard_service_id: u64,''')
text = replace_once(text, '''                self.universal_hid
                    .cancel_keyboard(self.keyboard_service_id, None)
                    .await''', '''                match self.keyboard_service_id {
                    Some(id) => self.universal_hid.cancel_keyboard(id, None).await,
                    None => Ok(()),
                }''')
text = replace_once(text, '''            let mut sink = HidKeyboardStateSink {
                universal_hid,
                keyboard_service_id,
            };
            handle_keyboard_intent_with_sink(intent, cleanup, &mut sink).await''',
    '''            match keyboard_service_id {
                Some(id) if !matches!(intent, KeyboardIntent::Tap { usage: 0x19, modifiers: 0x08 }
                               | KeyboardIntent::Tap { usage: 0x04..=0x38, modifiers: 0x02 }) => {
                    let mut sink = HidKeyboardStateSink { universal_hid, keyboard_service_id: id };
                    handle_keyboard_intent_with_sink(intent, cleanup, &mut sink).await?;
                }
                _ => phone_key(indigo_hid, intent).await?,
            }
            if let Some(key) = completion { key.released(); }
            Ok(())''')
# The keyboard is an optional, separate lease. Pin its open future across
# captures. Neither connecting nor repairing the touch service requests it.
for name in ('keyboard-lease', 'call-keyboard'):
    (src / (name.replace('-', '_') + '.rs')).write_bytes(
        (Path(__file__).resolve().parents[1] / 'Patches' / (name + '.rs')).read_bytes())
# Keep the quick_launch include at EOF. The subsequent pinned iOS 27
# developer image patch requires that exact terminal context.
text = replace_once(text, 'include!("foreground.rs");', '''#[path = "keyboard_lease.rs"]
mod keyboard_lease;
#[path = "call_keyboard.rs"]
mod call_keyboard;
include!("foreground.rs");''')
text = replace_once(text, '    let launches = new_launch_worker();', '''    let keyboard_owner = call_keyboard::Owner::attach();
    let mut call_keys: Option<call_keyboard::Keyboard> = None;
    let open_keys = |token| call_keyboard::open(token, launch_adapter.clone(), launch_handshake.clone());
    let opening = open_keys(None);
    tokio::pin!(opening);
    let launches = new_launch_worker();''')
text = replace_once(text, '                _ = &mut launches, if !input_suspended', '''                _ = call_keyboard::WAKE.notified(), if keyboard_owner.is_some() => {
                    // Release without disturbing the touch surface, even while
                    // suspended. Stop followed by start may coalesce into one wake.
                    if !call_keys.as_ref().is_some_and(|k| k.active()) {
                        call_keys = None;
                        opening.set(open_keys(keyboard_owner.as_ref().and_then(|o| o.request())));
                    }
                    continue;
                }
                (token, opened) = &mut opening => {
                    opening.set(open_keys(None));
                    if keyboard_owner.as_ref().is_some_and(|o| o.complete(token, opened.is_some())) {
                        call_keys = opened;
                    }
                    continue;
                }
                _ = &mut launches, if !input_suspended''')
text = replace_once(text, '                    let delivery = async {\n                        match (touch.as_mut(), command) {',
    '''                    if matches!(&command, ControlCommand::Keyboard(_, Some(k)) if !k.current()) { continue; }
                    if matches!(&command, ControlCommand::Keyboard(KeyboardIntent::Tap { .. }, _)) {
                        if let Some(keyboard) = call_keys.as_mut() {
                            if !keyboard.active() { continue; }
                            let mut keys = InputCleanupState::default();
                            let write = handle_control_command(command, None, 0, &mut keyboard.client,
                                Some(keyboard.service), &mut indigo_hid, &mut orientation, &mut keys);
                            if !matches!(tokio::time::timeout(Duration::from_millis(850), write).await, Ok(Ok(()))) {
                                // Closing this client releases any held key. Never
                                // replay an ambiguous tap or tear down healthy touch.
                                if let Some(owner) = &keyboard_owner { owner.fail(keyboard.token); }
                                call_keys = None;
                            }
                            continue;
                        }
                    }
                    let delivery = async {
                        match (touch.as_mut(), command) {''')
protocol.write_text(text)
