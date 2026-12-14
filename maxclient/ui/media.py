"""Медиа: запись голосовых (QMediaRecorder) и просмотр фото/видео/аудио.

QtMultimedia подключается лениво. Если PySide6-Addons не установлен,
MULTIMEDIA_AVAILABLE=False: запись голоса отключается, видео/аудио открываются
во внешнем приложении, фото показываются через QPixmap (мультимедиа не нужно).
"""
from __future__ import annotations

import os
import time
import tempfile
from typing import Optional

from PySide6.QtCore import QByteArray, QUrl, Qt, QTimer, Signal, QObject
from PySide6.QtGui import QDesktopServices, QPixmap
from PySide6.QtWidgets import (
    QDialog,
    QHBoxLayout,
    QLabel,
    QPushButton,
    QSlider,
    QVBoxLayout,
    QWidget,
)

from ..core.config import Settings
from ..core.i18n import tr
from ..core.models import Attach
from .async_runner import run_async
from .widgets.common import fmt_duration

try:
    from PySide6.QtMultimedia import (
        QAudioBuffer,
        QAudioBufferInput,
        QAudioSource,
        QMediaDevices,
        QMediaFormat,
        QAudioDecoder,
        QAudioFormat,
        QAudioOutput,
        QMediaCaptureSession,
        QMediaPlayer,
        QMediaRecorder,
    )
    from PySide6.QtMultimediaWidgets import QVideoWidget
    try:
        from PySide6.QtMultimedia import QtAudio as Audio
    except ImportError:  # PySide6 6.8
        from PySide6.QtMultimedia import QAudio as Audio

    MULTIMEDIA_AVAILABLE = True
except Exception:  # noqa: BLE001
    MULTIMEDIA_AVAILABLE = False


# ───────────────────────── voice recorder ─────────────────────────

MIC_OFF = 'В записи нет звука. По данным Windows, микрофон заглушён. Проверьте значок микрофона рядом с громкостью входа и запишите сообщение заново.'
ENCODE_SILENT = 'На входе был сигнал, но запись получилась без звука. Попробуйте записать сообщение заново.'
_SAMPLE_FLOOR = 3  # signed 16-bit PCM
_SIGNAL_MS = 10
NO_SOUND = 'В записи нет звука. Проверьте микрофон и запишите сообщение заново.'
INPUT_LOST = 'Микрофон стал недоступен. Проверьте подключение и запишите сообщение заново.'
CHECK_FAILED = 'Не удалось проверить звук. Запишите сообщение заново.'


def _windows_capture_muted() -> bool:
    """Read the Windows default recording endpoint. Never unmute a device.

    This is used only to explain a silent output, never to block the start.
    """
    if os.name != 'nt':
        return False
    import ctypes as c
    import uuid

    def guid(value):
        return c.create_string_buffer(uuid.UUID(value).bytes_le)

    def invoke(obj, index, *args):
        table = c.cast(obj, c.POINTER(c.POINTER(c.c_void_p)))[0]
        fn = c.WINFUNCTYPE(c.HRESULT, c.c_void_p, *map(type, args))
        return fn(table[index])(obj, *args)

    objects = [c.c_void_p() for _ in range(3)]
    enumerator, endpoint, volume = objects
    initialized = False
    try:
        ole = c.OleDLL('ole32')
        ole.CoInitialize(None)
        initialized = True
        ole.CoCreateInstance(guid('BCDE0395-E52F-467C-8E3D-C4579291692E'), None, 1,
                             guid('A95664D2-9614-4F35-A746-DE8DB63617E6'), c.byref(enumerator))
        # IMMDeviceEnumerator.GetDefaultAudioEndpoint(eCapture, eMultimedia)
        invoke(enumerator, 4, c.c_uint(1), c.c_uint(1), c.pointer(endpoint))
        # IMMDevice.Activate(IID_IAudioEndpointVolume)
        invoke(endpoint, 3, guid('5CDF2C82-841E-4546-9722-0CF74078229A'), c.c_uint(23),
               c.c_void_p(), c.pointer(volume))
        muted = c.c_int()
        invoke(volume, 15, c.pointer(muted))  # GetMute
        return bool(muted.value)
    except (OSError, ValueError, AttributeError):
        return False
    finally:
        for obj in reversed(objects):
            if obj.value:
                invoke(obj, 2)  # IUnknown.Release
        if initialized:
            ole.CoUninitialize()


def _discard_recording(path, identity=None, retries=5):
    """Qt's Windows encoder/decoder can retain the file handle past stop()."""
    try:
        current = os.stat(path, follow_symlinks=False)
        if identity is not None and not os.path.samestat(identity, current):
            return
        os.unlink(path)
    except PermissionError:
        if retries and identity is not None:
            QTimer.singleShot(100, lambda: _discard_recording(path, identity, retries - 1))
    except OSError:
        pass


if MULTIMEDIA_AVAILABLE:

    class VoiceCheck(QObject):
        """Decode local recorder output without playing it or retaining audio."""
        result = Signal(str)

        def __init__(self, parent=None):
            super().__init__(parent)
            self._decoder = QAudioDecoder(self)
            self._done = False
            self._samples = 0
            self._signal = 0
            self._timeout = QTimer(self)
            self._timeout.setSingleShot(True)
            self._timeout.timeout.connect(self._fail)
            self._decoder.bufferReady.connect(self._read)
            self._decoder.finished.connect(self._finished)
            self._decoder.error.connect(self._fail)

        def start(self, path):
            fmt = QAudioFormat()
            fmt.setSampleRate(16000)
            fmt.setChannelCount(1)
            fmt.setSampleFormat(QAudioFormat.SampleFormat.Int16)
            self._decoder.setAudioFormat(fmt)
            self._decoder.setSource(QUrl.fromLocalFile(path))
            self._timeout.start(15000)
            self._decoder.start()

        def _read(self):
            if self._done:
                return
            buf = self._decoder.read()
            if not buf.isValid() or buf.format().sampleFormat() != QAudioFormat.SampleFormat.Int16:
                self._fail()
                return
            samples = memoryview(buf.constData()).cast('B').cast('h')
            self._samples += len(samples)
            # Allow quiet speech. Ignore quantisation noise and isolated clicks.
            self._signal += sum(abs(value) > _SAMPLE_FLOOR for value in samples)
            if self._signal >= 16000 * _SIGNAL_MS // 1000:
                self._finish('')

        def _finished(self):
            self._finish(NO_SOUND if self._samples else CHECK_FAILED)

        def _fail(self, *_args):
            self._finish(CHECK_FAILED)

        def _finish(self, reason):
            if self._done:
                return
            self._done = True
            self._timeout.stop()
            # Do not stop/destroy the backend inside its bufferReady/finished signal.
            QTimer.singleShot(0, self, lambda: self._notify(reason))

        def abort(self):
            self._done = True
            self._timeout.stop()
            if self._decoder.isDecoding():
                self._decoder.stop()
            self._decoder.setSource(QUrl())
            self.deleteLater()

        def _notify(self, reason):
            if self._decoder.isDecoding():
                self._decoder.stop()
            # A modal warning runs a nested event loop. Release the Windows
            # file handle before the receiver tries to remove a silent take.
            self._decoder.setSource(QUrl())
            # The receiver can dispose of the recorder on completion. Keep
            # ownership of the decoder until this signal has unwound.
            self.setParent(None)
            self.result.emit(reason)
            self.deleteLater()

    class VoiceRecorder(QObject):
        """Single input stream for the waveform, duration and AAC encoder.

        The system mute bit is only a diagnostic after decoding a silent file.
        Neither this class nor the meter changes the Windows microphone state.
        """
        recorded = Signal(str, int)
        cancelled = Signal()
        level = Signal(float)
        quiet = Signal(bool)
        paused = Signal(bool)

        def __init__(self, settings: Settings) -> None:
            super().__init__()
            self._settings = settings
            self._devices = QMediaDevices(self)
            self._devices.audioInputsChanged.connect(
                self._check_input, Qt.ConnectionType.QueuedConnection)
            self._session = QMediaCaptureSession(self)
            # Qt 6.11's FFmpeg backend negotiates from the first real buffer.
            self._input = QAudioBufferInput(self)
            self._session.setAudioBufferInput(self._input)
            self._recorder = QMediaRecorder(self)
            self._session.setRecorder(self._recorder)
            media = QMediaFormat(QMediaFormat.FileFormat.Mpeg4Audio)
            media.setAudioCodec(QMediaFormat.AudioCodec.AAC)
            self._recorder.setMediaFormat(media)
            self._recorder.setAudioBitRate(64000)
            self._recorder.setAudioChannelCount(1)
            self._recorder.recorderStateChanged.connect(self._on_state)
            self._recorder.errorOccurred.connect(self._on_error, Qt.ConnectionType.QueuedConnection)
            self._tick = QTimer(self)
            self._tick.setInterval(40)
            self._tick.timeout.connect(self._pump)
            self._finalize_timeout = QTimer(self)
            self._finalize_timeout.setSingleShot(True)
            self._finalize_timeout.setInterval(10000)
            self._finalize_timeout.timeout.connect(self._on_error)
            self._source = self._io = self._checking = None
            self._pending = bytearray()
            self._out_path = ''
            self.failure_reason = ''
            self._recording = self._paused = self._sending = False
            self._encoding = False
            self._frames = 0
            self._signal_frames = 0
            self.input_name = ''

        def is_recording(self) -> bool:
            return self._recording

        @staticmethod
        def _format_for(device):
            preferred = device.preferredFormat()
            # Capture the device's native PCM. Let the encoder mix down to
            # mono instead of asking the driver to convert a microphone array.
            if (preferred.isValid() and preferred.channelCount() in (1, 2)
                    and device.isFormatSupported(preferred)):
                return preferred
            for channels in (1, 2):
                for rate in dict.fromkeys((48000, preferred.sampleRate(), 44100, 16000)):
                    fmt = QAudioFormat()
                    fmt.setSampleRate(rate)
                    fmt.setChannelCount(channels)
                    fmt.setSampleFormat(QAudioFormat.SampleFormat.Int16)
                    if device.isFormatSupported(fmt):
                        return fmt
            return preferred

        def start(self) -> None:
            if self._out_path:
                return
            self.failure_reason = ''
            self._frames = 0
            self._signal_frames = 0
            self.input_name = ''
            self._pending.clear()
            try:
                self._device = QMediaDevices.defaultAudioInput()
                self.input_name = self._device.description()
                self._format = self._format_for(self._device)
                if self._device.isNull() or not self._format.isValid():
                    self.cancelled.emit()
                    return
                folder = os.path.abspath(self._settings.download_dir or '.')
                os.makedirs(folder, exist_ok=True)
                with tempfile.NamedTemporaryFile(dir=folder, prefix='voice_', suffix='.m4a',
                                                 delete=False) as stream:
                    self._identity = os.stat(stream.name, follow_symlinks=False)
                    self._out_path = self._owned = stream.name
                self._recorder.setOutputLocation(QUrl.fromLocalFile(self._out_path))
                self._recording = True
                self._start_source()
            except (OSError, RuntimeError, ValueError):
                if self._out_path:
                    self._on_error()
                else:
                    self.cancelled.emit()

        def _input_lost(self):
            self.failure_reason = INPUT_LOST
            self._on_error()

        def _source_failed(self):
            try:
                return (self._source.state() == Audio.State.StoppedState
                        or self._source.error() in (Audio.Error.OpenError,
                                                     Audio.Error.IOError,
                                                     Audio.Error.FatalError))
            except RuntimeError:
                return True

        def _check_input(self):
            # Changing the default is harmless while our original endpoint
            # still exists. Never resume on an implicit fallback microphone.
            if not self._recording:
                return
            selected = self._device.id()
            current = QMediaDevices.defaultAudioInput()
            if not current.isNull() and current.id() == selected:
                return
            if not any(device.id() == selected for device in QMediaDevices.audioInputs()):
                self._input_lost()

        def _start_source(self):
            self._source = QAudioSource(self._device, self._format, self)
            self._source.setBufferSize(self._format.bytesForDuration(500_000))
            self._io = self._source.start()
            if self._io is None:
                self._input_lost()
                return
            self._last_data = self._last_progress = self._last_sound = time.monotonic()
            self._tick.start()

        def _stop_source(self):
            source, self._source, self._io = self._source, None, None
            if source is not None:
                try:
                    source.stop()
                    source.deleteLater()
                except RuntimeError:
                    # The native object can already be gone on device loss.
                    pass

        def _drain_source(self):
            self._pump()
            # A final read may return buffered PCM and report an error at
            # the same time. After pause/send there is no next read to catch
            # it, and audioInputsChanged may still be queued.
            if not self._recording:
                return
            if self._source is not None and self._source_failed():
                self._input_lost()
                return
            self._check_input()

        def pause(self):
            """A second close attempt must never resume the microphone."""
            if self._recording and not self._paused:
                self.toggle_pause()

        def toggle_pause(self):
            if not self._recording:
                return
            if self._paused:
                self._check_input()
                if not self._recording:
                    return
                try:
                    self._start_source()
                except RuntimeError:
                    self._input_lost()
            else:
                self._drain_source()
                self._stop_source()
            if self._recording:
                self._paused = not self._paused
                self.paused.emit(self._paused)

        def _peak(self, pcm):
            code, scale = {
                QAudioFormat.SampleFormat.Int16: ('h', 32768),
                QAudioFormat.SampleFormat.Int32: ('i', 2147483648),
                QAudioFormat.SampleFormat.Float: ('f', 1),
                QAudioFormat.SampleFormat.UInt8: ('B', 128),
            }[self._format.sampleFormat()]
            values = memoryview(pcm).cast(code)
            channels = self._format.channelCount()
            midpoint = 128 if code == 'B' else 0
            # Meter the mono signal that the final check listens to. Neither
            # quantisation noise nor one isolated peak should animate the bar.
            if channels > 1:
                values = [sum(values[i:i+channels]) / channels
                          for i in range(0, len(values), channels)]
            floor = _SAMPLE_FLOOR * scale / 32768
            peak = max(max(values) - midpoint, midpoint - min(values))
            if peak <= floor:
                return 0.
            active = sum(abs(v - midpoint) > floor for v in values)
            required = self._format.sampleRate() * _SIGNAL_MS // 1000
            if active < min(required, max(2, len(values) // 4)):
                return 0.
            self._signal_frames += active
            if self._signal_frames < required:
                return 0.
            return min(1., peak / scale)

        def _pump(self):
            if not self._out_path or not (self._recording or self._sending):
                return
            now = time.monotonic()
            fmt = self._format
            if self._io is not None:
                try:
                    # A disconnected source can still have readable, older PCM.
                    # Check the backend before handing it to the encoder.
                    if self._source_failed():
                        self._input_lost()
                        return
                    pcm = bytes(self._io.readAll())
                except RuntimeError:
                    self._input_lost()
                    return
                if pcm:
                    self._last_data = now
                    if not self._pending:
                        self._last_progress = now
                    self._pending.extend(pcm)
                    # The input device returns complete frames in normal use.
                    usable = len(pcm) - len(pcm) % fmt.bytesPerFrame()
                    if usable:
                        peak = self._peak(pcm[:usable])
                        self.level.emit(peak)
                        if peak:
                            self._last_sound = now
                        self.quiet.emit(now - self._last_sound > 0.8)
                elif now - self._last_data > 4:
                    self._input_lost()
                    return

            # Retry encoder backpressure without losing or duplicating samples.
            size = len(self._pending) - len(self._pending) % fmt.bytesPerFrame()
            if size:
                if not self._encoding:
                    self._encoding = True
                    self._recorder.record()
                buf = QAudioBuffer(QByteArray(bytes(self._pending[:size])), fmt,
                                   fmt.durationForFrames(self._frames))
                if self._input.sendAudioBuffer(buf):
                    self._frames += buf.frameCount()
                    del self._pending[:size]
                elif now - self._last_progress > 3 or size > fmt.bytesForDuration(2_000_000):
                    self._on_error()
                    return
            if self._sending and len(self._pending) < fmt.bytesPerFrame():
                self._tick.stop()
                if not self._frames:
                    self._on_error()
                else:
                    self._finalize_timeout.start()
                    self._recorder.stop()

        def stop(self) -> None:
            """The send button is the only way to commit a recording."""
            if not self._recording:
                return
            self._drain_source()
            if not self._recording:
                return
            self._recording = self._paused = False
            self._sending = True
            self._stop_source()
            self._pump()

        def _on_state(self, state) -> None:
            if state != QMediaRecorder.RecorderState.StoppedState or not self._out_path:
                return
            self._finalize_timeout.stop()
            self._encoding = False
            if not self._sending or self._tick.isActive():
                self._on_error()
                return
            requested = self._out_path
            actual = self._recorder.actualLocation().toLocalFile() or requested
            duration = self._format.durationForFrames(self._frames) // 1000
            QTimer.singleShot(150, self, lambda: self._emit(requested, actual, duration))

        def cancel(self):
            path, self._out_path = self._out_path, ''
            self._finalize_timeout.stop()
            self._recording = self._paused = self._sending = False
            self._tick.stop()
            self._stop_source()
            if self._encoding:
                self._encoding = False
                self._recorder.stop()
            self._pending.clear()
            check, self._checking = self._checking, None
            if check is not None:
                check.abort()
            self.discard_file(path)

        def discard_file(self, path):
            # Only discard the unique file allocated by this recording.
            if path and os.path.normcase(path) == os.path.normcase(getattr(self, '_owned', '') or ''):
                _discard_recording(self._owned, self._identity)
                self._owned = None

        def _on_error(self, *_args) -> None:
            if self._out_path:
                self.cancel()
                self.cancelled.emit()

        def _emit(self, requested: str, path: str, duration: int) -> None:
            if requested != self._out_path or self._checking is not None:
                return
            try:
                ready = os.path.samefile(requested, path) and os.path.getsize(path) > 0
            except OSError:
                ready = False
            if not ready:
                self._on_error()
                return
            try:
                self._checking = check = VoiceCheck(self)
                check.result.connect(lambda reason: self._checked(requested, path, duration, reason)
                                     if self._checking is check else None)
                check.start(path)
            except RuntimeError:
                self._checked(requested, path, duration, CHECK_FAILED)

        def _checked(self, requested, path, duration, reason):
            if requested != self._out_path:
                return
            self._checking = None
            if reason:
                self.failure_reason = reason
                if reason == NO_SOUND and self._signal_frames and (
                        self._signal_frames * 1000 >= self._format.sampleRate() * _SIGNAL_MS):
                    self.failure_reason = ENCODE_SILENT
                elif (reason == NO_SOUND and getattr(self, '_device', None) is not None
                        and self._device.id() == QMediaDevices.defaultAudioInput().id()
                        and _windows_capture_muted()):
                    self.failure_reason = MIC_OFF
                self._on_error()
                return
            self._sending = False
            self._out_path = ''
            self.recorded.emit(path, duration)

else:  # заглушка
    VoiceRecorder = None  # type: ignore


# ───────────────────────── media viewer ─────────────────────────

class MediaViewer(QDialog):
    playback_started = Signal()

    def __init__(self, src: str, attach: Attach, settings: Settings, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self._src = src
        self._attach = attach
        self._settings = settings
        self._player = None
        self.setWindowTitle(attach.label)
        self.resize(820, 600)

        self._root = QVBoxLayout(self)
        self._root.setContentsMargins(0, 0, 0, 0)

        if attach.is_image:
            self._setup_image()
        elif MULTIMEDIA_AVAILABLE and (attach.is_video or attach.is_voice):
            self._setup_player()
        else:
            self._setup_external()

    # image — QPixmap, мультимедиа не требуется
    def _setup_image(self) -> None:
        self._img = QLabel("Загрузка…")
        self._img.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self._root.addWidget(self._img, 1)
        run_async(_fetch_bytes, self._src, on_done=self._on_image, on_error=self._on_img_err)

    def _on_image(self, data: bytes) -> None:
        pix = QPixmap()
        if data and pix.loadFromData(data):
            self._img.setPixmap(
                pix.scaled(
                    self.width() - 20, self.height() - 20,
                    Qt.AspectRatioMode.KeepAspectRatio,
                    Qt.TransformationMode.SmoothTransformation,
                )
            )
        else:
            self._on_img_err("не удалось декодировать изображение")

    def _on_img_err(self, message: str) -> None:
        self._img.setText(f"Не удалось загрузить: {message}")

    # video/audio — QMediaPlayer
    def _setup_player(self) -> None:
        self._started = False
        self._player = QMediaPlayer(self)
        self._audio_out = QAudioOutput(self)
        self._player.setAudioOutput(self._audio_out)

        if self._attach.is_video:
            self._video = QVideoWidget()
            self._player.setVideoOutput(self._video)
            self._root.addWidget(self._video, 1)
        else:
            icon = QLabel("🎤")
            icon.setStyleSheet("font-size:72px;")
            icon.setAlignment(Qt.AlignmentFlag.AlignCenter)
            self._root.addWidget(icon, 1)

        self._play_error = QLabel()
        self._play_error.setWordWrap(True)
        self._play_error.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self._play_error.hide()
        self._root.addWidget(self._play_error)
        controls = QWidget()
        row = QHBoxLayout(controls)
        row.setContentsMargins(14, 10, 14, 14)
        self._play_btn = QPushButton("⏸")
        self._play_btn.setObjectName("IconButton")
        self._play_btn.clicked.connect(self._toggle)
        row.addWidget(self._play_btn)

        self._slider = QSlider(Qt.Orientation.Horizontal)
        self._slider.sliderMoved.connect(self._player.setPosition)
        row.addWidget(self._slider, 1)

        self._time = QLabel("0:00")
        row.addWidget(self._time)
        self._root.addWidget(controls)

        self._player.positionChanged.connect(self._on_pos)
        self._player.durationChanged.connect(self._on_dur)
        self._player.playbackStateChanged.connect(self._on_play_state)
        self._player.errorOccurred.connect(self._on_play_error)
        self.finished.connect(self._stop_playback)

        self._player.setSource(_to_qurl(self._src))
        QTimer.singleShot(0, self, self._play_when_visible)

    def _play_when_visible(self):
        if self.isVisible():
            self._player.play()

    def _stop_playback(self, *_args):
        self._player.stop()

    def _on_play_error(self, *_args):
        self._play_error.setText(tr('Не удалось воспроизвести запись. Откройте её ещё раз.',
                                    self._settings.ui_language))
        self._play_error.show()

    def _toggle(self) -> None:
        if self._player is None:
            return
        if self._player.playbackState() == QMediaPlayer.PlaybackState.PlayingState:
            self._player.pause()
        else:
            self._player.play()

    def _on_pos(self, pos: int) -> None:
        self._slider.setValue(pos)
        self._time.setText(fmt_duration(pos))
        if (not self._started and pos > 0 and self.isVisible()
                and self._player.playbackState() == QMediaPlayer.PlaybackState.PlayingState
                and self._player.error() == QMediaPlayer.Error.NoError):
            self._started = True
            self.playback_started.emit()

    def _on_dur(self, dur: int) -> None:
        self._slider.setRange(0, dur)

    def _on_play_state(self, state) -> None:
        playing = state == QMediaPlayer.PlaybackState.PlayingState
        self._play_btn.setText("⏸" if playing else "▶")

    def _setup_external(self) -> None:
        box = QVBoxLayout()
        lbl = QLabel(
            "Для воспроизведения видео и голосовых установите PySide6-Addons.\n"
            "Можно открыть файл во внешнем приложении."
        )
        lbl.setWordWrap(True)
        lbl.setAlignment(Qt.AlignmentFlag.AlignCenter)
        btn = QPushButton("Открыть во внешнем приложении")
        btn.setObjectName("Primary")
        btn.clicked.connect(lambda: QDesktopServices.openUrl(_to_qurl(self._src)))
        wrap = QWidget()
        wrap.setLayout(box)
        box.addStretch(1)
        box.addWidget(lbl)
        box.addWidget(btn, 0, Qt.AlignmentFlag.AlignCenter)
        box.addStretch(1)
        self._root.addWidget(wrap, 1)

    def closeEvent(self, event) -> None:  # noqa: N802
        if self._player is not None:
            self._player.stop()
        super().closeEvent(event)


def _to_qurl(src: str) -> QUrl:
    if os.path.isfile(src):
        return QUrl.fromLocalFile(src)
    return QUrl(src)


def _fetch_bytes(src: str) -> bytes:
    if os.path.isfile(src):
        with open(src, "rb") as fh:
            return fh.read()
    import requests

    resp = requests.get(src, timeout=60)
    resp.raise_for_status()
    return resp.content
