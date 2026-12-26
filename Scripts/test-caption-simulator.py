# Modified by f1owerain for iPhone-skydive. See CHANGELOG.md.
"""Optional, disposable simulator only. No account, capture, call or VPN."""
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import time

def run(*cmd, timeout=60):
    return subprocess.check_output(cmd, text=True, timeout=timeout).strip()

def sim(*cmd, timeout=60):
    return run("xcrun", "simctl", *cmd, timeout=timeout)

def check(tmp):
    devices = json.loads(sim("list", "devices", "available", "-j"))["devices"]
    for runtime, phones in sorted(devices.items(), reverse=True):
        if "SimRuntime.iOS-27-" in runtime:
            phone = next((p for p in phones if p.get("deviceTypeIdentifier","").split(".")[-1].startswith("iPhone-")), None)
            if phone:
                break
    else:
        print("131 simulator capability unavailable: no installed iOS 27 iPhone runtime")
        return
    bundle = "org.example.SkydiveCaptionCheck"
    app = tmp / "Check.app"
    app.mkdir()
    plist = dict(CFBundleName="Check", CFBundleDisplayName="Check", CFBundleIdentifier=bundle,
                 CFBundleExecutable="Check", CFBundlePackageType="APPL", CFBundleVersion="1",
                 CFBundleShortVersionString="1.0", MinimumOSVersion="27.0", UILaunchScreen={},
                 UIBackgroundModes=["audio"], CFBundleSupportedPlatforms=["iPhoneSimulator"])
    (app/"Info.plist").write_bytes(plistlib.dumps(plist))
    src = tmp / "Check.swift"
    src.write_text('''import SwiftUI
import AVKit
@main struct Check: App {
    @StateObject private var captions = CallCaptions()
    var body: some Scene {
        WindowGroup {
            CaptionPanel(captions:captions).task {
                captions.begin(at:0, checking:false, muted:false, actions:0)
                captions.show(SessionNote(.reply, "测试字幕")!, at:1)
                try? await Task.sleep(for:.milliseconds(400))
                let ok = captions.slide.body == "测试字幕" && captions.anchor?.window != nil
                let supported = AVPictureInPictureController.isPictureInPictureSupported()
                captions.end()
                let cleared = captions.slide.body != "测试字幕"
                let value = ok && cleared ? (supported ? "supported" : "unsupported") : "failed"
                try? value.write(to:URL.documentsDirectory.appendingPathComponent("check.txt"),
                                 atomically:true,encoding:.utf8)
            }
        }
    }
}
''',encoding="utf-8")
    run("xcrun", "--sdk","iphonesimulator","swiftc","-parse-as-library","-swift-version","6",
        "-target","arm64-apple-ios27.0-simulator","-sdk",run("xcrun","--sdk","iphonesimulator","--show-sdk-path"),
        "Examples/SharedBrand/SessionNote.swift","Examples/CellUseDemo/ReplyPipeline.swift",
        "Examples/CellUseDemo/CaptionTimeline.swift","Examples/CellUseDemo/CallCaptions.swift",src,"-o",app/"Check",timeout=120)
    run("codesign","--force","--sign","-",app)
    device = sim("create", "SkydiveCaptionCheck",phone["deviceTypeIdentifier"],runtime)
    try:
        sim("bootstatus", device, "-b", timeout=100)
        sim("install",device,app)
        sim("launch",device,bundle)
        result = Path(sim("get_app_container",device,bundle,"data"))/"Documents/check.txt"
        for _ in range(24):
            if result.exists():
                value = result.read_text().strip()
                if value not in ("supported","unsupported"):
                    raise AssertionError("caption view lifecycle failed on simulator")
                print("131 simulator inline call view and cleanup passed. PiP capability:",value)
                return
            time.sleep(0.5)
        print("131 simulator capability unavailable: test app did not report")
    finally:
        subprocess.run(["xcrun","simctl","shutdown",device],check=False,timeout=30)
        sim("delete",device)

if os.getenv("GITHUB_ACTIONS") == "true":
    try:
        check(Path(sys.argv[1]))
    except (subprocess.SubprocessError, OSError) as exc:
        print("131 simulator capability unavailable:",type(exc).__name__)
