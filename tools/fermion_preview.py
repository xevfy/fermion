#!/usr/bin/env python3
"""Build and run the Fermion settings screens without compiling the Telegram app."""
import argparse
import filecmp
import hashlib
import json
import platform
import plistlib
import subprocess
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / "build-input/fermion-preview"
APP = CACHE / "FermionPreview.app"
BUNDLE_ID = "local.fermion.settings.preview"


def output(*args):
    return subprocess.check_output(args, text=True).strip()


def build():
    sdk = output("xcrun", "--sdk", "iphonesimulator", "--show-sdk-path")
    target = f"{platform.machine()}-apple-ios15.0-simulator"
    compiler = ["xcrun", "--sdk", "iphonesimulator", "swiftc", "-target", target, "-sdk", sdk, "-I", CACHE, "-whole-module-optimization", "-Onone"]
    signature = hashlib.sha256(Path(__file__).read_bytes())
    signature.update(output("xcrun", "swift", "--version").encode())
    signature.update(str(compiler).encode())
    APP.mkdir(parents=True, exist_ok=True)

    def step(name, sources, outputs, arguments, finish=None):
        # Each step depends on the earlier steps. A change to the menu only relinks the preview.
        for path in sources:
            signature.update(str(path).encode())
            signature.update(path.read_bytes())
        stamp = CACHE / (name + ".stamp")
        if all(path.is_file() for path in outputs) and stamp.exists() and stamp.read_text() == signature.hexdigest():
            print(f"{name}: cached")
            return
        started = time.monotonic()
        stamp.unlink(missing_ok=True)
        subprocess.run(compiler + arguments + sources, check=True)
        if finish:
            finish()
        stamp.write_text(signature.hexdigest())
        print(f"{name}: {time.monotonic() - started:.1f}s")

    def library(name, sources):
        module = CACHE / (name + ".swiftmodule")
        archive = CACHE / ("lib" + name + ".a")
        step(name, sources, [module, archive], [
            "-emit-library", "-static", "-emit-module", "-module-name", name,
            "-emit-module-path", module, "-o", archive
        ])

    library("SwiftSignalKit", sorted((ROOT / "submodules/SSignalKit/SwiftSignalKit/Source").rglob("*.swift")))
    library("TelegramCore", [ROOT / "submodules/TelegramCore/Sources/FermionSettings.swift"])

    def sign():
        info = {
            "CFBundleExecutable": "FermionPreview", "CFBundleIdentifier": BUNDLE_ID,
            "CFBundleName": "Fermion Preview", "CFBundlePackageType": "APPL",
            "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0",
            "LSRequiresIPhoneOS": True, "MinimumOSVersion": "15.0",
            "UILaunchScreen": {}, "UIDeviceFamily": [1, 2]
        }
        (APP / "Info.plist").write_bytes(plistlib.dumps(info))
        subprocess.run(["codesign", "--force", "--sign", "-", APP], check=True)

    settings = ROOT / "submodules/SettingsUI/Sources"
    step("FermionPreview", [
        settings / "FermionEmblemView.swift", settings / "FermionArtwork.swift", settings / "FermionMenuView.swift",
        settings / "FermionMenuCatalog.swift", settings / "FermionMenuPreview.swift",
        ROOT / "tools/fermion-preview/Preview.swift"
    ], [APP / "FermionPreview", APP / "Info.plist", APP / "_CodeSignature/CodeResources"], [
        "-parse-as-library", "-D", "FERMION_QUICK_PREVIEW", "-L", CACHE, "-lTelegramCore", "-lSwiftSignalKit", "-o", APP / "FermionPreview"
    ], sign)


def install_if_needed(udid):
    lookup = subprocess.run(
        ["xcrun", "simctl", "get_app_container", udid, BUNDLE_ID, "app"],
        capture_output=True, text=True
    )
    if lookup.returncode == 0:
        installed = Path(lookup.stdout.strip())
        files = ("FermionPreview", "Info.plist", "_CodeSignature/CodeResources")
        if all((installed / name).is_file() and filecmp.cmp(APP / name, installed / name, shallow=False)
               for name in files):
            print("Simulator: already installed")
            return
    subprocess.run(["xcrun", "simctl", "install", udid, APP], check=True)


def launch(args):
    sim = ["xcrun", "simctl"]
    devices = json.loads(output(*sim, "list", "devices", "available", "-j"))["devices"]
    phones = [d for runtime, group in devices.items() if ".iOS-" in runtime
              for d in group if d["name"].startswith("iPhone") or d["udid"] == args.device]
    if args.device:
        phones = [d for d in phones if args.device in (d["name"], d["udid"])]
    if not phones:
        raise SystemExit("No matching iOS Simulator. Pass --device with an available iPhone name or UDID.")
    phone = max(phones, key=lambda d: (d["state"] == "Booted", d["name"] == "iPhone 17"))
    udid = phone["udid"]
    if phone["state"] != "Booted":
        subprocess.run(sim + ["bootstatus", udid, "-b"], check=True)
    install_if_needed(udid)
    flags = ["--" + flag for flag in ("dark", "english") if getattr(args, flag)]
    if args.page != "main":
        flags.append("--" + args.page)
    subprocess.run(sim + ["launch", "--terminate-running-process", udid, BUNDLE_ID] + flags, check=True)
    subprocess.run(["open", "-a", "Simulator", "--args", "-CurrentDeviceUDID", udid], check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", help="Simulator name or UDID (defaults to a booted iPhone)")
    parser.add_argument("--page", choices=["main", "privacy", "history", "connection", "search", "appearance", "navigation", "chats", "message-menu", "media", "tools", "screenshots", "integrations", "ghost", "about"], default="main")
    parser.add_argument("--dark", action="store_true")
    parser.add_argument("--english", action="store_true")
    parser.add_argument("--build-only", action="store_true", help="Compile without launching or installing")
    options = parser.parse_args()
    start = time.monotonic()
    build()
    print(f"Preview build: {time.monotonic() - start:.2f}s", flush=True)
    if not options.build_only:
        launch(options)
