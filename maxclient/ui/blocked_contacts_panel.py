"""First-page blocked contacts with explicit, confirmed block/unblock actions."""
from __future__ import annotations

from PySide6.QtCore import Qt, Signal
from PySide6.QtWidgets import QHBoxLayout, QListWidget, QListWidgetItem, QPushButton, QVBoxLayout, QWidget
from shiboken6 import isValid

from . import async_runner
from .management_widgets import apply_panel_theme, confirm_action, is_identity, label


_NOT_STARTED = object()


def _capture_session(service):
    try:
        return service.session.my_user_id, service._history_read_context()
    except (AttributeError, ValueError, RuntimeError):
        return None


def _current(service, binding):
    if binding is None:
        return False
    try:
        service._require_history_context(binding[1])
        return binding[0] == service.session.my_user_id
    except (AttributeError, ValueError, RuntimeError):
        return False


def run_async(method, *args, service, binding, on_done, on_error):
    """Recheck the captured login in the worker, without touching the widget."""
    def work():
        if not _current(service, binding):
            return _NOT_STARTED
        return method(*args)

    return async_runner.run_async(work, on_done=on_done, on_error=on_error)


def contact_name(contact):
    names = contact.get('names') if isinstance(contact, dict) else None
    if not isinstance(names, list):
        return None
    # Both are real server name records. Prefer the user's custom label.
    ordered = sorted((record for record in names if isinstance(record, dict)),
                     key=lambda record: {'CUSTOM': 0, 'ONEME': 1}.get(record.get('type'), 2))
    for record in ordered:
        value = record.get('name')
        if isinstance(value, str) and value:
            return value
        parts = [record.get(key) for key in ('firstName', 'lastName')]
        value = ' '.join(part for part in parts if isinstance(part, str) and part)
        if value:
            return value
    return None


def _block_snapshot(value):
    if (not isinstance(value, dict) or not isinstance(value.get('contacts'), list)
            or value.get('pagination') != 'first_page_only'
            or type(value.get('from')) is not int or value['from'] != 0
            or type(value.get('count')) is not int or value['count'] != 100):
        raise ValueError('Invalid block snapshot')
    ids = []
    for contact in value['contacts']:
        if (not isinstance(contact, dict) or not is_identity(contact.get('id'))
                or not isinstance(contact.get('names'), list)):
            raise ValueError('Invalid blocked contact')
        ids.append(contact['id'])
    if len(set(ids)) != len(ids):
        raise ValueError('Duplicate contact identities')
    return value


class BlockedContactsPanel(QWidget):
    blocked_changed = Signal(object)  # Actual first-page read, never an optimistic row.

    def __init__(self, service, parent=None):
        super().__init__(parent)
        self.service = service
        self._busy = self._loaded = self._read_ok = self._refresh_queued = False
        self._binding = None
        self._pending = None
        self._unresolved = {}
        self._records = {}
        layout = QVBoxLayout(self)
        layout.setContentsMargins(0, 0, 0, 0)
        layout.setSpacing(14)
        self.status = label('Обновите список заблокированных контактов.', secondary=True)
        layout.addWidget(self.status)
        self.items = QListWidget()
        self.items.setMinimumHeight(220)
        self.items.setAccessibleName('Заблокированные контакты · первая страница')
        self.items.currentItemChanged.connect(lambda _current, _old: self._apply_enabled())
        layout.addWidget(self.items)
        layout.addWidget(label('Показана первая страница списка MAX. Отсутствие контакта на этой странице '
                               'не подтверждает, что он разблокирован.', secondary=True))
        buttons = QHBoxLayout()
        self.refresh_button = QPushButton('Обновить')
        self.refresh_button.clicked.connect(self.refresh)
        buttons.addWidget(self.refresh_button)
        self.unblock_button = QPushButton('Разблокировать')
        self.unblock_button.clicked.connect(self._unblock_selected)
        buttons.addWidget(self.unblock_button)
        layout.addLayout(buttons)
        self._apply_enabled()
        self.apply_theme()

    def apply_theme(self, theme=None):
        apply_panel_theme(self, theme)

    def ensure_loaded(self):
        if not self._loaded or not _current(self.service, self._binding):
            self.refresh()

    def _expire(self):
        self._binding = self._pending = None
        self._busy = self._loaded = self._read_ok = self._refresh_queued = False
        self._records.clear()
        self.items.clear()
        self.status.setText('Сессия изменилась. Обновите список заблокированных контактов.')
        self._apply_enabled()

    def _schedule(self, method, *args, binding, on_done, on_error, write=None):
        self._binding = binding
        self._busy = True
        self._apply_enabled()

        def deliver(callback, result):
            if not isValid(self):
                return
            if result is _NOT_STARTED and write is not None:
                key = write['owner'], write['id']
                if self._unresolved.get(key) is write:
                    del self._unresolved[key]
            if self._binding is not binding:
                return
            if result is _NOT_STARTED or not _current(self.service, binding):
                self._expire()
                return
            callback(result)

        run_async(method, *args, service=self.service, binding=binding,
                  on_done=lambda result: deliver(on_done, result),
                  on_error=lambda error: deliver(on_error, error))

    def refresh(self):
        if self._binding is not None and not _current(self.service, self._binding):
            self._expire()
        if self._busy:
            self._refresh_queued = True
            return
        binding = _capture_session(self.service)
        if binding is None:
            self._expire()
            return
        self.status.setText('Загрузка контактов…')
        self._schedule(self.service.list_blocked_contacts, binding=binding,
                       on_done=self._read_done, on_error=self._read_error)

    def _read_done(self, result, *, check_target=True):
        try:
            snapshot = _block_snapshot(result)
        except ValueError:
            self._read_error('invalid snapshot')
            return
        # Never rebind an in-flight read or write to a replacement login.
        current = self.items.currentItem() if _current(self.service, self._binding) else None
        if not self._busy:
            self._binding = _capture_session(self.service)
        if not _current(self.service, self._binding):
            self._expire()
            return
        selected = current.data(Qt.ItemDataRole.UserRole) if current is not None else None
        self._records = {contact['id']: contact for contact in snapshot['contacts']}
        self.items.blockSignals(True)
        self.items.clear()
        for identity, contact in self._records.items():
            item = QListWidgetItem(contact_name(contact) or 'Имя не передано MAX')
            item.setData(Qt.ItemDataRole.UserRole, identity)
            self.items.addItem(item)
            if identity == selected:
                self.items.setCurrentItem(item)
        self.items.blockSignals(False)
        self._loaded = self._read_ok = True
        self.blocked_changed.emit(snapshot)
        if not isValid(self):
            return
        if not _current(self.service, self._binding):
            self._expire()
            return
        owner = self._binding[0]
        targets = [key for key in self._unresolved if key[0] == owner]
        if targets and check_target:
            # One read per refresh. Prefer the selected row, otherwise rotate
            # through unresolved targets even when absent from the first page.
            key = (owner, selected) if (owner, selected) in self._unresolved else targets[0]
            self._pending = self._unresolved.pop(key)
            self._unresolved[key] = self._pending
            self.status.setText('Проверка результата действия…')
            self._schedule(self.service.get_contact_block_status, self._pending['id'], binding=self._binding,
                           on_done=self._target_done, on_error=self._target_error)
            return
        self._busy = False
        self.status.setText('Изменение ещё не подтверждено. Повтор отключён.' if targets
                            else f'Показано контактов: {len(self._records)}.' if self._records
                            else 'На этой странице контактов нет.')
        self._apply_enabled()
        self._drain_refresh()

    def _read_error(self, _error):
        self._busy = self._read_ok = False
        self._refresh_queued = False
        self.status.setText('Не удалось загрузить список. Попробуйте обновить позже.')
        self._apply_enabled()

    def _target_done(self, result):
        pending = self._pending
        if (pending is None or pending['owner'] != self.service.session.my_user_id or not isinstance(result, dict) or not is_identity(result.get('contactId'))
                or result['contactId'] != pending['id']
                or type(result.get('blocked')) is not bool
                or not isinstance(result.get('contact'), dict)
                or not is_identity(result['contact'].get('id')) or result['contact']['id'] != pending['id']):
            self._target_error('invalid status')
            return
        self._busy = False
        conflict = pending['blocked'] is False and pending['id'] in self._records
        if result['blocked'] is pending['blocked'] and not conflict:
            self._unresolved.pop((pending['owner'], pending['id']), None)
            self._pending = None
            self.status.setText('Контакт заблокирован.' if result['blocked'] else 'Контакт разблокирован.')
        else:
            self.status.setText('MAX пока не подтвердил запрошенное изменение. Повтор отключён.')
        self._apply_enabled()
        self._drain_refresh()

    def _target_error(self, _error):
        self._busy = False
        self.status.setText('Список обновлён, но результат действия не подтверждён. Повтор отключён.')
        self._apply_enabled()
        self._drain_refresh()

    def _apply_enabled(self):
        self.refresh_button.setEnabled(not self._busy)
        self.items.setEnabled(not self._busy)
        selected = self.items.currentItem()
        self.unblock_button.setEnabled(self._read_ok and not self._busy and selected is not None
                                       and _current(self.service, self._binding)
                                       and not self._waiting(selected.data(Qt.ItemDataRole.UserRole)))

    def _waiting(self, identity):
        check = getattr(self.service, 'has_pending_contact_write', None)
        return (self.service.session.my_user_id, identity) in self._unresolved or (callable(check) and check(identity) is True)

    def request_block(self, contact_id, display_name=None):
        """Root calls this only for a contact ID explicitly selected from real data."""
        if self._binding is not None and not _current(self.service, self._binding):
            self._expire()
        if not is_identity(contact_id) or self._busy or self._waiting(contact_id):
            return False
        return self._confirm_and_write(contact_id, True, display_name)

    def _unblock_selected(self):
        if self.unblock_button.isEnabled():
            identity = self.items.currentItem().data(Qt.ItemDataRole.UserRole)
            self._confirm_and_write(identity, False, contact_name(self._records[identity]))

    def _confirm_and_write(self, identity, blocked, display_name):
        binding = _capture_session(self.service) if blocked else self._binding
        if not _current(self.service, binding):
            self._expire()
            return False
        if not isinstance(display_name, str) or not display_name:
            display_name = contact_name(self._records.get(identity)) or f'контакт без имени (ID {identity})'
        owner = binding[0]
        verb = 'Заблокировать' if blocked else 'Разблокировать'
        accepted = confirm_action(self, verb + ' контакт?', verb + ' контакт «' + display_name + '»?')
        if not isValid(self) or (not blocked and self._binding is not binding):
            return False
        if not _current(self.service, binding):
            self._expire()
            return False
        if not accepted or self._busy or self._waiting(identity):
            return False
        self._pending = {'owner': owner, 'id': identity, 'blocked': blocked}
        self._unresolved[owner, identity] = self._pending
        self.status.setText('Сохранение…')
        method = self.service.block_contact if blocked else self.service.unblock_contact
        self._schedule(method, identity, binding=binding, on_done=self._write_done,
                       on_error=self._write_error, write=self._pending)
        return True

    def _write_done(self, result):
        pending = self._pending
        if (pending is None or pending['owner'] != self.service.session.my_user_id or not isinstance(result, dict)
                or not (result.get('accepted') is True or (result.get('accepted') is False
                        and result.get('unchanged') is True and result.get('pending') is False))
                or type(result.get('pending')) is not bool or not is_identity(result.get('contactId'))
                or result['contactId'] != pending['id']
                or (not result['pending'] and result.get('blocked') is not pending['blocked'])):
            self._write_error('invalid result')
            return
        try:
            snapshot = _block_snapshot(result.get('snapshot'))
        except ValueError:
            self._write_error('invalid snapshot')
            return
        conflict = not pending['blocked'] and any(row['id'] == pending['id'] for row in snapshot['contacts'])
        if not result['pending'] and not conflict:
            self._unresolved.pop((pending['owner'], pending['id']), None)
            self._pending = None
        self._read_done(snapshot, check_target=False)
        if isValid(self) and self._read_ok and self._pending is None and not self._busy:
            self.status.setText('Контакт заблокирован.' if pending['blocked'] else 'Контакт разблокирован.')

    def _write_error(self, _error):
        self._busy = False
        self.status.setText('Результат действия не подтверждён. Обновите список; повтор отключён.')
        self._apply_enabled()
        self._drain_refresh()

    def _drain_refresh(self):
        if self._refresh_queued:
            self._refresh_queued = False
            self.refresh()
