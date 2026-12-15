"""Pinned onedir packaging. No account data is included; build log/manifest retained."""
import argparse
import ast
import hashlib
import importlib.metadata as metadata
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys


CALL_SHELL = Path('maxclient/ui/calls_web')
CALL_FILES = {'index.html', 'main.mjs', 'session.mjs'}
HOST_FILES = {'MAXIM.CallHost.exe', 'WebView2Loader.dll', 'Microsoft.Web.WebView2.Core.dll'}
PRIVATE_FILES = {'session.json', 'settings.json', 'device_id.txt', 'device_profile.json',
                 'max_auth_token.txt', 'max_login_token.txt', '.env', 'cache.db-wal', 'cache.db-shm'}


def sha(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def check_call_shell(root):
    folder = root / CALL_SHELL
    if (not folder.is_dir() or folder.resolve() != folder
            or {p.name for p in folder.iterdir()} != CALL_FILES
            or any(not p.is_file() or p.is_symlink() for p in folder.iterdir())):
        raise SystemExit('Expected only the three MAXIM call shell resources')
    return {name: sha(folder / name) for name in sorted(CALL_FILES)}


def check_call_host(folder):
    if (not folder.is_dir() or folder.resolve() != folder
            or {p.name for p in folder.iterdir()} != HOST_FILES
            or any(not p.is_file() or p.is_symlink() for p in folder.iterdir())):
        raise SystemExit('Expected only the MAXIM call host and its two WebView2 SDK libraries')
    return {name: sha(folder / name) for name in sorted(HOST_FILES)}


def check_bundle(bundle, expected_shell, expected_host):
    internal = bundle / '_internal'
    if check_call_shell(internal) != expected_shell:
        raise SystemExit('Bundled call shell differs from source')
    if check_call_host(internal / 'call_host') != expected_host:
        raise SystemExit('Bundled call host differs from build')
    for notice in ('LICENSE.txt', 'NOTICE.txt'):
        if not (bundle / 'third_party_licenses/WebView2' / notice).is_file():
            raise SystemExit(f'Missing WebView2 notice: {notice}')
    qt = internal / 'PySide6'
    required = ('QtMultimedia.pyd', 'QtMultimediaWidgets.pyd', 'Qt6Multimedia.dll',
                'Qt6MultimediaWidgets.dll', 'plugins/multimedia/ffmpegmediaplugin.dll',
                'plugins/multimedia/windowsmediaplugin.dll', 'plugins/platforms/qwindows.dll')
    for name in required:
        if not (qt / name).is_file():
            raise SystemExit(f'Missing Qt runtime file: {name}')
    for path in bundle.rglob('*'):
        rel = path.relative_to(bundle)
        name = path.name.lower()
        if (internal in path.parents and
                (name.startswith(('qtwebengine', 'qt6webengine', 'qtwebchannel', 'qt6webchannel',
                                  'qtqml', 'qt6qml', 'qtquick', 'qt6quick', 'qt6virtualkeyboard'))
                 or name in {'msedgewebview2.exe', 'qml'})):
            raise SystemExit(f'Unexpected web or QML runtime in MAXIM build: {rel}')
        if (name in PRIVATE_FILES or name in {'vendor', '.local', 'direct_web'}
                or path.stem.lower() in {'miniapp_window', 'dark_call_signal'}
                or path.suffix.lower() in {'.db', '.sqlite', '.sqlite3', '.js', '.cjs'}
                or (path.suffix.lower() == '.mjs' and path.parent != internal / CALL_SHELL)):
            raise SystemExit(f'Unexpected file in portable build: {rel}')


def source_manifest(source):
    result = {}
    for p in source.rglob('*'):
        rel = p.relative_to(source)
        if set(rel.parts) & {'.git', '.venv', '__pycache__', '.test-tmp', 'artifacts'}:
            continue
        if (p.name.lower() in PRIVATE_FILES | {'.local', 'vendor', 'direct_web', 'dark_call_signal.py'}
                or p.suffix.lower() in {'.db', '.sqlite', '.sqlite3'}):
            raise SystemExit('Use a clean public source tree without profiles, SDK or experimental calls')
        if p.is_file() and p.suffix != '.pyc':
            result[rel.as_posix()] = sha(p)
    return result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--source', type=Path, required=True)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--seven-zip', type=Path, help='Optional path to 7z.exe for optimized ZIP and 7z')
    args = parser.parse_args()
    source, out = args.source.resolve(), args.out.resolve()
    module = ast.parse((source / 'maxclient' / '__init__.py').read_text(encoding='utf-8'))
    version, = [ast.literal_eval(node.value) for node in module.body
                if isinstance(node, ast.Assign) and any(isinstance(t, ast.Name) and t.id == '__version__'
                                                       for t in node.targets)]
    if not version or any(c not in '0123456789abcdefghijklmnopqrstuvwxyz.-' for c in version):
        raise SystemExit('Invalid MAXIM version')
    tools = Path(__file__).resolve().parent
    if sys.platform != 'win32' or sys.version_info[:2] != (3, 11):
        raise SystemExit('Build requires Windows CPython 3.11')
    versions = {}
    for line in (tools / 'requirements-build.lock').read_text().splitlines():
        if not line or line.startswith('#'):
            continue
        name, expected = line.split('==')
        actual = metadata.version(name)
        if actual != expected:
            raise SystemExit(f'Pinned dependency mismatch: {name}')
        versions[name] = actual
    call_shell = check_call_shell(source)
    allowed_assets = {'message.wav', *(f'pattern_{n}.svg' for n in
        ('space', 'feb23', 'mar8', 'nature', 'neon', 'moscow', 'lebedev'))}
    if {p.name for p in (source / 'maxclient/assets').iterdir()} != allowed_assets:
        raise SystemExit('Unexpected public asset')
    out.mkdir(parents=True, exist_ok=False)
    source_hashes = source_manifest(source)
    from build_call_host import build_host
    host_dir = build_host(out)
    host_hashes = check_call_host(host_dir)
    env = os.environ.copy()
    env.pop('MAXIM_CALLS_VENDOR_DIR', None)
    env['MAXIM_PUBLIC_SOURCE'] = str(source)
    env['MAXIM_CALL_HOST'] = str(host_dir)
    env['PYINSTALLER_CONFIG_DIR'] = str(out / 'pyinstaller-cache')
    env['PYTHONDONTWRITEBYTECODE'] = '1'
    # Do not resolve Qt's Windows ICU dependency against unrelated native tools
    # on the developer PATH (e.g. a Poppler ICU with version-suffixed exports).
    windows = Path(env.get('SystemRoot', 'C:/Windows'))
    env['PATH'] = os.pathsep.join(map(str, (Path(sys.base_prefix),
        Path(sys.base_prefix) / 'Scripts', windows / 'System32', windows)))
    with (out / 'build.log').open('w', encoding='utf-8') as log:
        result = subprocess.run([sys.executable, '-m', 'PyInstaller', '--noconfirm', '--clean',
            '--distpath', str(out / 'dist'), '--workpath', str(out / 'work'), str(tools / 'MAXIM.spec')],
            cwd=source, env=env, stdout=log, stderr=subprocess.STDOUT, timeout=1200)
    if result.returncode:
        raise SystemExit(f'Build failed; see {out / "build.log"}')
    bundle = out / 'dist/MAXIM'
    if (source / 'third_party_licenses').is_dir():
        shutil.copytree(source / 'third_party_licenses', bundle / 'third_party_licenses')
    for name in ('README.md', 'ROADMAP.md', 'THIRD_PARTY_NOTICES.md', 'Qt_NOTICES.md',
                 'BUILDING.md', 'PUBLIC_RELEASE.md', 'RELEASE_NOTES.md', 'LICENSE'):
        if (source / name).is_file():
            shutil.copyfile(source / name, bundle / name)
    # The portable README uses the same relative image paths as the repository.
    for resource in ('maxclient/resources/maxim_icon.png', 'docs/screenshots/chat.png',
                     'docs/screenshots/dark-message.png', 'docs/screenshots/dark-message-qr.png',
                     'docs/screenshots/chat-menu.png', 'docs/screenshots/appearance.png'):
        dest = bundle / resource
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source / resource, dest)
    check_bundle(bundle, call_shell, host_hashes)
    smoke = out / 'smoke'
    smoke.mkdir()
    for key in ('APPDATA', 'LOCALAPPDATA', 'TEMP', 'TMP', 'MAX_DESKTOP_DATA_DIR'):
        path = smoke / key.lower()
        path.mkdir()
        env[key] = str(path)
    env['QT_QPA_PLATFORM'] = 'offscreen'
    env['MAXDESKTOP_SELFTEST_LOG'] = str(smoke / 'selftest.log')
    with (smoke / 'process.log').open('w', encoding='utf-8') as log:
        run = subprocess.run([str(bundle / 'MAXIM.exe'), '--selftest'], cwd=smoke,
            env=env, stdout=log, stderr=subprocess.STDOUT, timeout=60)
    report = (smoke / 'selftest.log').read_text(encoding='utf-8') if (smoke / 'selftest.log').exists() else ''
    if (run.returncode != 0 or 'SELFTEST OK' not in report
            or 'Dark Message v1 file=ok' not in report
            or 'Dark Message chat + lock + unlock=ok' not in report
            or 'Dark Message chat QR + scanner=ok' not in report
            or 'websocket-client + offline QR=ok' not in report or 'QMediaPlayer=ok' not in report):
        raise SystemExit('Frozen offline smoke failed; evidence retained')
    after = source_manifest(source)
    if source_hashes != after:
        raise SystemExit('Source changed during build')
    stem = out / f'MAXIM-{version}-windows-x64'
    archive = Path(f'{stem}.zip')
    if args.seven_zip:
        seven = str(args.seven_zip.resolve(strict=True))
        compact = Path(f'{stem}.7z')
        for target, options in ((archive, ['-tzip', '-mm=Deflate', '-mmt=4']),
                                (compact, ['-t7z', '-md=64m', '-mmt=2', '-ms=on'])):
            subprocess.run([seven, 'a', '-mx=9', '-bso0', '-bsp0', *options, str(target), bundle.name],
                           cwd=bundle.parent, check=True)
            subprocess.run([seven, 't', '-bso0', '-bsp0', str(target)], cwd=bundle.parent, check=True)
    else:
        shutil.make_archive(str(stem), 'zip', bundle.parent, bundle.name)
    receipt = {'version': version, 'python': sys.version, 'dependencies': versions,
        'sourceManifest': source_hashes, 'sourceUnchanged': True, 'selftestPassed': True,
        'selftestScope': 'isolated empty data; login UI, WebSocket import, offline QR, QtMultimedia, Dark Message file, chat, lock and unlock',
        'realLoginTested': False, 'networkGuard': 'Python audit hook; no native-network verification claim',
        'binarySigned': False, 'licenseReviewRequired': True, 'byteReproducibilityClaimed': False,
        'webEngineBundled': False, 'webChannelBundled': False, 'miniappsAvailableInExecutable': False,
        'callHostSha256': host_hashes, 'webView2RuntimeRequiredForCalls': True,
        'webView2RuntimeBundled': False, 'qmlBundled': False,
        'callShellSha256': call_shell, 'callSdkBundled': False, 'callSdkRequiredExternally': True,
        'realCallTestedByBuild': False,
        'optionalCryptoExcluded': ['OpenSSL'],
        'optionalDotNetExcluded': ['clr', 'pythonnet', 'clr_loader'],
        'exeSha256': sha(bundle / 'MAXIM.exe'), 'zipSha256': sha(archive), 'zipBytes': archive.stat().st_size,
        'buildLogSha256': sha(out / 'build.log'), 'selftestLogSha256': sha(smoke / 'selftest.log')}
    if args.seven_zip:
        receipt.update(sevenZipSha256=sha(compact), sevenZipBytes=compact.stat().st_size)
    (out / 'build_receipt.json').write_text(json.dumps(receipt, indent=2), encoding='utf-8')
    print(json.dumps({'archive': str(archive), 'zipSha256': receipt['zipSha256'], 'selftestPassed': True}))


if __name__ == '__main__':
    main()
