"""Local Dark Message settings for one account and one chat. No transport."""
from __future__ import annotations

from collections.abc import Callable
import secrets

from PySide6.QtCore import QEvent, Qt, QTimer
from PySide6.QtWidgets import (
    QCheckBox, QDialog, QFileDialog, QHBoxLayout, QLabel, QLineEdit, QMessageBox, QPushButton,
    QSizePolicy, QStackedWidget, QVBoxLayout, QWidget,
)
from shiboken6 import isValid


def _label(text, name=''):
    label = QLabel()
    label.setTextFormat(Qt.TextFormat.PlainText)
    label.setWordWrap(True)
    label.setObjectName(name)
    label.setText(text)
    return label


def _button(text, action=None, name=''):
    button = QPushButton(text)
    button.setAutoDefault(False)
    button.setObjectName(name)
    if action is not None:
        button.clicked.connect(action)
    return button


def _password(prompt):
    field = QLineEdit()
    field.setEchoMode(QLineEdit.EchoMode.Password)
    field.setPlaceholderText(prompt)
    field.setAccessibleName(prompt)
    field.setMinimumHeight(38)
    return field


class DarkChatSettingsDialog(QDialog):
    def __init__(self, parent, store, owner, chat_id, title, is_group, current):
        super().__init__(parent)
        self._store = store
        self._key = owner, chat_id
        self._title = title
        self._current = current
        self._state = store.snapshot(*self._key)
        self._group = is_group
        self._closed = False
        self._needs_reveal = False
        self.phrase = self.confirm = self.code = None
        self.setWindowTitle('Dark Message')
        self.setMinimumWidth(460)
        self.setWindowModality(Qt.WindowModality.WindowModal)
        self._layout = QVBoxLayout(self)
        self._layout.setContentsMargins(24, 20, 24, 20)
        self._layout.setSpacing(10)
        self.heading = _label('', 'AppTitle')
        self._layout.addWidget(self.heading)
        chat = _label('', 'FieldLabel')
        name = ('Группа' if is_group else 'Чат') + '  ·  ' + ' '.join(title.split())
        chat.setText(chat.fontMetrics().elidedText(name, Qt.TextElideMode.ElideRight, 400))
        self._layout.addWidget(chat)
        self._layout.addSpacing(4)
        self._page = None
        self.notice = _label('')
        self.notice.hide()
        self._layout.addWidget(self.notice)
        if self._state.error:
            body = self._start_page('Настройки недоступны')
            body.addWidget(_label('Не удалось прочитать настройки Dark Message. Отправка заблокирована.'))
            body.addWidget(_button('Закрыть', self.reject))
        elif self._state.unlocked:
            self._settings()
        else:
            self._form()
        self._watch = QTimer(self)
        self._watch.timeout.connect(self._check_scope)
        self._watch.start(300)
        self.finished.connect(self._clear)
        self._fit()

    def _fit(self):
        self._layout.activate()
        width = max(480, self._layout.minimumSize().width())
        self.setFixedSize(width, self._layout.totalHeightForWidth(width))

    def _start_page(self, title):
        self.heading.setText(title)
        self.notice.hide()
        if self._page is not None:
            self._page.hide()
        self._page = QWidget()
        self._layout.insertWidget(self._layout.indexOf(self.notice), self._page)
        QTimer.singleShot(0, self, self._fit)
        body = QVBoxLayout(self._page)
        body.setContentsMargins(0, 0, 0, 0)
        body.setSpacing(12)
        return body

    def _settings(self):
        body = self._start_page('Шифрование включено')
        body.addWidget(_label('MAXIM шифрует исходящие сообщения и файлы в этом чате на этом ПК.'))
        self.code = _label('Код сверки    ' + self._state.fingerprint)
        self.code.setStyleSheet('font-size: 18px; font-weight: 600; padding: 5px 0;')
        body.addWidget(self.code)
        body.addWidget(_label('Сравните код с кодом в MAXIM или Dark Message у собеседника. '
                              'Сделайте это лично или по другому каналу связи.'))
        if self._group:
            body.addWidget(_label('Если участник вышел, смените пароль для новых сообщений.'))
        body.addWidget(_label('Пароль сохранён для вашей учётной записи Windows.'
                              if self._state.remembered else 'После блокировки потребуется снова ввести пароль.'))
        self._qr_buttons(body, unlocked=True)
        row = QHBoxLayout()
        self.change = _button('Сменить пароль', self._form)
        self.lock_button = _button('Заблокировать', lambda: self._apply(self._store.lock))
        row.addWidget(self.change)
        row.addWidget(self.lock_button)
        body.addLayout(row)
        self.disable_button = _button('Выключить', self._confirm_disable, 'Danger')
        self._footer(body, self.disable_button, _button('Готово', self.reject, 'Primary'))

    def _confirm_disable(self):
        body = self._start_page('Выключить шифрование?')
        body.addWidget(_label('Новые сообщения и файлы будут отправляться без шифрования Dark Message. '
                              'MAXIM забудет пароль этого чата. Для чтения старых сообщений сохраните его отдельно.'))
        self.submit = _button('Выключить шифрование', lambda: self._apply(self._store.disable), 'Danger')
        cancel = _button('Отмена', self.reject)
        self._footer(body, cancel, self.submit)
        cancel.setDefault(True)
        cancel.setFocus()

    @staticmethod
    def _footer(body, left, right):
        row = QHBoxLayout()
        row.addWidget(left)
        row.addStretch()
        row.addWidget(right)
        body.addSpacing(4)
        body.addLayout(row)

    def _form(self):
        unlocking = self._state.enabled and not self._state.unlocked
        if unlocking:
            body = self._start_page('Отправка заблокирована')
            body.addWidget(_label('Чтобы читать и отправлять сообщения, введите пароль этого чата.'))
            if self._state.remembered:
                self.resume_button = _button('Использовать сохранённый пароль',
                                             lambda: self._apply(self._store.resume))
                body.addWidget(self.resume_button)
        else:
            body = self._start_page('Смена пароля' if self._state.enabled else 'Шифрование для этого чата')
            if self._state.enabled:
                body.addWidget(_label('Для чтения старых сообщений понадобится прежний пароль. Сохраните его отдельно.'))
            else:
                body.addWidget(_label('MAXIM будет шифровать исходящие сообщения и файлы в этом чате на этом ПК.'))
            body.addWidget(_label('Введите пароль, создайте новый или отсканируйте QR-код из Dark Message.'))
            if self._group:
                body.addWidget(_label('Если участник вышел, смените пароль для новых сообщений.'))
            top = QHBoxLayout()
            top.addWidget(_label('Длинный уникальный пароль'))
            self.generate = _button('Сгенерировать', self._generate)
            top.addWidget(self.generate)
            body.addLayout(top)

        row = QHBoxLayout()
        self.phrase = _password('Пароль чата')
        # Never change the editor's echo mode. The temporary preview cannot
        # be selected, dragged or copied using the editor's context menu.
        self.preview = _label('')
        self.preview.setWordWrap(False)
        self.preview.setSizePolicy(QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Preferred)
        self.preview.setStyleSheet('font-family: Consolas, monospace; font-size: 16px;')
        self._stack = QStackedWidget()
        self._stack.setFixedHeight(40)
        self._stack.addWidget(self.phrase)
        self._stack.addWidget(self.preview)
        row.addWidget(self._stack, 1)
        self.reveal = _button('Показать')
        self.reveal.setToolTip('Удерживайте, чтобы увидеть пароль')
        self.reveal.pressed.connect(self._show_password)
        self.reveal.released.connect(self._hide_password)
        row.addWidget(self.reveal)
        body.addLayout(row)
        if not unlocking:
            self.confirm = _password('Повторите пароль')
            body.addWidget(self.confirm)
            self.spaces = QCheckBox('Сохранить пробелы по краям пароля')
            body.addWidget(self.spaces)
            self.spaces.toggled.connect(self._validate)
            self.remember = QCheckBox('Запомнить на этом ПК')
            body.addWidget(self.remember)
            body.addWidget(_label('Сохранённый пароль будет доступен в вашей учётной записи Windows.', 'FieldLabel'))
            self.confirm.textChanged.connect(self._validate)
        self._qr_buttons(body, unlocking=unlocking)
        caption = 'Разблокировать' if unlocking else 'Сменить пароль' if self._state.enabled else 'Включить'
        self.submit = _button(caption, self._submit, 'Primary')
        self._footer(body, _button('Отмена', self.reject, 'Ghost'), self.submit)
        self.submit.setDefault(True)
        self.phrase.textChanged.connect(self._edited)
        self._edited()
        self.phrase.setFocus()

    def _qr_buttons(self, body, *, unlocking=False, unlocked=False):
        row = QHBoxLayout()
        if not unlocking:
            self.show_qr = _button('Показать QR-код', self._show_qr)
            row.addWidget(self.show_qr)
        self.scan_qr = _button('Сканировать QR-код', self._scan_qr)
        row.addWidget(self.scan_qr)
        if not unlocked:
            self.qr_file = _button('Из файла…', self._qr_from_file)
            row.addWidget(self.qr_file)
        body.addLayout(row)

    def _show_qr(self):
        from .dark_qr_exchange import show_chat_qr
        if not self._check_scope():
            return
        if self.phrase is None:
            try:
                phrase = self._store.phrase(*self._key, self._state.revision)
            except ValueError:
                self.reject()
                return
        else:
            phrase = self.phrase.text()
            if not phrase.strip() or not self.confirm or phrase != self.confirm.text():
                self._notice('Сгенерируйте пароль или введите его дважды, затем откройте QR-код.')
                return
        if len(phrase.encode('utf-8')) > 128:
            self._notice('Для QR-кода нужен пароль до 128 байт в UTF-8.')
            return
        viewed = show_chat_qr(self, self._check_scope, self._title, phrase)
        if viewed and self._check_scope() and self.phrase is not None and self.phrase.text() == phrase:
            self._needs_reveal = False
            self._validate()
            self._notice('После импорта на телефоне подтвердите пароль в этом окне.')

    def _scan_qr(self):
        from .dark_qr_scanner import scan_chat_qr
        self._import_qr(scan_chat_qr(self, self._check_scope))

    def _qr_from_file(self):
        from .dark_qr_scanner import read_chat_qr_file
        if not self._check_scope():
            return
        path, _ = QFileDialog.getOpenFileName(self, 'QR-код чата Dark Message', '', 'Изображения (*.png *.jpg *.jpeg)')
        if path and self._check_scope():
            packet = read_chat_qr_file(path)
            if not packet:
                self._notice('В изображении не найден QR-код чата Dark Message.')
                return
            self._import_qr(packet)

    def _import_qr(self, packet):
        from .dark_qr_exchange import open_chat_qr
        if not packet or not self._check_scope():
            return
        try:
            pair = open_chat_qr(self, self._check_scope, packet)
        except ValueError:
            self._notice('Проверьте QR-код чата Dark Message.')
            return
        if not pair or not self._check_scope():
            return
        name, phrase = pair
        if self.phrase is None:
            self._form()
        self.phrase.setText(phrase)
        self._needs_reveal = False
        if self.confirm is not None:
            self.confirm.setText(phrase)
            self.remember.setChecked(False)
        self._validate()
        source = f'«{name}»' if name else 'без названия'
        self._notice(f'Пароль из QR-кода {source}. Проверьте выбранный чат и нажмите «{self.submit.text()}».')
        self._fit()

    def _edited(self):
        self._needs_reveal = False
        if self.confirm is not None:
            text = self.phrase.text()
            self.spaces.setChecked(False)
            spaced = bool(text.strip()) and text != text.strip()
            if self.spaces.isHidden() == spaced:
                self.spaces.setVisible(spaced)
                self._fit()
        self._validate()

    def _validate(self):
        if not self.notice.isHidden():
            self.notice.hide()
            self._fit()
        ready = bool(self.phrase.text().strip())
        self.reveal.setEnabled(ready)
        if self.confirm is not None:
            ready &= bool(self.confirm.text()) and (self.spaces.isHidden() or self.spaces.isChecked())
        self.submit.setEnabled(ready and not self._needs_reveal)

    def _generate(self):
        password = secrets.token_urlsafe(16)
        self.phrase.setText(password)
        self.confirm.setText(password)
        self._needs_reveal = True
        self._validate()
        self._notice('Удерживайте «Показать» и запишите пароль или перенесите его по QR-коду.')

    def _show_password(self):
        if self._check_scope():
            self.preview.setText(self.phrase.text())
            self._stack.setCurrentWidget(self.preview)
            if self._needs_reveal:
                self._needs_reveal = False
                self.submit.setEnabled(bool(self.confirm.text()))

    def _hide_password(self):
        self.preview.clear()
        self._stack.setCurrentWidget(self.phrase)

    def event(self, event):
        if event.type() == QEvent.Type.WindowDeactivate and getattr(self, 'preview', None) is not None:
            self._hide_password()
        return super().event(event)

    def _notice(self, text):
        self.notice.setText(text)
        self.notice.show()
        self._fit()

    def _submit(self):
        if not self.submit.isEnabled():
            return
        phrase = self.phrase.text()
        if self.confirm is None:
            self._apply(self._store.unlock, phrase)
        elif phrase != self.confirm.text():
            self._notice('Пароли не совпадают. Повторите ввод.')
            self.confirm.selectAll()
            self.confirm.setFocus()
        else:
            self._apply(self._store.enable, phrase, remember=self.remember.isChecked())

    def _check_scope(self):
        if self._closed:
            return False
        try:
            if self._current() and self._store.snapshot(*self._key).revision == self._state.revision:
                return True
        except (AttributeError, RuntimeError, ValueError):
            pass
        self.reject()
        return False

    def _apply(self, operation, *args, **kwargs):
        if not self._check_scope():
            return
        try:
            operation(*self._key, *args, **kwargs)
        except ValueError as error:
            # DarkChats exposes only fixed, user-facing validation messages.
            self._notice(str(error))
            return
        self.accept()

    def _clear(self):
        if self._closed:
            return
        self._closed = True
        self._watch.stop()
        if self.phrase is not None:
            self._hide_password()
        for field in (self.phrase, self.confirm, self.code):
            if field is not None:
                field.setText('')


def configure_dark_chat(parent, store, owner: int, chat_id: int, title: str,
                        is_group: bool, current: Callable[[], bool]) -> None:
    if not current():
        return
    try:
        dialog = DarkChatSettingsDialog(parent, store, owner, chat_id, title, is_group, current)
    except ValueError:
        QMessageBox.warning(parent, 'Dark Message', 'Не удалось открыть настройки шифрования.')
        return
    try:
        dialog.exec()
    finally:
        if isValid(dialog):
            dialog._clear()
            dialog.deleteLater()
