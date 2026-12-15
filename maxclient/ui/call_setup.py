"""Optional, user-initiated setup. No recipient, media, session or auto-redial."""
from PySide6.QtCore import Qt
from PySide6.QtWidgets import QDialog, QHBoxLayout, QLabel, QPushButton, QVBoxLayout
from shiboken6 import isValid

from ..core.call_assets import calls_assets_available, sdk_directory, shell_available
from ..core.call_download import install_call_sdk
from .async_runner import run_async


def _install():
    install_call_sdk(sdk_directory())
    if not calls_assets_available():
        raise ValueError('invalid modules')


class CallSetup(QDialog):
    def __init__(self, parent):
        super().__init__(parent)
        self.setWindowTitle('Звонки через MAX')
        self.setWindowModality(Qt.WindowModality.ApplicationModal)
        self.setMinimumWidth(425)
        layout = QVBoxLayout(self)
        layout.setContentsMargins(20, 18, 20, 18)
        layout.setSpacing(16)
        self.status = QLabel('Для звонков MAXIM загрузит с web.max.ru два файла (около 665 КБ) '
                             'и проверит их по SHA-256. Установка не начнёт звонок и не включит микрофон или камеру.')
        self.status.setWordWrap(True)
        self.status.setTextFormat(Qt.TextFormat.PlainText)
        layout.addWidget(self.status)
        row = QHBoxLayout()
        row.addStretch()
        self.cancel = QPushButton('Отмена')
        self.cancel.clicked.connect(self.reject)
        self.cancel.setDefault(True)
        row.addWidget(self.cancel)
        self.install = QPushButton('Загрузить')
        self.install.setAutoDefault(False)
        self.install.clicked.connect(self._start)
        row.addWidget(self.install)
        layout.addLayout(row)
        self.working = False

    def _start(self):
        if self.working:
            return
        if not shell_available():
            self.status.setText('Не хватает файлов MAXIM. Распакуйте весь архив программы.')
            self.install.hide()
            return
        self.working = True
        self.install.setEnabled(False)
        self.cancel.setEnabled(False)
        self.status.setText('Загружаем и проверяем файлы звонков…')
        run_async(_install, on_done=self._done, on_error=self._failed)

    def reject(self):
        if not self.working:
            super().reject()

    def _done(self, _):
        if not isValid(self):
            return
        self.working = False
        self.install.hide()
        self.status.setText('Звонки подключены. В личном чате нажмите трубку или камеру и подтвердите вызов.')
        self.cancel.setText('Готово')
        self.cancel.setEnabled(True)

    def _failed(self, _):
        if not isValid(self):
            return
        self.working = False
        self.status.setText('Не удалось загрузить или проверить файлы MAX. Проверьте подключение к web.max.ru '
                            'и доступ к папке профиля. Если ошибка повторится, проверьте обновления MAXIM.')
        self.install.setText('Повторить')
        self.install.setEnabled(True)
        self.cancel.setEnabled(True)


def show_call_setup(parent):
    dialog = CallSetup(parent)
    dialog.exec()
    if isValid(dialog):
        dialog.deleteLater()
