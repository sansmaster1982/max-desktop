"""Dark Message chat-key QR v1, compatible with Android's ChatQrCodec."""
from __future__ import annotations

import base64
from os import urandom
import re
import secrets
import struct

from cryptography.exceptions import InvalidTag

from .dark_message import _cipher


_PREFIX = 'darkmessage://chat/'
_AAD = b'darkmessage-qr-v1'
_KDF_ID = 1  # The same PBKDF2-HMAC-SHA512 parameters as .darkm v1.
_HEADER = struct.Struct('>B16s12s')  # KDF ID, salt, nonce
_TRIM = ' \t\r\n'
_MAX_NAME_BYTES = 64
_MAX_PHRASE_BYTES = 128
_MALFORMED = 'Повреждённый QR-код чата Dark Message.'
_UNSUPPORTED = 'Эта версия QR-кода чата Dark Message не поддерживается.'


def generate_pin() -> str:
    return f'{secrets.randbelow(1_000_000):06d}'


def _check_pin(pin: str) -> None:
    if not isinstance(pin, str) or not re.fullmatch(r'[0-9]{6}', pin):
        raise ValueError('PIN должен содержать ровно 6 цифр от 0 до 9.')


def _utf8(value: str, limit: int, error: str) -> bytes:
    if not isinstance(value, str) or len(value) > limit:
        raise ValueError(error)
    try:
        data = value.encode('utf-8')
    except UnicodeEncodeError:
        raise ValueError(error) from None
    if len(data) > limit:
        raise ValueError(error)
    return data


def encode_chat_qr(name: str, phrase: str, pin: str) -> str:
    """Encrypt the exact UTF-8 phrase. Only the optional name is trimmed."""
    if not phrase:
        raise ValueError('Введите пароль чата.')
    password = _utf8(phrase, _MAX_PHRASE_BYTES, 'Для QR-кода нужен пароль до 128 байт в UTF-8.')
    if not isinstance(name, str):
        raise ValueError('Некорректное название чата.')
    label = _utf8(name.strip(_TRIM), _MAX_NAME_BYTES, 'Для QR-кода нужно название чата до 64 байт в UTF-8.')
    _check_pin(pin)
    salt, nonce = urandom(16), urandom(12)
    header = _HEADER.pack(_KDF_ID, salt, nonce)
    plaintext = bytes([len(label)]) + label + password
    ciphertext = _cipher(pin, salt).encrypt(nonce, plaintext, _AAD + header)
    return _PREFIX + '1/' + base64.urlsafe_b64encode(header + ciphertext).rstrip(b'=').decode('ascii')


def _parse(text: str) -> bytes:
    if not isinstance(text, str):
        raise ValueError(_MALFORMED)
    text = text.strip(_TRIM)
    if len(text) > 600 or not text.isascii():
        raise ValueError(_MALFORMED)
    if not text.startswith(_PREFIX):
        raise ValueError('Это не QR-код чата Dark Message.')
    version, slash, encoded = text[len(_PREFIX):].partition('/')
    if not slash or not version.isdigit():
        raise ValueError(_MALFORMED)
    if version != '1':
        raise ValueError(_UNSUPPORTED)
    # The unpadded base64url bounds correspond to 47..238 bytes including
    # the 29-byte header and 16-byte GCM tag. Reject standard Base64 too.
    if not re.fullmatch(r'[A-Za-z0-9_-]{63,318}', encoded) or len(encoded) % 4 == 1:
        raise ValueError(_MALFORMED)
    body = base64.urlsafe_b64decode(encoded + '=' * (-len(encoded) % 4))
    if body[0] != _KDF_ID:
        raise ValueError(_UNSUPPORTED)
    return body


def validate_chat_qr(text: str) -> None:
    """Check the envelope before asking for a PIN. No KDF or authentication."""
    _parse(text)


def decode_chat_qr(text: str, pin: str) -> tuple[str, str]:
    """Authenticate and return the optional name ('' if absent) and phrase."""
    body = _parse(text)
    _check_pin(pin)
    _, salt, nonce = _HEADER.unpack_from(body)
    header = body[:_HEADER.size]
    try:
        plain = _cipher(pin, salt).decrypt(nonce, body[_HEADER.size:], _AAD + header)
    except InvalidTag:
        raise ValueError('Неверный PIN или QR-код повреждён.') from None

    end = 1 + plain[0]
    if plain[0] > _MAX_NAME_BYTES or not 1 <= len(plain) - end <= _MAX_PHRASE_BYTES:
        raise ValueError(_MALFORMED)
    try:
        name = plain[1:end].decode('utf-8').strip(_TRIM)
        phrase = plain[end:].decode('utf-8')
    except UnicodeDecodeError:
        raise ValueError(_MALFORMED) from None
    if re.search(r'[\x00-\x1f\x7f]', name):
        raise ValueError(_MALFORMED)
    return name, phrase
