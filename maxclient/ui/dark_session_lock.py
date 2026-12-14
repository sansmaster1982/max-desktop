"""Watch the current Windows session while a MAXIM main window exists."""
from __future__ import annotations

import ctypes
from ctypes import wintypes
import sys

from PySide6.QtCore import QAbstractNativeEventFilter, QEvent, QObject
from PySide6.QtGui import QPlatformSurfaceEvent
from PySide6.QtWidgets import QDialog, QFileDialog, QPlainTextEdit
from shiboken6 import isValid

from ..core.i18n import SUPPORTED_LANGUAGES, tr
from .dark_chat_settings import DarkChatSettingsDialog
from .dark_message_dialog import DarkMessageDialog


_WM_WTSSESSION_CHANGE = 0x02B1
_LOCK_EVENTS = {2, 4, 6, 7}  # console / remote disconnect, logoff, lock
_SAVE_TITLES = {tr('Сохранить расшифрованный файл', lang) for lang in SUPPORTED_LANGUAGES}


def close_dark_dialogs(window):
    """Reject only sensitive Dark Message dialogs owned by this window."""
    for dialog in window.findChildren(QDialog):
        if not isValid(dialog) or not dialog.isVisible():
            continue
        if isinstance(dialog, (DarkChatSettingsDialog, DarkMessageDialog)):
            dialog.reject()  # their finished handlers clear fields and discard late results
        elif type(dialog) is QDialog and dialog.windowTitle() == 'Dark Message':
            # read_message() uses a plain QDialog, unlike the password editors.
            view = dialog.findChild(QPlainTextEdit)
            if view is not None and view.isReadOnly():
                view.clear()
                dialog.reject()
        elif isinstance(dialog, QFileDialog) and (
                dialog.windowTitle() in _SAVE_TITLES or 'Dark Message (*.darkm)' in dialog.nameFilters()):
            dialog.reject()


def _wts_api():
    dll = ctypes.WinDLL('wtsapi32.dll', winmode=0x800)  # LOAD_LIBRARY_SEARCH_SYSTEM32
    register = dll.WTSRegisterSessionNotification
    register.restype = wintypes.BOOL
    register.argtypes = [wintypes.HWND, wintypes.DWORD]
    unregister = dll.WTSUnRegisterSessionNotification
    unregister.restype = wintypes.BOOL
    unregister.argtypes = [wintypes.HWND]
    return register, unregister


class _Messages(QAbstractNativeEventFilter):
    def __init__(self, callback):
        super().__init__()
        self.hwnd = 0
        self.callback = callback

    def nativeEventFilter(self, event_type, message):
        if self.hwnd and event_type == b'windows_generic_MSG' and message is not None:
            # A Shiboken VoidPtr can have an address but no length for bool().
            address = int(message)
            if not address:
                return False, 0
            msg = wintypes.MSG.from_address(address)
            if (msg.message == _WM_WTSSESSION_CHANGE and msg.hWnd == self.hwnd
                    and msg.wParam in _LOCK_EVENTS):
                self.callback()
        return False, 0  # Qt still processes the original event.


class DarkSessionLock(QObject):
    """Keep the native filter alive and pair each registration with one release."""
    def __init__(self, app, window, callback):
        super().__init__()
        self._app = app
        self._window = None
        self._messages = _Messages(callback)
        if sys.platform != 'win32' or app.platformName() != 'windows':
            return
        try:
            self._register, self._unregister = _wts_api()
        except (AttributeError, OSError):
            return
        # QWidget survives recreation of its QWindow and the native HWND.
        self._window = window
        window.installEventFilter(self)
        window.destroyed.connect(self._destroyed)
        self._app.installNativeEventFilter(self._messages)
        self._attach()

    @property
    def active(self):
        return bool(self._messages.hwnd)

    def _attach(self):
        surface = self._window.windowHandle()
        if self.active or surface is None:
            return
        hwnd = int(surface.winId())
        if hwnd and self._register(hwnd, 0):  # NOTIFY_FOR_THIS_SESSION
            self._messages.hwnd = hwnd

    def _detach(self):
        hwnd = self._messages.hwnd
        self._messages.hwnd = 0
        if hwnd:
            self._unregister(hwnd)

    def eventFilter(self, obj, event):
        if obj is self._window and event.type() == QEvent.Type.PlatformSurface:
            if event.surfaceEventType() == QPlatformSurfaceEvent.SurfaceEventType.SurfaceAboutToBeDestroyed:
                self._detach()
            else:
                self._attach()
        return False

    def _destroyed(self):
        self.close(destroyed=True)

    def close(self, *, destroyed=False):
        window, self._window = self._window, None
        self._messages.callback = None
        if window is None:
            return
        self._detach()
        if isValid(self._app):
            self._app.removeNativeEventFilter(self._messages)
        if not destroyed and isValid(window):
            window.removeEventFilter(self)
            window.destroyed.disconnect(self._destroyed)
