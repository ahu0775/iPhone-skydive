# Modified by f1owerain for iPhone-skydive. See CHANGELOG.md.
"""Optional, disposable simulator only. No account, capture, call or VPN."""
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import time
import uuid

standalone = os.getenv("SKYDIVE_CAPTION_PROBE") == "1"

def run(*cmd, timeout=60):
    if standalone:
        print("Simulator check:", *cmd[:3], flush=True)
    # A child of a long-lived simulator service can inherit stdout. Wait for
    # simctl itself, not EOF on a pipe still owned by the simulated device.
    with tempfile.TemporaryFile(mode="w+b") as output:
        subprocess.run(cmd, stdout=output, timeout=timeout, check=True)
        output.seek(0)
        return output.read().decode("utf-8").strip()

def sim(*cmd, timeout=60):
    return run("xcrun", "simctl", *cmd, timeout=timeout)

def receipt_path(data, name):
    # Only the disposable simulator we just created. Avoid queueing another
    # simctl process behind a busy installd. Never inspect unrelated files.
    found = list((data/"Containers/Data/Application").glob("*/Documents/" + name))
    if not found:
        return None
    if len(found) != 1 or not found[0].resolve().is_relative_to(data.resolve()):
        raise AssertionError("ambiguous simulator receipt")
    return found[0]

def check(tmp):
    devices = json.loads(sim("list", "devices", "available", "-j"))["devices"]
    for runtime, phones in sorted(devices.items(), reverse=True):
        if "SimRuntime.iOS-27-" in runtime:
            phone = next((p for p in phones if p.get("deviceTypeIdentifier","").split(".")[-1].startswith("iPhone-")), None)
            if phone:
                break
    else:
        if standalone:
            raise AssertionError("no installed iOS 27 iPhone runtime")
        print("134 simulator capability unavailable: no installed iOS 27 iPhone runtime")
        return
    bundle = "org.example.SkydiveCaptionCheck"
    receipt = "SkydiveCaption-" + uuid.uuid4().hex + ".txt"
    app = tmp / "Check.app"
    app.mkdir()
    plist = dict(CFBundleName="Check", CFBundleDisplayName="Check", CFBundleIdentifier=bundle,
                 CFBundleExecutable="Check", CFBundlePackageType="APPL", CFBundleVersion="1",
                 CFBundleShortVersionString="1.0", MinimumOSVersion="27.0", UILaunchScreen={},
                 UIApplicationSceneManifest={"UIApplicationSupportsMultipleScenes":False,
                                             "UISceneConfigurations":{}},
                 UIDeviceFamily=[1], LSRequiresIPhoneOS=True,
                 UIBackgroundModes=["audio"], CFBundleSupportedPlatforms=["iPhoneSimulator"])
    (app/"Info.plist").write_bytes(plistlib.dumps(plist))
    src = tmp / "Check.swift"
    src.write_text('''import SwiftUI
import AVKit
@main struct Check: App {
    @StateObject private var captions = CallCaptions()
    var body: some Scene {
        WindowGroup {
            ScrollView { Color.clear.frame(height:2000) }
            .safeAreaInset(edge:.top,spacing:0) { CaptionPanel(captions:captions) }
            .task {
                let receipt = URL.documentsDirectory.appendingPathComponent("RECEIPT")
                try? "launched".write(to:receipt,atomically:true,encoding:.utf8)
                let start = ProcessInfo.processInfo.systemUptime
                captions.begin(at:start, checking:false, muted:false, actions:0)
                captions.show(SessionNote(.reply, "测试字幕")!, at:start)
                for _ in 0..<300 {
                    try? await Task.sleep(for:.milliseconds(100))
                    if captions.sourceIsVisible { break }
                }
                let visible = captions.sourceIsVisible
                let ok = captions.slide.body == "测试字幕" && visible
                let supported = AVPictureInPictureController.isPictureInPictureSupported()
                let snapshot = captions.slide.body
                captions.status(muted:true, actions:2)
                let updated = captions.actions == 2 && captions.muted && captions.slide.body == snapshot
                var lifecycle = true
                if supported && visible {
                    captions.start(automatic:true)
                    for _ in 0..<40 {
                        if captions.phase != .waiting { break }
                        try? await Task.sleep(for:.milliseconds(100))
                    }
                    lifecycle = captions.phase == .armed && !captions.holdsNavigation
                    captions.dismiss()
                    lifecycle = lifecycle && captions.phase == .idle
                }
                captions.end()
                let cleared = captions.slide.body != "测试字幕" && captions.phase == .idle && lifecycle
                let typing = await SimulatorTyping.run()
                let value = typing != "passed" ? "typing-" + typing : !visible ? "source-invisible" : !ok ? "caption" : !updated ? "update" :
                    !lifecycle ? "lifecycle" : !cleared ? "cleanup" : supported ? "supported" : "unsupported"
                try? value.write(to:receipt,atomically:true,encoding:.utf8)
            }
        }
    }
}
'''.replace("RECEIPT",receipt),encoding="utf-8")
    run("xcrun", "--sdk","iphonesimulator","swiftc","-parse-as-library","-swift-version","6",
        "-target","arm64-apple-ios27.0-simulator","-sdk",run("xcrun","--sdk","iphonesimulator","--show-sdk-path"),
        "Examples/SharedBrand/SessionNote.swift","Examples/CellUseDemo/ReplyPipeline.swift",
        "Examples/CellUseDemo/CaptionTimeline.swift","Examples/CellUseDemo/CallCaptions.swift","Examples/CellUseDemo/TypingObservation.swift",
        "Tests/Typing/SimulatorTyping.swift",src,"-o",app/"Check",timeout=120)
    run("codesign","--force","--sign","-",app)
    device = sim("create", "SkydiveCaptionCheck",phone["deviceTypeIdentifier"],runtime)
    try:
        records = json.loads(sim("list", "devices", "-j"))["devices"][runtime]
        data = Path(next(row["dataPath"] for row in records if row["udid"] == device))
        if data.name != "data" or data.parent.name != device:
            raise AssertionError("unexpected disposable simulator data path")
        print("134 simulator: booting disposable iPhone",flush=True)
        # Do not pipe bootstatus through check_output. A launched subprocess can
        # inherit the descriptor and hold it open after the boot command exits.
        subprocess.run(["xcrun","simctl","bootstatus",device,"-b"],
                       stdout=subprocess.DEVNULL, check=True,timeout=420 if standalone else 100)
        print("134 simulator: boot completed",flush=True)
        sim("install",device,app,timeout=310 if standalone else 60)
        # The launch command can wait on SpringBoard long after the app has
        # opened. Judge the fresh container by its atomic application receipt.
        assert receipt_path(data,receipt) is None, "fresh simulator already has a result"
        print("134 simulator: launching probe and waiting for its UI receipt",flush=True)
        client = subprocess.Popen(["xcrun","simctl","launch",device,bundle],stdout=subprocess.DEVNULL)
        try:
            deadline = time.monotonic() + (540 if standalone else 60)
            launched = False
            while time.monotonic() < deadline:
                result = receipt_path(data,receipt)
                if result is not None:
                    value = result.read_text().strip()
                    if value == "launched":
                        if not launched:
                            print("134 simulator: SwiftUI task started",flush=True)
                        launched = True
                    elif value in ("supported","unsupported"):
                        print("134 simulator UIKit paste, subsequent edit, refocus and receipt passed (no hardware HID)",flush=True)
                        print("134 simulator inline call view and cleanup passed. PiP capability:",value,flush=True)
                        return
                    else:
                        raise AssertionError("simulator caption check failed: " + value[:32])
                if client.poll() not in (None, 0):
                    raise subprocess.CalledProcessError(client.returncode,client.args)
                time.sleep(0.5)
        finally:
            if client.poll() is None:
                client.terminate()
                try:
                    client.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    client.kill()
                    client.wait(timeout=10)
        if standalone:
            raise AssertionError("no result from probe app")
        print("134 simulator capability unavailable: test app did not report")
    finally:
        try:
            if standalone:
                print("134 simulator: removing disposable simulator",flush=True)
            subprocess.run(["xcrun","simctl","shutdown",device],check=False,timeout=90 if standalone else 30)
        finally:
            sim("delete",device,timeout=120 if standalone else 60)

if os.getenv("GITHUB_ACTIONS") == "true":
    try:
        check(Path(sys.argv[1]))
    except (subprocess.SubprocessError, OSError) as exc:
        print("134 simulator capability unavailable:",type(exc).__name__,getattr(exc,"cmd",[])[:3])
        if standalone:
            raise
