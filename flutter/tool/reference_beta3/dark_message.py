"""Dark Message 1.3.0 (wire version 1). No key storage, file I/O or networking.

The two format bytes are outside the v1 GCM authentication scope. Check their
values, treat any returned name as a suggestion and never open files here.
"""
from __future__ import annotations

import base64
import binascii
from codecs import BOM_UTF8
import hashlib
import ntpath
from os import urandom
import struct

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

from .file_download_transport import suggested_filename


_VERSION = 1
_TEXT, _IMAGE, _DOCUMENT = 1, 2, 3
_HEADER = struct.Struct('>BB16s12s')  # version, type, salt, nonce
_OVERHEAD = _HEADER.size + 16  # GCM tag
_MAX_NAME_BYTES = 0xffff
_MAX_TRAILING_NOISE = 4
_WHITESPACE = b' \t\r\n\v\f'

# Mobile PayloadCodec caps Base64 *input* at 64 MiB. Use the same budget
# locally for file contents and account separately for the binary framing.
_MAX_BASE64_BYTES = 64 * 1024 * 1024
MAX_FILE_BYTES = 64 * 1024 * 1024
MAX_PAYLOAD_BYTES = MAX_FILE_BYTES + 2 + _MAX_NAME_BYTES + _OVERHEAD + _MAX_TRAILING_NOISE
_MAX_TEXT_BYTES = _MAX_BASE64_BYTES // 4 * 3 - _OVERHEAD
_ERROR = 'Invalid Dark Message data or passphrase'


def _utf8(value: str) -> bytes:
    if not isinstance(value, str):
        raise ValueError(_ERROR)
    try:
        return value.encode('utf-8')
    except UnicodeEncodeError:
        raise ValueError(_ERROR) from None


def _cipher(passphrase: str, salt: bytes) -> AESGCM:
    if not passphrase:
        raise ValueError(_ERROR)
    # Raw UTF-8, including spaces and decomposed Unicode, on both platforms.
    key = hashlib.pbkdf2_hmac('sha512', _utf8(passphrase), salt, 600_000, dklen=32)
    return AESGCM(key)


def _seal(kind: int, data: bytes, passphrase: str) -> bytes:
    salt, nonce = urandom(16), urandom(12)
    header = _HEADER.pack(_VERSION, kind, salt, nonce)
    return header + _cipher(passphrase, salt).encrypt(nonce, data, None)


def _decode_base64(raw: bytes) -> bytes:
    if not 60 <= len(raw) <= _MAX_BASE64_BYTES:
        raise ValueError(_ERROR)
    compact = raw.translate(None, _WHITESPACE).rstrip(b'=')
    try:
        return base64.b64decode(compact + b'=' * (-len(compact) % 4), altchars=b'-_', validate=True)
    except binascii.Error:
        raise ValueError(_ERROR) from None


def _without_prefix(payload: bytes) -> bytes:
    start = 0
    while start < len(payload):
        if payload[start] in _WHITESPACE:
            start += 1
        elif payload.startswith(BOM_UTF8, start):
            start += len(BOM_UTF8)
        else:
            break
    return payload[start:]


def _open(payload: bytes, passphrase: str, *, attachment: bool) -> tuple[int, bytes]:
    if not isinstance(payload, bytes) or not _OVERHEAD <= len(payload) <= MAX_PAYLOAD_BYTES:
        raise ValueError(_ERROR)
    payload = _without_prefix(payload)
    if attachment and payload and payload[0] != _VERSION:
        # An attachment can arrive as the Base64 text of the entire file.
        payload = _without_prefix(_decode_base64(payload))
    if len(payload) < _OVERHEAD:
        raise ValueError(_ERROR)
    version, kind, salt, nonce = _HEADER.unpack_from(payload)
    allowed = (_TEXT, _IMAGE, _DOCUMENT) if attachment else (_TEXT,)
    if version != _VERSION or kind not in allowed:
        raise ValueError(_ERROR)
    cipher = _cipher(passphrase, salt)
    # A valid tag may itself end in whitespace. Authenticate the unmodified
    # bytes first, then retry only for a bounded transport suffix.
    end = len(payload)
    for _ in range(_MAX_TRAILING_NOISE + 1):
        try:
            return kind, cipher.decrypt(nonce, payload[_HEADER.size:end], None)
        except InvalidTag:
            if end == _OVERHEAD or payload[end - 1] not in _WHITESPACE:
                break
            end -= 1
    raise ValueError(_ERROR)


def encrypt_text(text: str, passphrase: str) -> str:
    if not isinstance(text, str) or len(text) > _MAX_TEXT_BYTES:
        raise ValueError(_ERROR)
    data = _utf8(text)
    if len(data) > _MAX_TEXT_BYTES:
        raise ValueError(_ERROR)
    return base64.b64encode(_seal(_TEXT, data, passphrase)).decode('ascii')


def _decode_text(data: bytes) -> str:
    try:
        return data.decode('utf-8')
    except UnicodeDecodeError:
        raise ValueError(_ERROR) from None


def decrypt_text(text: str, passphrase: str) -> str:
    if not isinstance(text, str) or not text.isascii() or len(text) > _MAX_BASE64_BYTES:
        raise ValueError(_ERROR)
    _, data = _open(_decode_base64(text.encode('ascii')), passphrase, attachment=False)
    return _decode_text(data)


def encrypt_document(name: str, data: bytes, passphrase: str) -> bytes:
    """Send every attachment as a named document, including unmodified photos."""
    if not isinstance(data, bytes) or len(data) > MAX_FILE_BYTES or not isinstance(name, str):
        raise ValueError(_ERROR)
    filename = _utf8(ntpath.basename(name))
    if len(filename) > _MAX_NAME_BYTES:
        raise ValueError(_ERROR)
    frame = len(filename).to_bytes(2, 'big') + filename + data
    return _seal(_DOCUMENT, frame, passphrase)


def _unframe(data: bytes) -> tuple[str, bytes]:
    end = 2 + int.from_bytes(data[:2], 'big')
    if end > len(data):
        # Pre-framing senders can supply raw bytes. A zero length, however,
        # denotes an actual (unnamed) frame whose two length bytes must go.
        return '', data
    return data[2:end].decode('utf-8', errors='replace'), data[end:]


def _image_extension(data: bytes) -> str:
    if data.startswith(b'\xff\xd8\xff'):
        return '.jpg'
    if data.startswith(b'\x89PNG\r\n\x1a\n'):
        return '.png'
    if data.startswith((b'GIF87a', b'GIF89a')):
        return '.gif'
    if data.startswith(b'BM'):
        return '.bmp'
    if data.startswith(b'RIFF') and data[8:12] == b'WEBP':
        return '.webp'
    if data[4:8] == b'ftyp':
        return {b'heic': '.heic', b'heix': '.heic', b'mif1': '.heif',
                b'heif': '.heif', b'avif': '.avif'}.get(data[8:12], '')
    return ''


def validate_envelope(payload: bytes, passphrase: str) -> None:
    """Only relay a complete binary v1 packet. Never pass through extra bytes.

    The v1 type is unauthenticated. Check that the decrypted body has the
    expected shape, without claiming to detect all possible type changes.
    The more tolerant local reader remains available for legacy imports.
    """
    if not isinstance(payload, bytes) or payload[:1] != bytes([_VERSION]):
        raise ValueError(_ERROR)
    kind, data = _open(payload, passphrase, attachment=True)
    if len(payload) != _OVERHEAD + len(data):
        raise ValueError(_ERROR)
    if kind == _TEXT:
        if b'\x00' in data or not _decode_text(data):
            raise ValueError(_ERROR)
    elif kind == _DOCUMENT or not _image_extension(data):
        end = 2 + int.from_bytes(data[:2], 'big')
        if end > len(data) or b'\x00' in data[2:end]:
            raise ValueError(_ERROR)
        _decode_text(data[2:end])
        data = data[end:]
        if kind == _IMAGE and not _image_extension(data):
            raise ValueError(_ERROR)
    if len(data) > MAX_FILE_BYTES:
        raise ValueError(_ERROR)


def decrypt_document(payload: bytes, passphrase: str) -> tuple[str, bytes]:
    """Return a safe Windows filename suggestion and the original file bytes."""
    kind, data = _open(payload, passphrase, attachment=True)
    if kind == _TEXT:
        # Mobile apps may export longer texts as .darkm attachments.
        _decode_text(data)
        name = 'message.txt'
    elif kind == _DOCUMENT:
        name, data = _unframe(data)
        name = suggested_filename(name) if name else 'document.bin'
    else:
        # Mobile photos are raw. Early desktop versions inserted a filename
        # frame. Strip it only if its body really starts with an image signature.
        extension = _image_extension(data)
        if not extension:
            legacy_name, body = _unframe(data)
            if legacy_name and (extension := _image_extension(body)):
                data = body
        name = 'image' + (extension or '.bin')
    if len(data) > MAX_FILE_BYTES:
        raise ValueError(_ERROR)
    return name, data
