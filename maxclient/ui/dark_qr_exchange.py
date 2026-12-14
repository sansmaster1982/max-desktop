"""Local exchange of a Dark Message chat key. Never hand a QR to a URL handler."""
from __future__ import annotations

import unicodedata

from PySide6.QtCore import QEvent, Qt, QTimer
from PySide6.QtWidgets import QDialog, QHBoxLayout, QLabel, QLineEdit, QPushButton, QVBoxLayout
from shiboken6 import isValid

from ..core.dark_chat_qr import decode_chat_qr, encode_chat_qr, generate_pin, validate_chat_qr
from .async_runner import run_async
from .qr_login_panel import qr_pixmap


def safe_title(value):
    # Name is optional, informational and untrusted. Never resolve the recipient from it.
    clean = ''.join(ch for ch in ' '.join(value.split()) if not unicodedata.category(ch).startswith('C'))
    return clean.encode('utf-8')[:64].decode('utf-8', 'ignore').strip()


def _text(value='', style=''):
    label = QLabel()
    label.setWordWrap(True)
    label.setTextFormat(Qt.TextFormat.PlainText)
    label.setObjectName(style)
    label.setText(value)
    return label


class _Exchange(QDialog):
    def __init__(self, parent, current, title):
        super().__init__(parent)
        self.setWindowTitle('Dark Message')
        self.setWindowModality(Qt.WindowModality.WindowModal)
        self.setFixedWidth(430)
        self.layout_box = QVBoxLayout(self)
        self.layout_box.setContentsMargins(22, 18, 22, 18)
        self.layout_box.setSpacing(12)
        self.layout_box.addWidget(_text(title, 'AppTitle'))
        self.active = True
        self.current = current
        self.finished.connect(self._finish)
        parent.finished.connect(self.reject)
        self.watch = QTimer(self)
        self.watch.timeout.connect(self.check)
        self.watch.start(250)

    def check(self):
        if self.active and self.current():
            return True
        if self.active:
            self.reject()
        return False

    def _finish(self):
        self.active = False
        self.watch.stop()
        self.purge()


class ShowChatQr(_Exchange):
    def __init__(self, parent, current, title, phrase):
        super().__init__(parent, current, 'QR-код чата')
        self.pin = generate_pin()
        self.viewed = False
        self.status = _text('Создаём QR-код на этом компьютере…')
        self.layout_box.addWidget(self.status)
        self.image = _text()
        self.image.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.image.setFixedHeight(284)
        self.layout_box.addWidget(self.image)
        self.layout_box.addWidget(_text('Передайте PIN отдельно. Не сохраняйте снимок кода. '
                                         'Окно закроется через 90 секунд.', 'FieldLabel'))
        row = QHBoxLayout()
        self.hold = QPushButton('Удерживайте для PIN')
        self.hold.setAutoDefault(False)
        self.hold.setEnabled(False)
        self.hold.pressed.connect(self._reveal)
        self.hold.released.connect(self._mask)
        row.addWidget(self.hold)
        self.done_button = QPushButton('Готово')
        self.done_button.clicked.connect(self.accept)
        row.addWidget(self.done_button)
        self.layout_box.addLayout(row)
        self.timeout = QTimer(self)
        self.timeout.setSingleShot(True)
        self.timeout.timeout.connect(self.reject)
        self.timeout.start(90_000)
        self.picture = None
        run_async(encode_chat_qr, safe_title(title), phrase, self.pin,
                  on_done=self._render, on_error=self._error)

    def _error(self, _error):
        if isValid(self) and self.check():
            self.pin = ''
            self.status.setText('Не удалось создать QR-код. Проверьте длину пароля, до 128 байт UTF-8.')

    def _render(self, packet):
        if not isValid(self) or not self.check():
            return
        self.picture = qr_pixmap(packet)
        self.status.setText('Отсканируйте код в Dark Message или MAXIM. Затем введите PIN на другом устройстве.')
        self.hold.setEnabled(True)
        self._mask()

    def _reveal(self):
        if self.picture is not None and self.check():
            self.image.clear()
            self.image.setStyleSheet('font-size: 36px; font-weight: bold;')
            self.image.setText(self.pin[:3] + ' ' + self.pin[3:])
            self.viewed = True

    def _mask(self):
        self.image.clear()
        if self.active and self.picture is not None:
            self.image.setStyleSheet('')
            self.image.setPixmap(self.picture)

    def event(self, event):
        if event.type() == QEvent.Type.WindowDeactivate and getattr(self, 'active', False) and self.isVisible():
            self.reject()
        return super().event(event)

    def purge(self):
        self.timeout.stop()
        self.pin = ''
        self.picture = None
        self.image.clear()


class OpenChatQr(_Exchange):
    def __init__(self, parent, current, packet):
        validate_chat_qr(packet)
        super().__init__(parent, current, 'Введите PIN от QR-кода')
        self.packet = packet
        self.imported = None
        self.layout_box.addWidget(_text('Введите 6 цифр с устройства, которое показало QR-код.'))
        self.field = QLineEdit()
        self.field.setAccessibleName('PIN от QR-кода')
        self.field.setPlaceholderText('6 цифр')
        self.field.setEchoMode(QLineEdit.EchoMode.Password)
        self.field.setInputMethodHints(Qt.InputMethodHint.ImhDigitsOnly |
                                       Qt.InputMethodHint.ImhSensitiveData | Qt.InputMethodHint.ImhNoPredictiveText)
        self.field.setMaxLength(6)
        self.layout_box.addWidget(self.field)
        self.status = _text()
        self.layout_box.addWidget(self.status)
        row = QHBoxLayout()
        cancel = QPushButton('Отмена')
        cancel.clicked.connect(self.reject)
        row.addWidget(cancel)
        self.submit = QPushButton('Прочитать')
        self.submit.setObjectName('Primary')
        self.submit.setDefault(True)
        self.submit.setEnabled(False)
        self.submit.clicked.connect(self._open)
        self.field.textChanged.connect(lambda s: self.submit.setEnabled(len(s) == 6 and s.isascii() and s.isdigit()))
        row.addWidget(self.submit)
        self.layout_box.addLayout(row)

    def _open(self):
        if not self.field.isEnabled() or not self.submit.isEnabled() or not self.check():
            return
        pin = self.field.text()
        self.field.clear()
        self.field.setEnabled(False)
        self.status.setText('Проверяем PIN…')
        run_async(decode_chat_qr, self.packet, pin, on_done=self._read, on_error=self._error)

    def _read(self, pair):
        if not isValid(self) or not self.check():
            return
        name, phrase = pair
        if not phrase.strip() or '\x00' in phrase or '\r' in phrase or '\n' in phrase:
            self._error('')
            return
        self.imported = (safe_title(name), phrase)
        self.accept()

    def _error(self, _error):
        if isValid(self) and self.check():
            self.status.setText('Проверьте PIN и QR-код чата Dark Message.')
            self.field.setEnabled(True)
            self.field.setFocus()

    def purge(self):
        self.packet = ''
        self.field.clear()
        if self.result() != QDialog.DialogCode.Accepted:
            self.imported = None


def show_chat_qr(parent, current, title, phrase):
    dialog = ShowChatQr(parent, current, title, phrase)
    try:
        return dialog.exec() == QDialog.DialogCode.Accepted and dialog.viewed
    finally:
        if isValid(dialog):
            dialog.purge()
            dialog.deleteLater()


def open_chat_qr(parent, current, packet):
    dialog = OpenChatQr(parent, current, packet)
    try:
        if dialog.exec() == QDialog.DialogCode.Accepted and current():
            return dialog.imported
    finally:
        if isValid(dialog):
            dialog.imported = None
            dialog.purge()
            dialog.deleteLater()
