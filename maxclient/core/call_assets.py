"""Load the call shell and verify optional MAX modules before each new call."""
from functools import lru_cache
import hashlib
import os
from pathlib import Path
import sys

ASSETS = Path(__file__).resolve().parents[1] / 'ui' / 'calls_web'
VENDOR = {'vendor/C5-Rnmn1.js': '45bc3ec27aa249a77bd4e1ea234c85674d5421819d4a80ddbbf48f09a08a3586',
          'vendor/BgEk880G.js': '46bcb172ea802aa9f47ef5632740ff898a301746147848572cd158a41f9ccdb8'}
SHELL = ('index.html', 'main.mjs', 'session.mjs')


def shell_available():
    return all((ASSETS / name).is_file() for name in SHELL)


def sdk_directory():
    folder = os.environ.get('MAXIM_CALLS_VENDOR_DIR') if not getattr(sys, 'frozen', False) else None
    if folder:
        root = Path(folder)
    else:
        override = os.environ.get('MAX_DESKTOP_DATA_DIR')
        local = os.environ.get('LOCALAPPDATA') or Path.home() / '.local' / 'share'
        root = (Path(override) if override else Path(local) / 'MAXIM') / 'calls' / '2.8.13-beta.10'
    if not root.is_absolute() or str(root).startswith(('//', '\\\\')):
        raise ValueError('A local absolute directory is required')
    return root


def asset_path(name):
    if name in SHELL:
        return ASSETS / name
    if name not in VENDOR:
        raise ValueError('Unknown call resource')
    return sdk_directory() / Path(name).name


def read_call_assets():
    data = {}
    for name in (*SHELL, *VENDOR):
        with asset_path(name).open('rb') as f:
            raw = f.read(4 * 1024 * 1024 + 1)
        if not raw or len(raw) > 4 * 1024 * 1024:
            raise ValueError('Invalid call asset')
        if name in VENDOR and hashlib.sha256(raw).hexdigest() != VENDOR[name]:
            raise ValueError('Unexpected call module')
        data[name] = raw
    return data


@lru_cache(maxsize=1)
def _ready(signature):
    read_call_assets()
    return True


def calls_assets_available():
    """Cheap for repeated UI updates. Always reverify bytes on the actual launch."""
    try:
        signature = []
        for name in (*SHELL, *VENDOR):
            p = asset_path(name)
            s = p.stat()
            signature.append((str(p), s.st_size, s.st_mtime_ns))
        return _ready(tuple(signature))
    except (OSError, ValueError):
        return False
