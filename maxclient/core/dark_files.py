"""Explicit local files for Dark Message. The upload API only receives ciphertext."""
from __future__ import annotations

import os
from contextlib import contextmanager
from pathlib import Path
import secrets
import tempfile
from threading import Event

from .dark_message import (
    MAX_FILE_BYTES, MAX_PAYLOAD_BYTES, decrypt_document, encrypt_document, validate_envelope,
)
from .file_download_transport import (
    StagedFile, _file_stat, _regular, _remove_owned, capture_target,
)
from ..protocol.uploader import AttachKind


class _OutgoingEnvelope(bytes):
    """Opaque output of local encryption or successful v1 authentication."""


class InvalidEnvelope(ValueError):
    """A file selected for relay could not be authenticated as a v1 packet."""


def transform_file(path, expected, phrase, *, sending):
    """A picker can remain open while its input is replaced or enlarged."""
    relay = sending and Path(path).name.casefold().endswith('.darkm')
    limit = MAX_FILE_BYTES if sending and not relay else MAX_PAYLOAD_BYTES
    if not expected.exists or capture_target(path) != expected:
        raise ValueError('File changed')
    with open(path, 'rb') as stream:
        stat = os.fstat(stream.fileno())
        if (not _regular(stat) or stat.st_size > limit
                or (stat.st_dev, stat.st_ino) != expected.file_stat[:2]):
            raise ValueError('Invalid file')
        data = stream.read(limit + 1)
        if len(data) != stat.st_size or capture_target(path) != expected:
            raise ValueError('File changed')
    if relay:
        try:
            validate_envelope(data, phrase)
        except ValueError:
            raise InvalidEnvelope('Фраза не подходит к этому файлу .darkm или файл повреждён.') from None
        return _OutgoingEnvelope(data)
    if sending:
        return _OutgoingEnvelope(encrypt_document(Path(path).name, data, phrase))
    return decrypt_document(data, phrase)


@contextmanager
def encrypted_upload(payload):
    """The uploader and pending row see only this randomized encrypted file."""
    if not isinstance(payload, _OutgoingEnvelope):
        raise ValueError('Invalid Dark Message envelope')
    with tempfile.TemporaryDirectory(prefix='maxim-dm-', ignore_cleanup_errors=True) as tmp:
        encrypted = Path(tmp) / ('DM-' + secrets.token_hex(8) + '.darkm')
        with encrypted.open('xb') as f:
            f.write(payload)
        del payload
        yield str(encrypted)


def send_envelope(service, chat_id, payload, *, context, on_pending):
    """One-off send. No source path, caption or passphrase enters send_media."""
    if context is None:
        raise ValueError('Invalid Dark Message envelope')
    with encrypted_upload(payload) as path:
        return service.send_media(chat_id, path, AttachKind.FILE, text='',
                                  context=context, on_pending=on_pending)


def save_document(destination, expected, data):
    """Publish plaintext only at the explicit user-selected destination."""
    target = Path(destination)
    if capture_target(target) != expected:
        raise ValueError('Destination changed')
    fd, name = tempfile.mkstemp(prefix='.maxim-dm-', suffix='.part', dir=target.parent)
    part = Path(name)
    identity = None
    try:
        with os.fdopen(fd, 'wb') as stream:
            info = os.fstat(stream.fileno())
            identity = (info.st_dev, info.st_ino)
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
        stats = _file_stat(part.lstat())
        if stats[:2] != identity:
            raise ValueError('Temporary file changed')
        StagedFile(part, target, expected, stats, Event(), lambda: True,
                   len(data), len(data)).commit()
    finally:
        if identity is not None:
            _remove_owned(part, identity)
