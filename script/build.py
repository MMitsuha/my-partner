#!/usr/bin/env python3
import argparse
import fcntl
import json
import os
import platform
import subprocess
import sys
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / ".build"
PROJECT = ROOT / "Partner.xcodeproj"


def generate_project():
    spec = ROOT / "project.yml"
    for name in ("XCODE_DEVELOPMENT_TEAM", "DEVELOPMENT_TEAM", "TEAM"):
        team = os.environ.get(name, "").strip()
        if team:
            break
    with tempfile.TemporaryDirectory(dir=BUILD) as directory:
        if team:
            signing = {
                "DEVELOPMENT_TEAM": team,
                "PARTNER_MAC_CLOUD_CONTAINER": "$(PARTNER_CLOUD_IDENTIFIER)",
                "PARTNER_MAC_ENTITLEMENTS": "Config/Partner-macOS-Cloud.entitlements",
                "CODE_SIGN_STYLE": "Automatic",
                "CODE_SIGN_STYLE[sdk=macosx*]": "Automatic",
                "CODE_SIGN_IDENTITY[sdk=macosx*]": "Apple Development",
            }
            overlay = {"include": [str(spec)], "settings": {"base": signing}}
            spec = Path(directory) / "signing.json"
            spec.write_text(json.dumps(overlay), encoding="utf-8")
        subprocess.run(["xcodegen", "generate", "--spec", spec, "--project-root", ROOT,
                        "--project", ROOT], cwd=ROOT, check=True)


def build(target, configuration):
    if target == "macos":
        destination = f"platform=macOS,arch={platform.machine()}"
        derived_data = BUILD / "mac"
        products = configuration
    else:
        destination = "generic/platform=iOS Simulator"
        derived_data = BUILD / "ios"
        products = f"{configuration}-iphonesimulator"
    subprocess.run(["xcodebuild", "-quiet", "-project", PROJECT, "-scheme", "Partner",
                    "-configuration", configuration, "-destination", destination,
                    "-derivedDataPath", derived_data, "build"], cwd=ROOT, check=True)
    print(derived_data / "Build" / "Products" / products / "Partner.app", flush=True)


def main():
    parser = argparse.ArgumentParser(
        description="从 project.yml 生成 Partner.xcodeproj 并构建应用。",
        epilog="签名 Team 按 XCODE_DEVELOPMENT_TEAM、DEVELOPMENT_TEAM、TEAM 的顺序读取。",
    )
    parser.add_argument("platform", nargs="?", choices=("all", "macos", "ios-simulator"), default="all")
    parser.add_argument("configuration", nargs="?", choices=("Debug", "Release"), default="Debug")
    parser.add_argument("--generate-only", action="store_true", help="仅生成 Xcode 工程")
    args = parser.parse_args()

    BUILD.mkdir(exist_ok=True)
    # Different builds share the generated project, including its signing settings.
    with (BUILD / "partner-build.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        generate_project()
        if not args.generate_only:
            targets = ("macos", "ios-simulator") if args.platform == "all" else (args.platform,)
            for target in targets:
                build(target, args.configuration)


if __name__ == "__main__":
    try:
        main()
    except FileNotFoundError as error:
        sys.exit(f"找不到 {error.filename}。请确认已安装 Xcode 和 XcodeGen。")
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode)
