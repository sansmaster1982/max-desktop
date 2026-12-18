"""Confirm one local file. The preview never reads the file or the composer."""
from __future__ import annotations

from PySide6.QtCore import QRect, Qt
from PySide6.QtGui import QPainter, QTextCursor
from PySide6.QtWidgets import QDialog, QGridLayout, QHBoxLayout, QLabel, QPlainTextEdit, QPushButton
from shiboken6 import isValid

from ..core.i18n import tr
from .conversation_file_dialog import format_size
from .widgets.line_icon import line_icon


class _PreviewLabel(QLabel):
    """Keep long unbroken names and their extensions visible as plain text."""
    _wrap = Qt.TextFlag.TextWordWrap | Qt.TextFlag.TextWrapAnywhere

    def __init__(self, text):
        super().__init__()
        self.setTextFormat(Qt.TextFormat.PlainText)
        self.setWordWrap(True)
        self.setText(text)

    def heightForWidth(self, width):  # noqa: N802
        return self.fontMetrics().boundingRect(QRect(0, 0, width, 0), self._wrap, self.text()).height()

    def paintEvent(self, event):  # noqa: N802
        painter = QPainter(self)
        painter.setPen(self.palette().windowText().color())
        painter.drawText(self.contentsRect(), self._wrap, self.text())
        painter.end()


def preview_attachment(parent, language, *, name, size, recipient, chat_id, caption: str | None) -> str | None:
    """None as input means Dark Message, None as output means cancelled."""
    dialog = QDialog(parent)
    dialog.setWindowTitle(tr('Предпросмотр', language))
    dialog.setMinimumWidth(360)
    layout = QGridLayout(dialog)
    layout.setContentsMargins(22, 20, 22, 20)
    layout.setSpacing(12)

    layout.setColumnStretch(1, 1)
    icon = QLabel()
    icon.setPixmap(line_icon('lock' if caption is None else 'attach', parent.settings.accent, 30).pixmap(30))
    layout.addWidget(icon, 0, 0, 2, 1)
    filename = _PreviewLabel(name)
    filename.setStyleSheet('font-size: 17px; font-weight: 600;')
    layout.addWidget(filename, 0, 1)
    layout.addWidget(_PreviewLabel(format_size(size, language)), 1, 1)
    layout.addWidget(_PreviewLabel(f"{tr('Получатель', language)} · {recipient} · ID {chat_id}"), 2, 0, 1, 2)
    mode = 'Dark Message включён. Файл будет отправлен без подписи.' if caption is None else 'Dark Message выключен'
    layout.addWidget(_PreviewLabel(tr(mode, language)), 3, 0, 1, 2)
    editor = None
    if caption is not None:
        title = tr('Подпись', language)
        layout.addWidget(_PreviewLabel(title), 4, 0, 1, 2)
        editor = QPlainTextEdit()
        editor.setAccessibleName(title)
        editor.setTabChangesFocus(True)
        editor.setFixedHeight(106)
        editor.setPlainText(caption)
        editor.moveCursor(QTextCursor.MoveOperation.End)
        layout.addWidget(editor, 5, 0, 1, 2)

    actions = QHBoxLayout()
    cancel = QPushButton(tr('Отмена', language))
    cancel.clicked.connect(dialog.reject)
    send = QPushButton(tr('Отправить', language))
    send.setObjectName('Primary')
    send.clicked.connect(dialog.accept)
    # Return in the caption inserts a newline. No button is a default action.
    for button in (cancel, send):
        button.setAutoDefault(False)
        button.setDefault(False)
    actions.addWidget(cancel)
    actions.addStretch()
    actions.addWidget(send)
    layout.addLayout(actions, 6, 0, 1, 2)
    (editor or cancel).setFocus()
    dialog.resize(460, layout.heightForWidth(460))
    try:
        if dialog.exec() != QDialog.DialogCode.Accepted or not isValid(dialog):
            return None
        return editor.toPlainText() if editor is not None else ''
    finally:
        if isValid(dialog):
            dialog.deleteLater()
