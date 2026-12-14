"""One explicit Dark Message operation. No account keys, drafts or clipboard."""
from __future__ import annotations

from pathlib import Path

from PySide6.QtCore import Qt, QTimer
from PySide6.QtWidgets import (QDialog, QFileDialog, QHBoxLayout, QLabel, QLineEdit,
                               QMessageBox, QPlainTextEdit, QPushButton, QVBoxLayout)
from shiboken6 import isValid

from ..core.dark_files import save_document, transform_file
from ..core.dark_message import decrypt_text, encrypt_text
from ..core.file_download_transport import capture_target
from ..core.i18n import tr
from .async_runner import run_async


def _text_packet(text, phrase):
    # Reserve room for v1 framing and Base64. Do not split authenticated data.
    if not text.strip() or len(text) > 3072:
        raise ValueError()
    data = encrypt_text(text, phrase)
    if len(data) > 4096:
        raise ValueError()
    return data


class DarkMessageDialog(QDialog):
    """Run the KDF off the UI thread. Closing the modal discards late results."""
    def __init__(self, parent, language, *, recipient=None, source=None, encrypted_text=None, chat_key=None):
        super().__init__(parent)
        self.setWindowTitle('Dark Message')
        self.setMinimumWidth(390)
        self._language = language
        self._sending = recipient is not None
        self._source = source
        self._encrypted_text = encrypted_text
        self._chat_key = chat_key
        self._busy = False
        self._finished = False
        self.output = None
        self.finished.connect(self._finish)
        layout = QVBoxLayout(self)
        layout.setContentsMargins(22, 20, 22, 20)
        layout.setSpacing(12)

        def label(text):
            widget = QLabel()
            widget.setTextFormat(Qt.TextFormat.PlainText)
            widget.setWordWrap(True)
            widget.setText(text)
            layout.addWidget(widget)
            return widget

        def password(title):
            edit = QLineEdit()
            edit.setEchoMode(QLineEdit.EchoMode.Password)
            edit.setPlaceholderText(tr(title, language))
            edit.setAccessibleName(edit.placeholderText())
            edit.setMinimumHeight(36)
            layout.addWidget(edit)
            return edit

        if self._sending:
            label(tr('Получатель', language) + ' · ' + recipient)
        if source:
            filename = label(Path(source[0]).name)
            filename.setStyleSheet('font-size: 17px; font-weight: 600;')
        self.editor = None
        if self._sending and not source:
            self.editor = QPlainTextEdit()
            self.editor.setInputMethodHints(self.editor.inputMethodHints() |
                                            Qt.InputMethodHint.ImhSensitiveData |
                                            Qt.InputMethodHint.ImhNoPredictiveText)
            self.editor.setPlaceholderText(tr('Текст сообщения', language))
            self.editor.setAccessibleName(self.editor.placeholderText())
            self.editor.setFixedHeight(106)
            layout.addWidget(self.editor)
        if self._sending:
            hint = ('Получатель увидит файл .darkm без подписи. Имя и содержимое будут зашифрованы. Передайте фразу отдельно.'
                    if source else 'Передайте фразу отдельно. Расшифровать текст можно в Dark Message или MAXIM.')
            if source and Path(source[0]).suffix.lower() == '.darkm':
                hint = 'Введите пароль этого файла. MAXIM проверит его и отправит тот же пакет под случайным именем без подписи.'
            label(tr(hint, language) + ' ' + tr('Используйте длинную уникальную фразу.', language))
        elif source:
            label(tr('Укажите ту же фразу, что и в Dark Message. Файл сохранится без шифрования в выбранной папке.', language))
        self.phrase = password('Парольная фраза')
        self.confirm = password('Повторите парольную фразу') if self._sending else None
        self.notice = label('')
        self.notice.hide()
        row = QHBoxLayout()
        cancel = QPushButton(tr('Отмена', language))
        cancel.clicked.connect(self.reject)
        cancel.setAutoDefault(False)
        self.submit = QPushButton(tr('Зашифровать и отправить' if self._sending else 'Расшифровать', language))
        self.submit.setObjectName('Primary')
        self.submit.setDefault(True)
        self.submit.clicked.connect(self._start)
        row.addWidget(cancel)
        row.addStretch()
        row.addWidget(self.submit)
        layout.addLayout(row)
        self._fields = [w for w in (self.editor, self.phrase, self.confirm) if w is not None]
        for field in self._fields:
            field.textChanged.connect(self._validate)
        self._validate()
        self.resize(460, self.sizeHint().height())
        if chat_key and source and not self._sending:
            self.phrase.hide()
            QTimer.singleShot(0, self, self._use_chat_key)

    def _use_chat_key(self):
        if self._finished or not self._chat_key:
            return
        store, identity, revision, current = self._chat_key
        try:
            if not current():
                self.reject()
                return
            self._busy = True
            self._status('Расшифровка…')
            run_async(transform_file, *self._source, store.phrase(*identity, revision),
                      sending=False, on_done=self._done, on_error=self._failed)
        except (RuntimeError, ValueError):
            self.reject()

    def _validate(self):
        ready = bool(self.phrase.text().strip())
        if self.confirm is not None:
            ready &= bool(self.confirm.text())
        if self.editor is not None:
            ready &= bool(self.editor.toPlainText().strip())
        self.submit.setEnabled(ready and not self._busy)

    def _status(self, message):
        self.notice.setText(tr(message, self._language))
        self.notice.show()

    def _finish(self, _):
        self._finished = True
        for field in self._fields:
            field.clear()
        self._encrypted_text = None

    def _start(self):
        if self._busy or self._finished or not self.submit.isEnabled():
            return
        phrase = self.phrase.text()
        if self.confirm is not None and phrase != self.confirm.text():
            self._status('Фразы не совпадают.')
            self.confirm.selectAll()
            self.confirm.setFocus()
            return
        self._busy = True
        self.submit.setEnabled(False)
        for field in self._fields:
            field.setEnabled(False)
        self._status('Шифрование…' if self._sending else 'Расшифровка…')
        options = {}
        if self._source:
            method, args = transform_file, self._source
            options['sending'] = self._sending
        elif self._sending:
            method, args = _text_packet, (self.editor.toPlainText(),)
        else:
            method, args = decrypt_text, (self._encrypted_text,)
        try:
            run_async(method, *args, phrase, **options, on_done=self._done, on_error=self._failed)
        except RuntimeError:
            self._failed()

    def _failed(self, _error=None):
        if not isValid(self) or self._finished:
            return
        self._busy = False
        self._chat_key = None
        self.phrase.show()
        for field in self._fields:
            field.setEnabled(True)
        if self._source:
            message = ('Не удалось зашифровать файл. Проверьте доступ к нему и размер до 64 МБ.'
                       if self._sending else 'Не удалось расшифровать файл. Проверьте фразу и целостность файла.')
            if self._sending and Path(self._source[0]).suffix.lower() == '.darkm':
                message = 'Проверьте файл .darkm и пароль. Для другого пароля сначала расшифруйте файл.'
        else:
            message = ('Не удалось зашифровать сообщение. Длинный текст можно отправить файлом.'
                       if self._sending else 'Не удалось расшифровать сообщение. Проверьте фразу и текст.')
        self._status(message)
        self._validate()
        self.phrase.selectAll()
        self.phrase.setFocus()

    def _done(self, output):
        if isValid(self) and not self._finished and self._busy:
            if self._chat_key and not _valid_key(self._chat_key):
                self.reject()
                return
            self.output = output
            self.accept()


def _operate(parent, language, *, path=None, **kwargs):
    source = None
    if path:
        try:
            source = (path, capture_target(path))
        except (OSError, ValueError):
            QMessageBox.warning(parent, 'Dark Message', tr('Не удалось открыть файл. Проверьте доступ и размер.', language))
            return None
    dialog = DarkMessageDialog(parent, language, source=source, **kwargs)
    try:
        if dialog.exec() == QDialog.DialogCode.Accepted and isValid(dialog):
            return dialog.output
    finally:
        if isValid(dialog):
            dialog.output = None
            dialog.deleteLater()
    return None


def compose(parent, language, recipient, path=None):
    return _operate(parent, language, recipient=recipient, path=path)


def read_message(parent, language, text):
    result = _operate(parent, language, encrypted_text=text)
    if result is None or not isValid(parent):
        return
    dialog = QDialog(parent)
    dialog.setWindowTitle('Dark Message')
    layout = QVBoxLayout(dialog)
    view = QPlainTextEdit()
    view.setReadOnly(True)
    view.setPlainText(result)
    layout.addWidget(view)
    close = QPushButton(tr('Закрыть', language))
    close.clicked.connect(dialog.accept)
    layout.addWidget(close)
    dialog.exec()
    if isValid(dialog):
        view.clear()
        dialog.deleteLater()


def _valid_key(key):
    store, identity, revision, current = key
    return current() and store.snapshot(*identity).revision == revision


def read_file(parent, language, path=None, *, chat_key=None):
    if not path:
        path, _ = QFileDialog.getOpenFileName(parent, tr('Выберите файл', language),
                                               '', 'Dark Message (*.darkm)')
    if not path or not isValid(parent):
        return
    if chat_key and not _valid_key(chat_key):
        return
    options = {'chat_key': chat_key} if chat_key else {}
    result = _operate(parent, language, path=path, **options)
    if result is None or not isValid(parent):
        return
    name, data = result
    destination, _ = QFileDialog.getSaveFileName(
        parent, tr('Сохранить расшифрованный файл', language), name, tr('Все файлы (*)', language))
    if not destination or not isValid(parent) or (chat_key and not _valid_key(chat_key)):
        return
    try:
        expected = capture_target(destination)
        if expected.exists and Path(destination).samefile(path):
            QMessageBox.warning(parent, 'Dark Message',
                                tr('Выберите другой путь, чтобы сохранить исходный файл .darkm.', language))
            return
        run_async(save_document, destination, expected, data,
                  on_done=lambda _: isValid(parent) and QMessageBox.information(
                      parent, 'Dark Message', tr('Файл сохранён.', language)),
                  on_error=lambda _: isValid(parent) and QMessageBox.warning(
                      parent, 'Dark Message', tr('Не удалось сохранить файл.', language)))
    except (OSError, ValueError, RuntimeError):
        QMessageBox.warning(parent, 'Dark Message', tr('Не удалось сохранить файл.', language))
