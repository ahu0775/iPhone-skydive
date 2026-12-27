"""Exercise the real disposable DeviceHub transformations without a device or network."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
src = Path("Rust/DeviceHubFFI/src")
with tempfile.TemporaryDirectory() as name:
    tmp = Path(name)
    (tmp / src).mkdir(parents=True)
    for file in ("protocol.rs", "session.rs"):
        shutil.copyfile(ROOT / ".build/devicehub" / src / file, tmp / src / file)
    subprocess.run(["git", "apply", "--no-index", str(ROOT / "Patches/control-loop.patch")],
                   cwd=tmp, check=True)
    original = (tmp / src / "protocol.rs").read_text(encoding="utf8")
    def phone(protocol):
        return protocol.split("async fn run_png_input_probe(", 1)[1].split("fn nonzero_video_ssrc(", 1)[0]

    assert phone(original).count(".create_keyboard_service(") == 2  # connection and input repair
    subprocess.run([sys.executable, str(ROOT / "Scripts/enable-quick-launch.py")], cwd=tmp, check=True)
    result = (tmp / src / "protocol.rs").read_text(encoding="utf8")
    loop = phone(result)
    assert ".create_keyboard_service(" not in loop
    assert "let keyboard_service_id = None;" in loop
    assert "(universal_hid, indigo_hid, touch) = new;" in loop
    assert "touch.deliver(" in loop and "release_all_inputs_bounded(" in loop
    assert result.count(".create_keyboard_service(") == 1
    assert "Some(stage(" in result and "Some(id) => self.universal_hid.cancel_keyboard" in result
    assert result.count("keyboard_service_id: Option<u64>") == 5
    assert "phone_key(indigo_hid, intent).await?," in result
    assert result.index("phone_key(indigo_hid, intent).await?,") < result.index("key.released();")
    assert (tmp / src / "phone_keys.rs").read_bytes() == (ROOT / "Patches/phone-keys.rs").read_bytes()
    assert 'let observationMode = "pngWithTapInput"' in (ROOT / "Examples/CellUseDemo/ProbeModel.swift").read_text(encoding="utf8")
    for name in ("keyboard-lease", "call-keyboard"):
        assert (tmp / src / (name.replace("-", "_") + ".rs")).read_bytes() == (ROOT / "Patches" / (name + ".rs")).read_bytes()
    assert "call_keyboard::Owner::attach()" in loop and "open_keys(None)" in loop
    assert "opening.set(open_keys(keyboard_owner.as_ref().and_then(|o| o.request())))" in loop
    assert "if !keyboard.active() { continue; }" in loop and "Some(keyboard.service)" in loop
    assert loop.index("if !k.current()") < loop.index("if !keyboard.active()") < loop.index("Some(keyboard.service)")
    separate = (tmp / src / "call_keyboard.rs").read_text()
    assert separate.count(".create_keyboard_service(") == 1
    assert separate.index("let Some(token)") < separate.index("::connect_rsd") < separate.index(".create_keyboard_service(")
    assert "tokio::spawn" not in separate and "tokio::time::timeout" in separate
    subprocess.run(["git", "apply", "--no-index", str(ROOT / "Patches/cellular-restart.patch")],
                   cwd=tmp, check=True)
    # Production appends phone-ddi.rs *at EOF*. A patch can pass the PNG and
    # park steps yet break this final hunk. Exercise the real follow-on
    # protocol/manifest/header transformations and the dedicated device path.
    ffi = src.parent
    for rel in (ffi / "Cargo.toml", ffi / "include/device_hub_ffi.h", Path("Vendor/idevice/idevice/src/sni.rs")):
        (tmp / rel).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT / ".build/devicehub" / rel, tmp / rel)
    subprocess.run(["git", "apply", "--no-index", "--include=Rust/DeviceHubFFI/src/protocol.rs",
                    "--include=Rust/DeviceHubFFI/Cargo.toml","--include=Rust/DeviceHubFFI/include/device_hub_ffi.h",
                    str(ROOT / "Patches/idevice-cryptex.patch")], cwd=tmp, check=True)
    subprocess.run([sys.executable, str(ROOT / "Scripts/enable-device-trust.py")], cwd=tmp, check=True)
    final = (tmp / src / "protocol.rs").read_text(encoding="utf8")
    assert final.rstrip().endswith('include!("phone-ddi.rs");')
    assert final.count('mod call_keyboard;') == final.count('mod keyboard_lease;') == 1
    assert 'device_trust::checked()' in final and 'phone_ddi::prepare(' in final
    assert 'call_keyboard::Owner::attach()' in phone(final)
    print("Phone input: zero registrations at startup/repair, separate lease, park, developer image and device trust compatible")
    if sys.platform == "darwin":
        main = tmp / "tests.rs"
        main.write_text('#[path="Rust/DeviceHubFFI/src/phone_keys.rs"] mod phone_keys;\n'
                        '#[path="Rust/DeviceHubFFI/src/keyboard_lease.rs"] mod keyboard_lease;\n'
                        '#[path="Rust/DeviceHubFFI/src/key_completion.rs"] mod completion;\n',
                        encoding="utf8")
        binary = tmp / "test-phone-keys"
        subprocess.run(["rustc", "--edition=2024", "--test", str(main), "-o", str(binary)],
                       cwd=tmp, check=True)
        subprocess.run([str(binary)], cwd=tmp, check=True)
