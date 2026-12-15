"""Isolated public-SDK call window. Opening it performs no remote request/media capture."""
from __future__ import annotations

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import threading
from urllib.parse import urlsplit

from PySide6.QtCore import QEvent, QTimer, Qt, Signal, Slot
from .call_host import CallHost, CallView
from PySide6.QtWidgets import QHBoxLayout, QLabel, QMessageBox, QPushButton, QVBoxLayout, QWidget, QStackedWidget

from ..core.call_runtime import CallConfig, CallRuntime, CallRuntimeError


from ..core.call_assets import ASSETS, VENDOR, calls_assets_available, read_call_assets


def _ask_media(parent, device):
    box = QMessageBox(QMessageBox.Icon.Question, 'Звонок MAX',
                      f'Разрешить {device} для этого звонка?',
                      QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No, parent)
    box.button(QMessageBox.StandardButton.Yes).setText('Разрешить')
    box.button(QMessageBox.StandardButton.No).setText('Не разрешать')
    box.setDefaultButton(QMessageBox.StandardButton.No)
    box.setEscapeButton(QMessageBox.StandardButton.No)
    return box.exec() == QMessageBox.StandardButton.Yes


class _AssetsServer:
    def __init__(self):
        if not calls_assets_available():
            raise CallRuntimeError('Звонки не включены в публичную сборку MAXIM.')
        contents = read_call_assets()
        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                if self.headers.get('Host') != '127.0.0.1:' + str(self.server.server_port):
                    self.send_error(403)
                    return
                name = urlsplit(self.path).path.lstrip('/') or 'index.html'
                data = contents.get(name)
                if data is None:
                    self.send_error(404)
                    return
                self.send_response(200)
                self.send_header('Content-Type', 'text/html; charset=utf-8' if name.endswith('.html') else 'text/javascript; charset=utf-8')
                self.send_header('Content-Length', str(len(data)))
                self.send_header('Cache-Control', 'no-store')
                self.send_header('X-Content-Type-Options', 'nosniff')
                self.send_header('Content-Security-Policy',
                    "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; style-src 'unsafe-inline'; "
                    "media-src blob: 'self'; worker-src blob: 'self'; img-src 'self' data: blob:; "
                    "connect-src 'self' https: wss:; frame-ancestors 'none'; base-uri 'none'; form-action 'none'")
                self.send_header('Referrer-Policy', 'no-referrer')
                self.send_header('Cross-Origin-Resource-Policy', 'same-origin')
                self.end_headers()
                self.wfile.write(data)

            def log_message(self, *args):
                pass

        self.server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        self.server.daemon_threads = True
        self.url = f'http://127.0.0.1:{self.server.server_port}/index.html'
        self.origin = f'http://127.0.0.1:{self.server.server_port}'
        threading.Thread(target=self.server.serve_forever, name='max-call-assets', daemon=True).start()

    def close(self):
        if self.server is None:
            return
        owned, self.server = self.server, None
        def stop(server):
            server.shutdown()
            server.server_close()
        threading.Thread(target=stop, args=(owned,), daemon=True).start()


class CallWindow(QWidget):
    """Parent supplies a real scoped backend + source-derived CallConfig.

    Optional incoming must be a verified137 DTO (conversationId/vcp); contact_id
    and join_link are supplied by host UI, never accepted from JavaScript.
    """
    closure_unknown = Signal(str)
    checked = Signal(bool)
    _STAGES = {
        'stage_startup': ('Подготовка связи…', 'Не удалось запустить модуль звонков.'),
        'stage_authorize': ('Авторизация звонка в MAX…', 'Не удалось авторизовать звонок в MAX.'),
        'stage_call': ('Подключение к MAX…', 'MAX не подтвердил подключение.'),
        'stage_permissions': ('Проверка доступа к устройствам…', 'Нет доступа к микрофону или камере.'),
        'stage_media': ('Подключение звука и видео…', 'Не удалось подключить звук или видео.'),
    }

    def __init__(self, runtime: CallRuntime, config: CallConfig, *, contact_id=None,
                 incoming=None, incoming_video=False, join_link=None, title='Звонок MAX', parent=None,
                 prefer_video=False, check=False):
        super().__init__(parent)
        self.setAttribute(Qt.WidgetAttribute.WA_DeleteOnClose, True)
        self.runtime, self.config = runtime, config
        self.contact_id, self.incoming, self.join_link = contact_id, incoming, join_link
        self._prefer_video = prefer_video and not incoming
        self._started = self._finished = self._closing = self._ready = False
        self._ending = self._declining = self._active = self._camera_pending = False
        self._audio_pending = False
        self._seconds = 0
        self._timer = QTimer(self)
        self._timer.setInterval(1000)
        self._timer.timeout.connect(self._tick)
        self._force_dispose = False
        self._audio, self._video = True, False
        self._failure_message = ''
        self._stage = ''
        self._teardown_timer = QTimer(self)
        self._teardown_timer.setSingleShot(True)
        self._teardown_timer.setInterval(5000)
        self._teardown_timer.timeout.connect(self._teardown_timeout)
        self.setWindowTitle(title)
        # Keep the controls inside the main client area, above and below
        # the native child window used for WebView2 video.
        if parent is not None:
            self.setGeometry(parent.rect())
            parent.installEventFilter(self)
        else:
            self.resize(900, 650)
        self.setObjectName('CallPanel')
        self.setAttribute(Qt.WidgetAttribute.WA_StyledBackground, True)
        self.setFocusPolicy(Qt.FocusPolicy.StrongFocus)
        self.setStyleSheet("""
            #CallPanel, #CallPanel QStackedWidget, #CallPanel #cover {background:#111827;}
            #CallPanel QLabel {background:transparent;color:#ecf2ff; font-size:16px;}
            #CallPanel #caption {color:#a9bbd6; font-size:14px;}
            #CallPanel #person {font-size:29px; font-weight:600;}
            #CallPanel #initial {background:#4d51be; border-radius:42px; font-size:34px;}
            #CallPanel QPushButton {background:#29374c;color:white; padding:11px 18px;
                                    font-size:15px; font-weight:600; border:0; border-radius:12px;}
            #CallPanel QPushButton:hover {background:#3b5070;}
            #CallPanel #dial {background:#0b8557; min-width:130px;}
            #CallPanel #dial:hover {background:#0f9a68;}
            #CallPanel #stop {background:#bd3348;}
            #CallPanel #stop:hover {background:#db3f56;}
            #CallPanel QPushButton:disabled, #CallPanel #dial:disabled, #CallPanel #stop:disabled {
                background:#233046; color:#9eacc2;}
        """)
        layout = QVBoxLayout(self)
        layout.setContentsMargins(24, 20, 24, 30)
        layout.setSpacing(16)
        header = QHBoxLayout()
        caption = QLabel('Звонок через MAX  ·  Без шифрования Dark Message')
        caption.setObjectName('caption')
        header.addWidget(caption, 1)
        self.back = QPushButton('Закрыть')
        self.back.clicked.connect(self.close)
        header.addWidget(self.back)
        layout.addLayout(header)
        self.panel = QStackedWidget()
        cover = QWidget()
        cover.setObjectName('cover')
        preview = QVBoxLayout(cover)
        preview.addStretch()
        avatar = QLabel((title.strip()[:1] or '?').upper())
        avatar.setTextFormat(Qt.TextFormat.PlainText)
        avatar.setObjectName('initial')
        avatar.setFixedSize(84,84)
        avatar.setAlignment(Qt.AlignmentFlag.AlignCenter)
        preview.addWidget(avatar, 0, Qt.AlignmentFlag.AlignHCenter)
        preview.addSpacing(14)
        person = QLabel(title[:80])
        person.setTextFormat(Qt.TextFormat.PlainText)
        person.setObjectName('person')
        person.setWordWrap(True)
        person.setAlignment(Qt.AlignmentFlag.AlignCenter)
        preview.addWidget(person)
        preview.addStretch()
        self.panel.addWidget(cover)
        self.view = CallView(self.panel)
        self.panel.addWidget(self.view)
        layout.addWidget(self.panel, 1)
        self.status = QLabel('Подготовка окна звонка…')
        self.status.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.status.setWordWrap(True)
        self.status.setTextFormat(Qt.TextFormat.PlainText)
        layout.addWidget(self.status)
        row = QHBoxLayout()
        row.setSpacing(12)
        row.addStretch()
        self.audio_call = QPushButton('Ответить голосом' if incoming else 'Позвонить')
        self.video_call = QPushButton('Ответить с видео' if incoming else 'Видеозвонок')
        self.decline = QPushButton('Отклонить')
        self.mic = QPushButton('Выключить микрофон')
        self.camera = QPushButton('Включить камеру')
        self.hangup = QPushButton('Завершить')
        (self.video_call if self._prefer_video else self.audio_call).setObjectName('dial')
        self.hangup.setObjectName('stop')
        self.decline.setObjectName('stop')
        for button in (self.audio_call, self.video_call, self.decline, self.mic, self.camera, self.hangup):
            row.addWidget(button)
            button.setEnabled(False)
        row.addStretch()
        for control in (self.mic, self.camera, self.hangup):
            control.hide()
        layout.addLayout(row)
        self.video_call.setVisible(not incoming or bool(incoming_video))
        self.decline.setVisible(bool(incoming))
        self.audio_call.clicked.connect(lambda: self._start(False))
        self.video_call.clicked.connect(lambda: self._start(True))
        self.decline.clicked.connect(lambda: self._start(False, accept=False))
        self.mic.clicked.connect(self._toggle_audio)
        self.camera.clicked.connect(self._toggle_video)
        self.hangup.clicked.connect(self._end)
        self.runtime.event.connect(self._event)
        self.runtime.failure.connect(self._failure)
        self.runtime.idle.connect(self._maybe_close)
        self.gate = self._server = None
        self._check = check
        if not calls_assets_available():
            self.status.setText('Откройте раздел «Звонки» и подключите модуль MAX.')
            return
        try:
            self._public_config = config.public_dict()
            self._server = _AssetsServer()
        except Exception:
            self._server = None
            self.status.setText('Конфигурация или модуль звонков ещё не готовы.')
            return
        try:
            self.gate = CallHost(self.view, self._server.url, self.config.api_base_url, check)
        except Exception:
            self._server.close()
            self._server = None
            self.status.setText('Не удалось подготовить окно WebView2. Проверьте файлы MAXIM и папку временных файлов.')
            return
        self.runtime.origins.connect(self.gate.allow_origins)
        self.runtime.reply.connect(self.gate.reply)
        self.gate.message.connect(self._message)
        self.gate.permission.connect(self._permission)
        self.gate.failed.connect(self._renderer_lost)
        self.destroyed.connect(self._server.close)
        QTimer.singleShot(18000, self, self._startup_timeout)

    def _startup_timeout(self):
        if not self._ready and not self._finished and self._server:
            self._renderer_lost('timeout')

    @Slot(dict)
    def _message(self, data):
        if self._finished or self._server is None:
            return
        kind = data.get('type')
        if kind == 'checked' and self._check:
            self.checked.emit(data.get('ok') is True)
        elif kind == 'report' and isinstance(data.get('name'), str):
            name = data['name']
            if self._started or name in ('ready', 'error'):
                self.runtime.report(name, '{}')
        elif kind == 'rpc' and self._started and self.gate.armed and not self._check:
            ident, op, payload, generation = (data.get(k) for k in ('id', 'op', 'payload', 'generation'))
            if (all(isinstance(v, str) for v in (ident, op, payload)) and len(op) <= 64
                    and type(generation) is int and 0 < generation < 2**31):
                self.runtime.rpc(ident, op, payload, generation)

    def eventFilter(self, watched, event):
        if watched is self.parentWidget() and event.type() == QEvent.Type.Resize:
            self.setGeometry(watched.rect())
        return super().eventFilter(watched, event)

    def keyPressEvent(self, event):
        if event.key() == Qt.Key.Key_Escape and (not self._started or self._finished):
            self.close()
            return
        super().keyPressEvent(event)

    @Slot(str)
    def _renderer_lost(self, reason):
        if self._server is None or self._finished:
            return
        if self._started:
            self._failure_message = 'Окно связи перестало отвечать. Завершение на стороне MAX не подтверждено.'
        elif reason == 'runtime':
            self._failure_message = 'Для звонков установите Microsoft Edge WebView2 Runtime и повторите попытку.'
        elif reason == 'startup':
            self._failure_message = 'Не найден модуль звонков. Распакуйте весь архив MAXIM.'
        else:
            self._failure_message = 'Не удалось открыть окно связи. Проверьте установку Microsoft Edge WebView2 Runtime.'
        self._event('error', '{}')

    def _tick(self):
        if not self.runtime.session_current():
            self.close()
            return
        self._seconds += 1
        self.status.setText(f'Разговор · {self._seconds // 60:02d}:{self._seconds % 60:02d}')

    def _js(self, method, *args):
        if self.gate is not None:
            self.gate.post(dict(type='command', method=method, args=args))

    def _start(self, is_video, *, accept=True):
        if not self._ready or self._started or self._finished or self._check:
            return
        try:
            if self.incoming:
                intent = self.runtime.arm_incoming(self.incoming['conversationId'], self.incoming['vcp'],
                                                   accept=accept, is_video=is_video)
            elif self.join_link:
                intent = self.runtime.arm_join(self.join_link, is_video=is_video)
            else:
                intent = self.runtime.arm_outgoing(self.contact_id, is_video=is_video)
        except Exception:
            self.status.setText('Не удалось начать звонок в текущей сессии.')
            return
        self._started = True
        self._declining = not accept
        self._video = bool(is_video)
        self.gate.armed = True
        self.audio_call.setEnabled(False)
        self.video_call.setEnabled(False)
        self.decline.setEnabled(False)
        self.hangup.setEnabled(accept)
        for control in (self.audio_call, self.video_call, self.decline):
            control.hide()
        for control in (self.mic, self.camera, self.hangup):
            control.setVisible(accept)
        self.back.setVisible(False)
        self.status.setText('Подключение…' if accept else 'Отклоняем звонок…')
        self._js('launch', intent, self._public_config)

    def _event(self, name, metadata):
        if self._finished or (self._ending and name not in {'ended', 'error'}):
            return
        if name in self._STAGES:
            self._stage = name
            if self._started and not self._active and not self._declining:
                self.status.setText(self._STAGES[name][0])
        elif name == 'ready':
            if self._started or self._ready:
                return
            self._ready = True
            if self.incoming:
                self.status.setText('Входящий звонок. Выберите «Ответить» или «Отклонить».')
            elif self._prefer_video:
                self.status.setText('Нажмите «Видеозвонок», чтобы позвонить с видео.')
            else:
                self.status.setText('Нажмите «Позвонить», чтобы начать аудиозвонок.')
            for button in (self.audio_call, self.video_call, self.decline):
                button.setEnabled(True)
            if not self.incoming and self.hasFocus():
                (self.video_call if self._prefer_video else self.audio_call).setFocus()
        elif name in {'ringing', 'active'}:
            if not self._started or self._active or self._declining:
                return
            if name == 'active':
                self._active = True
                self.panel.setCurrentWidget(self.view)
                self.status.setText('Разговор · 00:00')
                self._timer.start()
            else:
                self.status.setText('Ждём ответа…' if not self.incoming else 'Подключение…')
            if not self.mic.isEnabled() and not self._audio_pending:
                self.mic.setEnabled(True)
            if not self._camera_pending:
                self.camera.setEnabled(True)
                self.camera.setText('Выключить камеру' if self._video else 'Включить камеру')
        elif name in {'audio_on', 'audio_off'} and self._audio_pending:
            self._audio_pending = False
            self._audio = name == 'audio_on'
            self.mic.setText('Выключить микрофон' if self._audio else 'Включить микрофон')
            self.mic.setEnabled(True)
        elif name in {'video_on', 'video_off'} and self._camera_pending:
            self._camera_pending = False
            self._video = name == 'video_on'
            self.camera.setText('Выключить камеру' if self._video else 'Включить камеру')
            self.camera.setEnabled(True)
        elif name in {'ended', 'error'}:
            self._finished = True
            self._timer.stop()
            self.runtime.cancel_start()
            self.gate.armed = False
            self.panel.setCurrentIndex(0)
            self.back.show()
            for control in (self.mic, self.camera, self.hangup):
                control.hide()
            fallback = self._STAGES.get(self._stage, ('', 'Операция звонка не подтверждена.'))[1]
            self.status.setText('Звонок завершён.' if name == 'ended' else self._failure_message or fallback)
            self._js('stopTracks')
            self.gate.shutdown()
            self.gate = None
            for button in (self.mic, self.camera, self.hangup, self.decline, self.audio_call, self.video_call):
                button.setEnabled(False)
            if not self.runtime.busy:
                self._teardown_timer.stop()
            if self._closing:
                self.close()

    @Slot(int, str)
    def _permission(self, ident, feature):
        allowed = {'microphone': 'микрофон'}
        if self._video or self._camera_pending:
            allowed['camera'] = 'камеру'
        permit = False
        if (self._started and not (self._finished or self._ending or self._declining or self._check)
                and feature in allowed and self.runtime.session_current()):
            permit = _ask_media(self, allowed[feature])
        if self.gate is not None:
            self.gate.grant(ident, permit and not (self._finished or self._ending)
                            and self.runtime.session_current())

    def _failure(self, message):
        self._failure_message = message
        self.status.setText(message)

    def _toggle_audio(self):
        if self.mic.isEnabled() and self.runtime.session_current():
            self.mic.setEnabled(False)
            self._audio_pending = True
            self._js('audio', not self._audio)

    def _toggle_video(self):
        if self.camera.isEnabled() and self.runtime.session_current():
            self.camera.setEnabled(False)
            self._camera_pending = True
            self._js('video', not self._video)

    def _end(self):
        if self._ending or self._finished:
            return
        self._ending = True
        self._timer.stop()
        self.status.setText('Завершаем звонок…')
        self.mic.setEnabled(False)
        self.camera.setEnabled(False)
        self.hangup.setEnabled(False)
        self.runtime.cancel_start()
        if not self._teardown_timer.isActive():
            self._teardown_timer.start()
        self._js('stopTracks')
        if not self._declining:
            self._js('hangup')

    def _maybe_close(self):
        if self._finished and not self.runtime.busy:
            self._teardown_timer.stop()
        if self._closing and self._finished and not self.runtime.busy:
            self.close()

    def _teardown_timeout(self):
        # Local disposal is bounded; it is not a claim of server hangup ACK.
        message = 'Микрофон и камера остановлены. Результат завершения звонка на сервере неизвестен.'
        self._finished = self._force_dispose = True
        if self.gate is not None:
            self.gate.armed = False
        self._js('stopTracks')
        self.runtime.close()
        if self.gate is not None:
            self.gate.shutdown()
            self.gate = None
        self.status.setText(message)
        for button in (self.mic, self.camera, self.hangup):
            button.setEnabled(False)
        self.panel.setCurrentIndex(0)
        self.back.show()
        self.closure_unknown.emit(message)
        if self._closing:
            self.close()

    def closeEvent(self, event):
        if self._started and not self._finished:
            self._closing = True
            self._end()
            event.ignore()
            return
        if self.runtime.busy and not self._force_dispose:
            self._closing = True
            if not self._teardown_timer.isActive():
                self._teardown_timer.start()
            event.ignore()
            return
        self.runtime.close()
        if self.gate is not None:
            self.gate.shutdown()
            self.gate = None
        if self._server:
            self._server.close()
            self._server = None
        event.accept()
