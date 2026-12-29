#!/usr/bin/env python3
"""Package a Fermion device build without app extensions. Re-sign before installing."""

import argparse
import copy
import os
import plistlib
import shutil
import tempfile
import zipfile
from pathlib import Path


def package(source: Path, destination: Path, build_number: str) -> None:
    if destination.exists() or destination.resolve() == source.resolve():
        raise FileExistsError(f"Choose a new output file. Already exists: {destination}")
    if destination.suffix != ".ipa":
        raise ValueError("The destination must be an .ipa file")
    app = "Payload/Telegram.app/"
    with zipfile.ZipFile(source) as ipa:
        info = plistlib.loads(ipa.read(app + "Info.plist"))
        if info.get("CFBundleDisplayName") != "Fermion" or "iPhoneOS" not in info.get("CFBundleSupportedPlatforms", []):
            raise ValueError("Expected a Fermion iPhoneOS build")
        if info.get("CFBundleVersion") != build_number:
            raise ValueError(f"Expected build {build_number}, found {info.get('CFBundleVersion')}")
        ipa.getinfo(app + info["CFBundleExecutable"])
        destination.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=destination.parent) as tmp:
            archive = Path(tmp) / destination.name
            with zipfile.ZipFile(archive, "w") as out:
                for entry in ipa.infolist():
                    if entry.filename.startswith(app + "PlugIns/"):
                        continue
                    with ipa.open(entry) as src, out.open(copy.copy(entry), "w") as dst:
                        shutil.copyfileobj(src, dst, length=1024 * 1024)
            with zipfile.ZipFile(archive) as check:
                if check.testzip() is not None or any(".appex/" in name for name in check.namelist()):
                    raise ValueError("Invalid archive or remaining embedded app extension")
            os.link(archive, destination)
    print(f"Fermion build {build_number} ready for re-signing at {destination}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, default=Path("bazel-bin/Telegram/Telegram.ipa"))
    parser.add_argument("--build-number", required=True)
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    package(args.source, args.destination, args.build_number)
