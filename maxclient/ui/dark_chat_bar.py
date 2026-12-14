"""Chat-scoped Dark Message controls. Plaintext stays out of Message and Store."""
from __future__ import annotations

import hmac
import os

from PySide6.QtCore import Qt, QTimer
from PySide6.QtWidgets import QFrame, QLabel, QPushButton, QHBoxLayout, QMessageBox
from shiboken6 import isValid

from ..core.dark_chats import DarkChats, DarkState
from ..core.dark_message import decrypt_text
from ..core.i18n import tr
from .async_runner import run_async


def _reveal(store, identity, revision, packet):
    return decrypt_text(packet, store.phrase(*identity, revision))


class DarkChatBar(QFrame):
    """This widget never changes policy implicitly, even on a failed unlock."""
    def __init__(self, view):
        super().__init__(view)
        self.view = view
        self._ordinary_hints = view.input.inputMethodHints()
        self.store = getattr(view.service, 'dark_chats', None)
        if not isinstance(self.store, DarkChats):
            self.store = None
        self.identity = None
        self.state = DarkState()
        self._busy = False
        self._drafts = {}
        self._session = os.urandom(32)
        self._timer = QTimer(self)
        self._timer.setSingleShot(True)
        self._timer.timeout.connect(self._read_next)
        if self.store:
            self._monitor = QTimer(self)
            self._monitor.timeout.connect(self.sync)
            self._monitor.start(500)
        view.scroll.verticalScrollBar().valueChanged.connect(self.schedule)
        self.hide()
        row = QHBoxLayout(self)
        row.setContentsMargins(14, 3, 14, 3)
        row.setSpacing(10)
        self.switch = QPushButton()
        self.switch.setMinimumHeight(30)
        self.switch.clicked.connect(self.configure)
        row.addWidget(self.switch)
        self.hint = QLabel()
        self.hint.setWordWrap(True)
        row.addWidget(self.hint, 1)

    def options(self):
        return {'dark_revision': self.state.revision} if self.identity else {}

    def valid(self):
        if not self.identity:
            return self.store is None
        view = self.view
        return (view.chat is not None and (view.service.my_id, view.chat.id) == self.identity
                and self.store.snapshot(*self.identity) == self.state and not self.state.error)

    def writable(self):
        if self.valid() and (not self.state.enabled or self.state.unlocked):
            return True
        QMessageBox.warning(self, 'Dark Message', 'Проверьте настройки и разблокируйте этот чат.')
        return False

    def read_key(self):
        if self.state.unlocked and self.valid():
            captured = self.identity
            return (self.store, captured, self.state.revision,
                    lambda: isValid(self) and self.identity == captured and self.valid())
        return None

    def _draft_key(self, identity, state):
        # Ephemeral local drafts, scoped to the exact phrase even after a rotation.
        secret = self.store.phrase(*identity, state.revision)
        return hmac.digest(self._session, repr(identity).encode() + b'\0' + secret.encode(), 'sha256')

    def recover(self, identity, state, text, *, replace=False):
        from cryptography.hazmat.primitives.ciphers.aead import AESGCM
        key = self._draft_key(identity, state)
        tag = hmac.digest(key, b'id', 'sha256')
        if not replace and tag in self._drafts:
            return
        if text:
            nonce = os.urandom(12)
            self._drafts[tag] = (nonce, AESGCM(key).encrypt(nonce, text.encode(), b'draft'))
        else:
            self._drafts.pop(tag, None)

    def save_draft(self):
        view = self.view
        if view.chat is None:
            return
        if not self.state.enabled:
            view._drafts[view.chat.id] = view.input.toPlainText()
        elif self.state.unlocked and self.valid():
            self.recover(self.identity, self.state, view.input.toPlainText(), replace=True)

    def has_drafts(self):
        return bool(self._drafts or (self.state.enabled and self.identity
                                     and self.view._drafts.get(self.identity[1], '').strip()))

    def reset_account(self):
        self._drafts.clear()
        self._session = os.urandom(32)
        if self.store:
            self.store.lock_all()

    def bind(self):
        view = self.view
        chat = view.chat
        self.identity = None
        self.state = DarkState()
        if chat is not None and self.store is not None:
            owner = view.service.my_id
            try:
                self.state = self.store.snapshot(owner, chat.id)
                self.identity = (owner, chat.id)
            except ValueError:
                self.state = DarkState(enabled=True, error=True)
        self.refresh()
        if chat is None:
            return
        if not self.state.enabled:
            value = view._drafts.get(chat.id, '')
        else:
            value = ''
            if self.state.unlocked:
                from cryptography.hazmat.primitives.ciphers.aead import AESGCM
                key = self._draft_key(self.identity, self.state)
                saved = self._drafts.pop(hmac.digest(key, b'id', 'sha256'), None)
                if saved:
                    value = AESGCM(key).decrypt(*saved, b'draft').decode()
        view.input.setPlainText(value)

    def refresh(self):
        view = self.view
        state = self.state
        protected = state.enabled
        locked = protected and not state.unlocked
        self.setVisible(self.store is not None and view.chat is not None
                        and (protected or not view.chat.is_channel) and view._voice_target is None)
        if self.store is None:
            return
        self.switch.setEnabled(not state.error)
        self.switch.setText('Dark Message   ' + ('Блокировка' if locked else '●  Вкл' if protected else '○  Выкл'))
        self.switch.setAccessibleName('Настроить шифрование Dark Message')
        self.switch.setToolTip('Настроить пароль этого чата')
        color, bg = (('#704309', '#ffe6b2') if locked else
                     ('#154a39', '#c5f4d9') if protected else ('#425573', '#e7ecf5'))
        self.switch.setStyleSheet(f'QPushButton {{color:{color}; background:{bg};'
                                  'border-radius: 9px; padding: 4px 10px; font-weight:600;}')
        self.hint.setText('Настройки недоступны. Отправка остановлена.' if state.error else
                          'Нажмите Dark Message, чтобы разблокировать чат' if locked else
                          'Текст и файлы шифруются на этом устройстве' if protected else
                          'Без шифрования Dark Message')
        hints = self._ordinary_hints
        if protected:
            hints |= Qt.InputMethodHint.ImhSensitiveData | Qt.InputMethodHint.ImhNoPredictiveText
        view.input.setInputMethodHints(hints)
        view.input.setReadOnly(locked)
        view.input.setPlaceholderText('Чат заблокирован' if locked else 'Зашифрованное сообщение…'
                                      if protected else view._message_tr('Написать сообщение…'))
        view.send_btn.setEnabled(not locked)
        view.attach_btn.setEnabled(not locked)
        view.voice_btn.setEnabled(not protected)
        view._reply_last_shortcut.setEnabled(not protected)
        for button, original, title in (
                (view.send_btn, 'Отправить', 'Зашифровать и отправить'),
                (view.voice_btn, 'Записать голосовое сообщение', 'Голосовые недоступны в режиме Dark Message'),
                (view.attach_btn, 'Прикрепить фото, видео или файл', 'Зашифровать файл без подписи')):
            label = title if protected else tr(original, view._message_action_language())
            button.setToolTip(label)
            button.setAccessibleName(label)
        self.schedule()

    def configure(self):
        from .dark_chat_settings import configure_dark_chat
        view = self.view
        target = view.chat_metadata_binding()
        if target is None or not self.valid() or not self.identity:
            QMessageBox.warning(self, 'Dark Message', 'Откройте чат заново после подключения.')
            return
        if view._active_sends or view._voice_target is not None:
            QMessageBox.information(self, 'Dark Message', 'Сначала завершите запись или отправку.')
            return
        self.save_draft()
        before = self.state
        identity = self.identity

        def current():
            return (isValid(view) and view.chat_metadata_binding_current(target)
                    and identity == self.identity and self.state == before)
        configure_dark_chat(view, self.store, *identity, view.chat.display, view.chat.is_group, current)
        if isValid(self) and self.identity == identity:
            if self.store.snapshot(*identity) == before and before.unlocked:
                self.recover(identity, before, '', replace=True)
            else:
                self.sync()

    def sync(self):
        if not self.identity:
            return
        view = self.view
        if self.identity[0] != view.service.my_id:
            self.reset_account()
            view.show_placeholder()
            return
        if self.store.snapshot(*self.identity) == self.state:
            return
        view._message_menu_generation += 1
        for menu in tuple(view._message_action_menus):
            if isValid(menu):
                menu.close()
        view._set_reply_target(None)
        view.history_search.clear()
        self.bind()
        for row in view._rows:
            self.decorate(row['bubble'], row['msg'])

    def lock_all(self):
        if self.store:
            try:
                self.save_draft()
            finally:
                self.store.lock_all()
                self.sync()

    def decorate(self, bubble, msg):
        label = bubble.findChild(QLabel, 'MessageText')
        if label is None:
            return
        was_packet = getattr(bubble, '_dark_packet', None)
        if was_packet and not self.state.enabled:
            from .message_links import set_literal_message_text
            set_literal_message_text(label, msg.display_text, link_color=bubble._link_color)
        bubble._dark_packet = None
        bubble._dark_plain = None
        bubble._dark_tried = False
        bubble._dark_status = ''
        if self.state.enabled:
            text = ''.join((msg.display_text or '').split())
            if 62 <= len(text) <= 4096 and text.startswith(('AQE', 'AQF', 'AQG', 'AQH')):
                bubble._dark_packet = text
                label.setTextFormat(Qt.TextFormat.PlainText)
                label.setText('Зашифрованное сообщение')
                self.schedule()
            else:
                bubble._dark_status = 'Без шифрования'
        bubble._footer.setText(bubble._footer_text())

    def schedule(self, *_):
        if self.state.unlocked and not self._busy and not self._timer.isActive():
            self._timer.start(30)

    def _read_next(self):
        # Limit expensive password derivations to one visible packet at a time.
        if self._busy or not self.state.unlocked or not self.valid() or not self.isVisible():
            return
        for row in reversed(self.view._rows):
            bubble = row['bubble']
            if (getattr(bubble, '_dark_packet', None) and not bubble._dark_tried
                    and not bubble.visibleRegion().isEmpty()):
                self._decrypt(bubble)
                return

    def _decrypt(self, bubble):
        identity, rev, packet = self.identity, self.state.revision, bubble._dark_packet
        self._busy = bubble._dark_tried = True

        def finish(text=None):
            if not isValid(self):
                return
            self._busy = False
            if (isValid(bubble) and self.identity == identity and self.state.revision == rev
                    and self.valid() and bubble._dark_packet == packet
                    and any(r['bubble'] is bubble for r in self.view._rows)):
                label = bubble.findChild(QLabel, 'MessageText')
                bubble._dark_plain = text
                label.setTextFormat(Qt.TextFormat.PlainText)
                label.setText(text if text is not None else 'Не удалось расшифровать. Проверьте пароль.')
                label.setMinimumHeight(0)
                label.updateGeometry()
                bubble._dark_status = 'Dark Message' if text is not None else 'Не расшифровано'
                bubble._footer.setText(bubble._footer_text())
            self.schedule()
        try:
            run_async(_reveal, self.store, identity, rev, packet,
                      on_done=finish, on_error=lambda _: finish())
        except RuntimeError:
            finish()
