"""Build a local Windows x64 distribution from a Flutter release folder."""
from hashlib import sha256
from pathlib import Path
import argparse
import json
import shutil
import zipfile

RUNTIME = {
    "MAXIM.exe",
    "flutter_windows.dll",
    "sqlite3.dll",
    "libEGL.dll",
    "libGLESv2.dll",
    "libmpv-2.dll",
    "d3dcompiler_47.dll",
    "vk_swiftshader.dll",
    "vulkan-1.dll",
    "WebView2-LICENSE.txt",
    "WebView2-NOTICE.txt",
    "call_host/MAXIM.CallHost.exe",
    "call_host/Microsoft.Web.WebView2.Core.dll",
    "call_host/WebView2Loader.dll",
    "data/app.so",
    "data/icudtl.dat",
}

# The pinned ANGLE archive also ships a debug-only zlib. None of the
# release binaries import it. Review this decision on dependency updates.
UNUSED_DEBUG_ZLIB = "82d5bf175cf882ac9afc1558b416e674606d055966bc09529076b28a498fc0e4"
MPV_SHA256 = "d5f0694b08c124e785d858d00082f3e3b158dd9138bfc48c0382bf1eb443a5fc"
NOTICES = {
    "COPYING.LGPLv2.1", "COPYING.LGPLv3", "COPYING.GPLv3",
    "FFmpeg-LICENSE.md", "mpv-Copyright", "MAX-Desktop-MIT.txt", "MEDIA.md",
}
PLUGINS = {
    "file_selector_windows",
    "flutter_secure_storage_windows",
    "local_auth_windows",
    "media_kit_libs_windows_video",
    "media_kit_video",
    "permission_handler_windows",
    "record_windows",
    "url_launcher_windows",
}
ASSETS = {
    "AssetManifest.bin", "AssetManifest.json", "FontManifest.json",
    "NativeAssetsManifest.json", "NOTICES.Z", "assets/icon/maxim_icon.png",
    "assets/licenses/DIAL_COUNTRIES.txt",
    "assets/calls_web/adapter.js", "assets/calls_web/index.html",
    "assets/calls_web/main.mjs", "assets/calls_web/session.mjs",
    "fonts/MaterialIcons-Regular.otf",
    "packages/cupertino_icons/assets/CupertinoIcons.ttf",
    "packages/media_kit/assets/web/hls1.4.10.js",
    "packages/record_web/assets/js/record.fixwebmduration.js",
    "packages/record_web/assets/js/record.worklet.js",
    "packages/wakelock_plus/assets/no_sleep.js",
    "shaders/ink_sparkle.frag",
}


def validated_payload(source: Path) -> dict[str, Path]:
    """Allowlisted release files and notices shared by ZIP and Store builds."""
    root = Path(__file__).resolve().parents[1]
    source = source.resolve(strict=True)
    required = RUNTIME | {f"{name}_plugin.dll" for name in PLUGINS}
    required |= {"data/flutter_assets/" + name for name in ASSETS}
    all_files = {
        file.relative_to(source).as_posix()
        for file in source.rglob("*") if file.is_file()
    }
    if required - all_files or all_files - required - {"MAXIM.lib", "MAXIM.exp", "zlib.dll"}:
        raise SystemExit("Review the runtime file list before packaging this build.")
    if "zlib.dll" in all_files:
        if sha256((source / "zlib.dll").read_bytes()).hexdigest() != UNUSED_DEBUG_ZLIB:
            raise SystemExit("Review the new ANGLE zlib before packaging.")
    docs = {"README.md": root / "tool/windows-readme.md"}
    docs.update({"licenses/" + n: root / "tool/windows-notices" / n for n in NOTICES})
    if any(f.resolve() != f or not f.is_file() or not f.stat().st_size for f in docs.values()):
        raise SystemExit("Missing or invalid Windows documentation.")
    for name in required:
        file = source / name
        if file.resolve() != file or file.stat().st_size == 0:
            raise SystemExit("Invalid release file: " + name)
        if file.suffix.lower() in {".dll", ".exe", ".so"}:
            data = file.read_bytes()
            if name == "libmpv-2.dll" and sha256(data).hexdigest() != MPV_SHA256:
                raise SystemExit("Update multimedia notices for the new libmpv.")
            if b"zlib.dll" in data.lower() or "zlib.dll".encode("utf-16-le") in data.lower():
                raise SystemExit("Review zlib dependency in " + name)
    manifest = json.loads((source / "data/flutter_assets/AssetManifest.json").read_bytes())
    if not set(manifest).issubset(ASSETS):
        raise SystemExit("Review newly declared assets before packaging.")
    return {name: source / name for name in required} | docs


def bundle(source: Path, number: int) -> None:
    root = Path(__file__).resolve().parents[1]
    target = root / "build" / "distributions" / f"MAXIM-Flutter-Windows-x64-{number}"
    archive = target.with_suffix(".zip")
    if target.exists() or archive.exists():
        raise SystemExit("Output already exists. Choose a new build number.")
    files = validated_payload(source)
    target.mkdir(parents=True)
    for name, file in sorted(files.items()):
        dest = target / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(file, dest)
    with zipfile.ZipFile(archive, "x", zipfile.ZIP_DEFLATED, compresslevel=7) as out:
        for file in sorted(target.rglob("*")):
            if file.is_file():
                out.write(file, file.relative_to(target.parent))
    with zipfile.ZipFile(archive) as check:
        expected = {target.name + "/" + n for n in files}
        if set(check.namelist()) != expected or check.testzip() is not None:
            raise SystemExit("ZIP verification failed")
    digest = sha256(archive.read_bytes()).hexdigest()
    archive.with_suffix(".sha256").write_text(f"{digest}  {archive.name}\n", encoding="ascii")
    print(archive, len(expected), "files,", archive.stat().st_size, "bytes")
    print("SHA256", digest)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("release", type=Path)
    parser.add_argument("--build", type=int, required=True)
    opts = parser.parse_args()
    bundle(opts.release, opts.build)
