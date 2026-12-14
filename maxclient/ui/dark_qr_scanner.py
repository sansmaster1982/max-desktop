"""Local QR import for a single Dark Message chat. Never follow decoded URLs."""
from __future__ import annotations

from collections.abc import Callable
from time import monotonic

from PySide6.QtCore import QEvent, QFile, QIODevice, Qt, QTimer
from PySide6.QtGui import QImage, QImageReader, QPixmap
from PySide6.QtMultimedia import QCamera, QMediaCaptureSession, QMediaDevices, QVideoSink
from PySide6.QtWidgets import (
    QComboBox, QDialog, QFileDialog, QHBoxLayout, QLabel, QPushButton, QSizePolicy, QVBoxLayout,
)
from shiboken6 import isValid
import zxingcpp

from ..core.dark_chat_qr import validate_chat_qr


_MAX_SIDE = 1280
_MAX_FILE_BYTES = 12 * 1024 * 1024
_NO_CAMERA = 'Камера не найдена. Выберите файл PNG или JPEG.'
_CAMERA_HINT = 'Поместите один QR-код чата Dark Message целиком в кадр.'
_CAMERA_ERROR = 'Камера недоступна. Проверьте разрешения или откройте изображение.'


def _valid_size(size):
    return (0 < size.width() <= 8192 and 0 < size.height() <= 8192
            and size.width() * size.height() <= 16_000_000)


def read_chat_qr_image(image: QImage) -> str | None:
    """Accept only a single, structurally valid QR envelope. PIN entry is separate."""
    if image.isNull() or not _valid_size(image.size()):
        return None
    if max(image.width(), image.height()) > _MAX_SIDE:
        image = image.scaled(_MAX_SIDE, _MAX_SIDE, Qt.AspectRatioMode.KeepAspectRatio,
                             Qt.TransformationMode.SmoothTransformation)
    try:
        codes = zxingcpp.read_barcodes(image.convertToFormat(QImage.Format.Format_Grayscale8),
                                       formats=zxingcpp.BarcodeFormat.QRCode)
        if len(codes) != 1:
            return None
        text = codes[0].bytes.decode('ascii')
        validate_chat_qr(text)
        return text
    except (ValueError, TypeError, RuntimeError):
        return None


def read_chat_qr_file(path: str) -> str | None:
    """Bound the file and pixel count before decoding, and allow only PNG/JPEG."""
    if not path or path.replace('\\', '/').startswith('//') or '://' in path:
        return None
    source = QFile(path)
    if not source.open(QIODevice.OpenModeFlag.ReadOnly):
        return None
    try:
        if not 0 < source.size() <= _MAX_FILE_BYTES:
            return None
        header = bytes(source.peek(8))
        if header == b'\x89PNG\r\n\x1a\n':
            kind = b'png'
        elif header.startswith(b'\xff\xd8\xff'):
            kind = b'jpeg'
        else:
            return None
        reader = QImageReader(source, kind)
        reader.setAutoDetectImageFormat(False)
        size = reader.size()
        if not _valid_size(size):
            return None
        if max(size.width(), size.height()) > _MAX_SIDE:
            reader.setScaledSize(size.scaled(_MAX_SIDE, _MAX_SIDE, Qt.AspectRatioMode.KeepAspectRatio))
        return read_chat_qr_image(reader.read())
    finally:
        source.close()


class DarkQrScannerDialog(QDialog):
    def __init__(self, parent, current: Callable[[], bool]):
        super().__init__(parent)
        self._current = current
        self._closed = False
        self._autostart = True
        self._picker = None
        self._camera = self._session = self._sink = None
        self.output = None
        self.setWindowTitle('Dark Message')
        self.setWindowModality(Qt.WindowModality.WindowModal)
        self.setFixedWidth(480)
        layout = QVBoxLayout(self)
        layout.setContentsMargins(24, 20, 24, 20)
        layout.setSpacing(12)
        title = QLabel('Сканировать QR-код чата')
        title.setObjectName('AppTitle')
        layout.addWidget(title)
        hint = QLabel('Покажите камере QR-код чата из Dark Message или откройте изображение кода. '
                      'Затем введите PIN из 6 цифр.')
        hint.setWordWrap(True)
        layout.addWidget(hint)

        self._devices = QMediaDevices.videoInputs()
        camera_row = QHBoxLayout()
        self.cameras = QComboBox()
        self.cameras.setAccessibleName('Камера')
        self.cameras.setSizePolicy(QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Fixed)
        for index, device in enumerate(self._devices):
            self.cameras.addItem(device.description() or f'Камера {index + 1}')
            if device.isDefault():
                self.cameras.setCurrentIndex(index)
        self.cameras.setVisible(bool(self._devices))
        self.cameras.currentIndexChanged.connect(self._switch_camera)
        camera_row.addWidget(self.cameras, 1)
        self.toggle = QPushButton('Включить')
        self.toggle.setAutoDefault(False)
        self.toggle.setVisible(bool(self._devices))
        self.toggle.clicked.connect(self._toggle_camera)
        camera_row.addWidget(self.toggle)
        layout.addLayout(camera_row)
        self.preview = QLabel()
        self.preview.setAccessibleName('Изображение с камеры')
        self.preview.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.preview.setSizePolicy(QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Fixed)
        self.preview.setFixedHeight(260)
        self.preview.setStyleSheet('background: #111318; color: #FFFFFF; border-radius: 10px;')
        self.preview.setVisible(bool(self._devices))
        layout.addWidget(self.preview)
        self.notice = QLabel()
        self.notice.setTextFormat(Qt.TextFormat.PlainText)
        self.notice.setWordWrap(True)
        layout.addWidget(self.notice)
        row = QHBoxLayout()
        cancel = QPushButton('Отмена')
        cancel.setObjectName('Ghost')
        cancel.setAutoDefault(False)
        cancel.clicked.connect(self.reject)
        row.addWidget(cancel)
        row.addStretch()
        self.choose = QPushButton('Открыть файл…')
        self.choose.setObjectName('Primary')
        self.choose.setAutoDefault(False)
        self.choose.clicked.connect(self._open_file)
        row.addWidget(self.choose)
        layout.addLayout(row)
        self._notice(_CAMERA_HINT if self._devices else _NO_CAMERA)

        if isinstance(parent, QDialog):
            parent.finished.connect(self.reject)
        self.finished.connect(self._clear)
        # Poll the latest frame only. Slow decodes never build up a queue of camera frames.
        self._timer = QTimer(self)
        self._timer.timeout.connect(self._tick)
        self._timer.start(125)

    def _notice(self, message):
        self.notice.setText(message)
        self.layout().activate()
        self.setFixedHeight(self.layout().totalHeightForWidth(self.width()))

    def _check_scope(self):
        if self._closed or not isValid(self):
            return False
        try:
            if self._current():
                return True
        except (AttributeError, RuntimeError, ValueError):
            pass
        self.reject()
        return False

    def event(self, event):
        if (event.type() in (QEvent.Type.WindowDeactivate, QEvent.Type.Hide)
                and (getattr(self, '_camera', None) is not None or getattr(self, '_autostart', False))):
            self._stop()
        return super().event(event)

    def _toggle_camera(self):
        if self._camera is None:
            self._start()
        else:
            self._stop()

    def _switch_camera(self):
        if self._camera is not None:
            self._stop()
            self._start()

    def _start(self):
        self._autostart = False
        if (not self._check_scope() or not self.isActiveWindow() or not self.isVisible()
                or self._picker is not None or not self._devices):
            return
        device = self._devices[self.cameras.currentIndex()]
        self._notice(_CAMERA_HINT)
        self.toggle.setText('Выключить')
        self.preview.setText('Запуск камеры…')
        self._session = QMediaCaptureSession(self)
        self._sink = QVideoSink(self._session)
        self._camera = QCamera(device, self._session)
        self._session.setVideoSink(self._sink)
        self._session.setCamera(self._camera)
        self._deadline = monotonic() + 8
        self._camera.start()

    def _stop(self, message=_CAMERA_HINT):
        self._autostart = False
        if self._camera is not None:
            self._camera.stop()
            self._session.setCamera(None)
            self._session.setVideoSink(None)
            self._session.deleteLater()
            self._camera = self._session = self._sink = None
        self.preview.setText('Камера выключена')
        self._notice(message if self._devices else _NO_CAMERA)
        self.toggle.setText('Включить')

    def _tick(self):
        if not self._check_scope():
            return
        if not self.isVisible() or not self.isActiveWindow() or self.isMinimized():
            if self._camera is not None:
                self._stop()
            return
        if self._autostart:
            self._start()
        if self._camera is None:
            return
        if self._camera.error() != QCamera.Error.NoError:
            self._stop(_CAMERA_ERROR)
            return
        frame = self._sink.videoFrame()
        if not frame.isValid() or not _valid_size(frame.size()):
            if monotonic() >= self._deadline:
                self._stop(_CAMERA_ERROR)
            return
        image = frame.toImage()
        if image.isNull():
            self._stop(_CAMERA_ERROR)
            return
        self._deadline = monotonic() + 8
        self.preview.setPixmap(QPixmap.fromImage(image.scaled(
            self.preview.size(), Qt.AspectRatioMode.KeepAspectRatio, Qt.TransformationMode.SmoothTransformation)))
        text = read_chat_qr_image(image)
        if text and self._check_scope():
            self.output = text
            self.accept()

    def _open_file(self):
        if self._picker is not None or not self._check_scope():
            return
        self._stop()
        self._picker = QFileDialog(self, 'Открыть QR-код чата', '', 'Изображения (*.png *.jpg *.jpeg)')
        self._picker.setFileMode(QFileDialog.FileMode.ExistingFile)
        self._picker.finished.connect(self._file_selected)
        self._picker.open()

    def _file_selected(self, result):
        picker, self._picker = self._picker, None
        if picker is None:
            return
        paths = picker.selectedFiles() if result == QDialog.DialogCode.Accepted and not self._closed else []
        picker.deleteLater()
        if not self._check_scope() or not paths:
            return
        text = read_chat_qr_file(paths[0])
        if not self._check_scope():
            return
        if text:
            self.output = text
            self.accept()
        else:
            self._notice('Не удалось прочитать QR-код чата Dark Message. Выберите PNG или JPEG до 12 МБ и 16 Мп.')

    def _clear(self):
        if self._closed:
            return
        self._closed = True
        self._timer.stop()
        self._stop()
        if self._picker is not None:
            self._picker.reject()


def scan_chat_qr(parent, current: Callable[[], bool]) -> str | None:
    if not current():
        return None
    dialog = DarkQrScannerDialog(parent, current)
    try:
        if dialog.exec() == QDialog.DialogCode.Accepted and isValid(dialog) and current():
            return dialog.output
    finally:
        if isValid(dialog):
            dialog._clear()
            dialog.output = None
            dialog.deleteLater()
    return None
