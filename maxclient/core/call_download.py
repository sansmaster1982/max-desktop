"""Optional, explicit installation of the two pinned public MAX call modules."""
from __future__ import annotations

from contextlib import closing
import hashlib
import http.client
import os
from pathlib import Path
import ssl
import stat
import tempfile
import time

from .call_assets import VENDOR


_LIMIT = 4 * 1024 * 1024
_ERROR = 'Не удалось загрузить, проверить или сохранить модули звонков MAX.'


def _download(name: str, digest: str) -> bytes:
    # Direct connection. No account, cookie jar, .netrc, redirect or proxy handling.
    deadline = time.monotonic() + 30
    connection = http.client.HTTPSConnection('web.max.ru', timeout=10, context=ssl.create_default_context())
    with closing(connection):
        connection.request('GET', '/_app/immutable/chunks/' + name, headers={'Accept-Encoding': 'identity'})
        with connection.getresponse() as response:
            length = response.getheader('Content-Length')
            transfer = response.getheader('Transfer-Encoding', '').strip().lower()
            # Accept identity only, never inflate server-controlled compressed data.
            if (response.status != 200 or response.getheader('Content-Encoding', 'identity').strip().lower() != 'identity'
                    or transfer not in ('', 'chunked') or (transfer and length is not None)
                    or (length is not None and (not length.isdecimal() or not 0 < int(length) <= _LIMIT))):
                raise ValueError
            data = bytearray()
            while True:
                chunk = response.read1(min(65536, _LIMIT + 1 - len(data)))
                if time.monotonic() >= deadline or len(data) + len(chunk) > _LIMIT:
                    raise ValueError
                if not chunk:
                    break
                data.extend(chunk)
    if (not data or (length is not None and len(data) != int(length))
            or hashlib.sha256(data).hexdigest() != digest):
        raise ValueError
    return bytes(data)


def _owned(path: Path) -> bool:
    if os.name != 'nt':
        return path.stat().st_uid == os.geteuid()

    # Windows stat does not expose ownership. Compare the directory owner SID
    # to TokenUser for GetCurrentProcessToken() (pseudo-handle -4 on Windows 10+).
    from ctypes import WinDLL, byref, c_ulong, c_void_p, create_string_buffer
    api = WinDLL('advapi32')
    descriptor, user = create_string_buffer(512), create_string_buffer(512)
    owner, needed = c_void_p(), c_ulong()
    return bool(api.GetFileSecurityW(str(path), 1, descriptor, len(descriptor), byref(needed))
                and api.GetSecurityDescriptorOwner(descriptor, byref(owner), byref(c_ulong()))
                and owner.value
                and api.GetTokenInformation(c_void_p(-4), 1, user, len(user), byref(needed))
                and api.EqualSid(owner, c_void_p.from_buffer(user)))


def _check_directory(path: Path) -> None:
    if (not path.is_absolute() or not path.name or str(path).startswith(('//', '\\\\'))
            or any(part.endswith(('.', ' ')) or ':' in part for part in path.parts[1:])):
        raise ValueError
    for folder in (*reversed(path.parents), path):
        try:
            info = folder.lstat()
        except FileNotFoundError:
            return
        if (not stat.S_ISDIR(info.st_mode)
                or getattr(info, 'st_file_attributes', 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT):
            raise ValueError
    if not _owned(path):
        raise ValueError


def install_call_sdk(destination: Path) -> None:
    """Verify the entire set in memory, then publish each file atomically."""
    try:
        root = Path(destination)
        _check_directory(root)
        modules = {Path(name).name: _download(Path(name).name, digest) for name, digest in VENDOR.items()}
        root.mkdir(mode=0o700, parents=True, exist_ok=True)
        _check_directory(root)
        with tempfile.TemporaryDirectory(prefix='.max-calls-', dir=root) as stage:
            for name, data in modules.items():
                (Path(stage) / name).write_bytes(data)
            for name in modules:
                os.replace(Path(stage) / name, root / name)
    except (OSError, http.client.HTTPException, TypeError, ValueError, OverflowError):
        raise ValueError(_ERROR) from None
