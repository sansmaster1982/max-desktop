"""Local Dark Message send policy, scoped to the MAX account and chat.

Only a salted verifier and, by request, a Windows user-protected secret
survive restart. Unlocking is always explicit. No message data belongs here.
"""
from __future__ import annotations

import base64
from collections import Counter
from contextlib import contextmanager
from dataclasses import dataclass, field
import hashlib
import hmac
import json
import os
from pathlib import Path
import tempfile
from threading import RLock


_PROFILE_ERROR = 'Настройки Dark Message повреждены или изменились. Отправка заблокирована.'
_LOCKED = 'Сначала разблокируйте Dark Message в этом чате.'
_CHANGED = 'Настройки Dark Message изменились. Повторите действие.'
_MAX_PROFILE = 8 * 1024 * 1024
_MAX_PHRASE = 128 * 1024
_ITERATIONS = 600_000
_Key = tuple[int, int]


@dataclass(frozen=True, slots=True)
class DarkState:
    enabled: bool = False
    unlocked: bool = False
    revision: int = 0
    remembered: bool = False
    fingerprint: str = field(default='', repr=False)
    error: bool = False


@dataclass(frozen=True, repr=False)
class _Entry:
    salt: bytes
    verifier: bytes
    saved: bytes | None


def _identity(owner, chat_id) -> _Key:
    # Zero is the local address of Saved Messages, scoped to this owner.
    if type(owner) is not int or owner <= 0 or type(chat_id) is not int:
        raise ValueError('Не удалось определить аккаунт или чат.')
    return owner, chat_id


def _raw(phrase: str) -> bytes:
    if type(phrase) is str and phrase.strip():
        try:
            data = phrase.encode('utf-8')
            if len(data) <= _MAX_PHRASE:
                return data
        except UnicodeError:
            pass
    raise ValueError('Проверьте парольную фразу.')


def _binding(key: _Key, salt: bytes) -> bytes:
    return f'MAXIM/DarkChats/1/{key[0]}/{key[1]}/'.encode('ascii') + salt


def _verifier(data: bytes, binding: bytes) -> bytes:
    # Domain separated from the Dark Message v1 wire encryption key.
    try:
        return hashlib.pbkdf2_hmac('sha512', data, binding, _ITERATIONS, dklen=32)
    except (ValueError, OSError, OverflowError):
        raise ValueError('Не удалось проверить парольную фразу.') from None


def _dpapi(data: bytes, binding: bytes, *, protect: bool) -> bytes:
    """Use current-user DPAPI only. Never fall back to a machine-wide key."""
    try:
        import ctypes as ct
        from ctypes import wintypes as wt

        class Blob(ct.Structure):
            _fields_ = [('size', wt.DWORD), ('data', ct.c_void_p)]

        def blob(value):
            return Blob(len(value), ct.cast(ct.c_char_p(value), ct.c_void_p))

        crypt = ct.WinDLL('crypt32.dll', winmode=0x800)  # LOAD_LIBRARY_SEARCH_SYSTEM32
        call = crypt.CryptProtectData if protect else crypt.CryptUnprotectData
        ptr = ct.POINTER(Blob)
        call.argtypes = [ptr, ct.c_void_p, ptr, ct.c_void_p, ct.c_void_p, wt.DWORD, ptr]
        call.restype = wt.BOOL
        free = ct.WinDLL('kernel32.dll', winmode=0x800).LocalFree
        free.argtypes = [ct.c_void_p]
        free.restype = ct.c_void_p
        output = Blob()
        # CRYPTPROTECT_UI_FORBIDDEN, with no CRYPTPROTECT_LOCAL_MACHINE.
        if not call(ct.byref(blob(data)), None, ct.byref(blob(binding)), None, None, 1,
                    ct.byref(output)):
            raise OSError()
        try:
            return ct.string_at(output.data, output.size)
        finally:
            ct.memset(output.data, 0, output.size)
            free(output.data)
    except Exception:
        raise ValueError('Не удалось использовать хранилище Windows.') from None


def _encode(entries: dict[_Key, _Entry]) -> bytes:
    rows = [
        [owner, chat, item.salt.hex(), item.verifier.hex(),
         base64.b64encode(item.saved).decode('ascii') if item.saved else None]
        for (owner, chat), item in sorted(entries.items())
    ]
    # Canonical bytes + checksum also catch valid-JSON damage to a chat ID.
    # This is not a defence against an attacker with profile write access.
    checksum = hashlib.sha256(json.dumps(rows).encode('ascii')).hexdigest()
    return json.dumps({'version': 1, 'chats': rows, 'checksum': checksum}).encode('ascii')


def _decode(data: bytes) -> dict[_Key, _Entry]:
    body = json.loads(data)
    entries = {}
    for owner, chat, salt, verifier, saved in body['chats']:
        key = _identity(owner, chat)
        entry = _Entry(bytes.fromhex(salt), bytes.fromhex(verifier),
                       base64.b64decode(saved, validate=True) if saved is not None else None)
        if (key in entries or len(entry.salt) != 16 or len(entry.verifier) != 32
                or (entry.saved is not None and not 0 < len(entry.saved) <= 2 * _MAX_PHRASE)):
            raise ValueError()
        entries[key] = entry
    if data != _encode(entries):
        raise ValueError()
    return entries


def _read(path: Path) -> bytes | None:
    if path.is_symlink():
        raise ValueError()
    try:
        with path.open('rb') as stream:
            data = stream.read(_MAX_PROFILE + 1)
    except FileNotFoundError:
        return None
    if len(data) > _MAX_PROFILE:
        raise ValueError()
    return data


def _write(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(dir=path.parent, prefix=path.name + '.',
                                         suffix='.tmp', delete=False) as stream:
            temporary = Path(stream.name)
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
        temporary = None
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


class DarkChats:
    def __init__(self, path: Path | None = None):
        self._path = path
        self._guard = RLock()
        self._entries: dict[_Key, _Entry] = {}
        self._unlocked: dict[_Key, str] = {}
        self._revisions: dict[_Key, int] = {}
        self._requests: Counter[_Key] = Counter()
        self._epoch = 0
        self._error = False
        self._baseline = None
        if path is not None:
            try:
                self._baseline = _read(path)
                if self._baseline is not None:
                    self._entries = _decode(self._baseline)
            except (ValueError, OSError, TypeError, KeyError, RecursionError, OverflowError):
                self._error = True

    def _check(self):
        if self._error:
            raise ValueError(_PROFILE_ERROR)

    def _check_disk(self):
        self._check()
        if self._path is None:
            return
        try:
            if _read(self._path) == self._baseline:
                return
        except (ValueError, OSError):
            pass
        self._error = True
        self.lock_all()
        raise ValueError(_PROFILE_ERROR)

    def _commit(self, entries):
        self._check_disk()
        if self._path is not None:
            try:
                data = _encode(entries)
                if len(data) > _MAX_PROFILE:
                    raise ValueError()
                _write(self._path, data)
            except (ValueError, OSError):
                raise ValueError('Не удалось сохранить настройки Dark Message.') from None
            self._baseline = data
        self._entries = entries

    def _state(self, key: _Key) -> DarkState:
        revision = self._revisions.get(key, 0)
        if self._error:
            return DarkState(enabled=True, revision=revision, error=True)
        entry = self._entries.get(key)
        phrase = self._unlocked.get(key)
        fingerprint = ''
        if phrase:
            digest = hashlib.sha256(phrase.encode('utf-8')).hexdigest().upper()
            fingerprint = digest[:4] + ' ' + digest[4:8]
        return DarkState(entry is not None, phrase is not None, revision,
                         bool(entry and entry.saved), fingerprint)

    def snapshot(self, owner: int, chat_id: int) -> DarkState:
        with self._guard:
            return self._state(_identity(owner, chat_id))

    def _change(self, key, phrase=None):
        if phrase is None:
            self._unlocked.pop(key, None)
        else:
            self._unlocked[key] = phrase
        self._revisions[key] = self._revisions.get(key, 0) + 1
        return self._state(key)

    def _editable(self, key):
        self._check()
        if self._requests[key]:
            raise ValueError('Завершите отправку перед изменением защиты чата.')
        return self._epoch, self._revisions.get(key, 0)

    def enable(self, owner: int, chat_id: int, phrase: str, *, remember=False) -> DarkState:
        key = _identity(owner, chat_id)
        with self._guard:
            token = self._editable(key)
            if key in self._entries and key not in self._unlocked:
                raise ValueError(_LOCKED)
        if type(remember) is not bool:
            raise ValueError('Проверьте настройки запоминания фразы.')
        data = _raw(phrase)
        try:
            salt = os.urandom(16)
        except OSError:
            raise ValueError('Не удалось создать настройки Dark Message.') from None
        binding = _binding(key, salt)
        entry = _Entry(salt, _verifier(data, binding),
                       _dpapi(data, binding, protect=True) if remember else None)
        with self._guard:
            if self._editable(key) != token:
                raise ValueError(_CHANGED)
            self._commit({**self._entries, key: entry})
            return self._change(key, phrase)

    def unlock(self, owner: int, chat_id: int, phrase: str) -> DarkState:
        return self._unlock(_identity(owner, chat_id), phrase, resume=False)

    def resume(self, owner: int, chat_id: int) -> DarkState:
        return self._unlock(_identity(owner, chat_id), None, resume=True)

    def _unlock(self, key, phrase, *, resume) -> DarkState:
        with self._guard:
            token = self._editable(key)
            entry = self._entries.get(key)
            if entry is None:
                raise ValueError('Dark Message выключен в этом чате.')
        binding = _binding(key, entry.salt)
        if resume:
            if not entry.saved:
                raise ValueError('Фраза не сохранена на этом компьютере.')
            try:
                phrase = _dpapi(entry.saved, binding, protect=False).decode('utf-8')
            except UnicodeError:
                raise ValueError(_LOCKED) from None
        if not hmac.compare_digest(entry.verifier, _verifier(_raw(phrase), binding)):
            raise ValueError('Неверная парольная фраза.')
        with self._guard:
            if self._editable(key) != token:
                raise ValueError(_CHANGED)
            self._check_disk()
            return self._change(key, phrase)

    def disable(self, owner: int, chat_id: int) -> DarkState:
        key = _identity(owner, chat_id)
        with self._guard:
            self._editable(key)
            if key not in self._unlocked:
                raise ValueError(_LOCKED)
            entries = self._entries.copy()
            del entries[key]
            self._commit(entries)
            return self._change(key)

    def lock(self, owner: int, chat_id: int) -> DarkState:
        with self._guard:
            return self._change(_identity(owner, chat_id))

    def lock_all(self) -> None:
        with self._guard:
            # Invalidate pending KDF results, even for a first-time enable.
            self._epoch += 1
            for key in tuple(self._unlocked):
                self._change(key)

    def _current(self, key, revision):
        self._check()
        if type(revision) is not int or revision != self._revisions.get(key, 0):
            raise ValueError(_CHANGED)
        if key in self._entries and key not in self._unlocked:
            raise ValueError(_LOCKED)

    def phrase(self, owner: int, chat_id: int, revision: int) -> str:
        key = _identity(owner, chat_id)
        with self._guard:
            self._current(key, revision)
            if key not in self._unlocked:
                raise ValueError(_LOCKED)
            return self._unlocked[key]

    @contextmanager
    def sending(self, owner: int, chat_id: int, revision: int):
        """Pin the policy for a request without holding the mutex across I/O."""
        key = _identity(owner, chat_id)
        with self._guard:
            self._check_disk()
            self._current(key, revision)
            state = self._state(key)
            self._requests[key] += 1
        try:
            yield state
        finally:
            with self._guard:
                self._requests[key] -= 1
                if not self._requests[key]:
                    del self._requests[key]
