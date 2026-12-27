"""Build Binaries/IdentixiaFaceSDK.xcframework from the SDK release.

    python3 scripts/build_binaries.py [--sdk path/to/identixia-facesdk-<version>] [--zip]

The XCFramework has an iOS device slice, an iOS simulator slice, and a macOS arm64 slice. Models are
not inside it: apps bundle them from the model folder named in their config.yaml. With --zip, the
script also writes the zip and checksum that a GitHub release uses for a remote binary target.
"""
import argparse
import hashlib
import os
import plistlib
import shutil
import subprocess
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
VERSION = (HERE / "VERSION").read_text().strip()
_SDK_ROOT = HERE.parents[2] / "5_release" / "sdk"
DEFAULT_SDK = _SDK_ROOT / f"identixia-facesdk-{VERSION}"
if not DEFAULT_SDK.is_dir():
    _found = sorted(path for path in _SDK_ROOT.glob("identixia-facesdk-*") if path.is_dir())
    if len(_found) == 1:
        DEFAULT_SDK = _found[0]
NAME = "IdentixiaFaceSDK"
# iOS refuses to install a framework whose signing identifier differs from its CFBundleIdentifier.
IDENTIFIER = "com.identixia.FaceSDK"


def run(*args, cwd=None):
    subprocess.run([str(a) for a in args], check=True, cwd=cwd)


def ios_slice(sdk: Path, identifier: str, work: Path) -> Path:
    source = sdk / "lib/ios" / f"{NAME}.xcframework" / identifier / f"{NAME}.framework"
    target = work / identifier / f"{NAME}.framework"
    target.parent.mkdir(parents=True)
    shutil.copytree(source, target, symlinks=True)
    shutil.rmtree(target / "identixia", ignore_errors=True)
    shutil.rmtree(target / "_CodeSignature", ignore_errors=True)
    run("codesign", "--force", "--sign", "-", "--timestamp=none", "--identifier", IDENTIFIER, target)
    return target


def macos_slice(sdk: Path, work: Path) -> Path:
    mobile = HERE.parents[1] / "suite" / "mobile-desktop" / "lib" / "macos-arm64" / "libidentixia_face.dylib"
    libs = mobile.parent if mobile.is_file() else sdk / "lib/macos-arm64"
    framework = work / "macos-arm64" / f"{NAME}.framework"
    version = framework / "Versions/A"
    (version / "Headers").mkdir(parents=True)
    (version / "Modules").mkdir()
    (version / "Resources").mkdir()
    binary = version / NAME
    shutil.copy2(libs / "libidentixia_face.dylib", binary)
    runtime = libs / "libonnxruntime.1.dylib"
    if runtime.is_file():
        shutil.copy2(runtime, version / "libonnxruntime.1.dylib")
    run("install_name_tool", "-id", f"@rpath/{NAME}.framework/Versions/A/{NAME}", binary)
    shutil.copy2(sdk / "include/identixia_face.h", version / "Headers/identixia_face.h")
    (version / "Modules/module.modulemap").write_text(
        f'framework module {NAME} {{ umbrella header "identixia_face.h" export * module * {{ export * }} }}\n')
    with open(version / "Resources/Info.plist", "wb") as handle:
        plistlib.dump({
            "CFBundleIdentifier": IDENTIFIER, "CFBundleName": NAME, "CFBundleExecutable": NAME,
            "CFBundlePackageType": "FMWK", "CFBundleShortVersionString": VERSION, "CFBundleVersion": VERSION,
            "CFBundleSupportedPlatforms": ["MacOSX"], "LSMinimumSystemVersion": "11.0",
        }, handle)
    os.symlink("A", framework / "Versions/Current")
    for link in (NAME, "Headers", "Modules", "Resources"):
        os.symlink(f"Versions/Current/{link}", framework / link)
    if (version / "libonnxruntime.1.dylib").is_file():
        run("codesign", "--force", "--sign", "-", "--timestamp=none", version / "libonnxruntime.1.dylib")
    run("codesign", "--force", "--sign", "-", "--timestamp=none", "--identifier", IDENTIFIER, framework)
    return framework


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--sdk", type=Path, default=DEFAULT_SDK)
    parser.add_argument("--zip", action="store_true")
    args = parser.parse_args()
    output = HERE / "Binaries" / f"{NAME}.xcframework"
    with tempfile.TemporaryDirectory() as temp:
        work = Path(temp)
        slices = [ios_slice(args.sdk, "ios-arm64", work), ios_slice(args.sdk, "ios-arm64_x86_64-simulator", work), macos_slice(args.sdk, work)]
        shutil.rmtree(output, ignore_errors=True)
        output.parent.mkdir(exist_ok=True)
        command = ["xcodebuild", "-create-xcframework"]
        for framework in slices:
            command += ["-framework", framework]
        run(*command, "-output", output)
    print(f"wrote {output.relative_to(HERE)}")
    if args.zip:
        archive = HERE / "dist" / f"{NAME}-{VERSION}.xcframework.zip"
        archive.parent.mkdir(exist_ok=True)
        archive.unlink(missing_ok=True)
        run("ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", output, archive)
        checksum = hashlib.sha256(archive.read_bytes()).hexdigest()
        (archive.parent / f"{NAME}-{VERSION}.checksum").write_text(checksum + "\n")
        print(f"wrote {archive.relative_to(HERE)} sha256 {checksum}")


if __name__ == "__main__":
    main()
