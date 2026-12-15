"""Single-call WebView2 process. No credentials on argv, disk or a web endpoint."""
from __future__ import annotations

import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
import threading
import time

from PySide6.QtCore import QCoreApplication, QObject, QProcess, QProcessEnvironment, QTimer, Signal, Slot
from PySide6.QtWidgets import QWidget

from ..core.call_runtime import _origin

_MAX_LINE = 2 * 1024 * 1024


def host_path():
    if getattr(sys, 'frozen', False):
        folder = Path(sys._MEIPASS) / 'call_host'
    else:
        folder = Path(os.environ.get('MAXIM_CALL_HOST_DIR',
                                      Path(__file__).resolve().parents[2] / 'artifacts' / 'call_host'))
    return folder.resolve() / 'MAXIM.CallHost.exe'


def _remove_profile(path):
    # Chromium releases handles shortly after controller.Close().
    for delay in (.35, .35, .7, 1, 2, 3):
        time.sleep(delay)
        try:
            if path.resolve() != path or not path.name.startswith('maxim-call-'):
                return
            shutil.rmtree(path)
            return
        except OSError:
            # A child file may disappear while Chromium is closing the
            # profile. Only a missing root means the cleanup finished.
            if not path.exists():
                return
            continue


class CallView(QWidget):
    resized = Signal()

    def resizeEvent(self, event):
        super().resizeEvent(event)
        self.resized.emit()

    def showEvent(self, event):
        super().showEvent(event)
        self.resized.emit()


class CallHost(QObject):
    message = Signal(dict)
    permission = Signal(int, str)
    failed = Signal(str)

    def __init__(self, view, url, api_origin, check=False):
        app = QCoreApplication.instance()
        super().__init__(app)
        self._allowed = {_origin(api_origin)}
        self._armed = self._closing = False
        self._buffer = bytearray()
        self._profile = Path(tempfile.mkdtemp(prefix='maxim-call-')).resolve()
        self.process = p = QProcess(self)
        self._init = dict(type='init', url=url, profile=str(self._profile), check=check)
        p.started.connect(self._start)
        p.readyReadStandardOutput.connect(self._read)
        p.finished.connect(self._finished)
        p.errorOccurred.connect(self._error)
        p.setStandardErrorFile(QProcess.nullDevice())
        view.resized.connect(self._resize)
        view.destroyed.connect(self.shutdown)
        app.aboutToQuit.connect(self._app_quit)
        program = host_path()
        p.setWorkingDirectory(str(program.parent))
        # In particular, never forward app tokens or a WebView2 profile/debug override.
        env = QProcessEnvironment()
        for key in ('WINDIR', 'SystemRoot', 'SystemDrive', 'ProgramFiles', 'ProgramFiles(x86)',
                    'ProgramW6432', 'ProgramData', 'USERPROFILE', 'APPDATA', 'LOCALAPPDATA',
                    'TEMP', 'TMP', 'OS', 'PROCESSOR_ARCHITECTURE', 'NUMBER_OF_PROCESSORS'):
            if os.environ.get(key):
                env.insert(key, os.environ[key])
        env.insert('PATH', str(Path(os.environ.get('SystemRoot', 'C:/Windows')) / 'System32'))
        p.setProcessEnvironment(env)
        p.setProgram(str(program))
        p.setArguments([str(int(view.winId()))])
        QTimer.singleShot(0, self, self._launch)

    def _launch(self):
        if not self._closing:
            self.process.start()

    def _start(self):
        if self._closing:
            self.process.kill()
            return
        self._send(self._init)
        self._gate()

    def _send(self, packet):
        if self._closing or self.process.state() != QProcess.ProcessState.Running:
            return
        line = json.dumps(packet, separators=(',', ':'), ensure_ascii=True).encode('ascii') + b'\n'
        if len(line) > _MAX_LINE or self.process.write(line) != len(line):
            self._fail('renderer')

    def _resize(self):
        self._send(dict(type='resize'))

    @property
    def armed(self):
        return self._armed

    @armed.setter
    def armed(self, value):
        self._armed = bool(value)
        self._gate()

    @Slot(object)
    def allow_origins(self, origins):
        if not self._closing:
            self._allowed.update(_origin(origin) for origin in origins)
            self._gate()

    def _gate(self):
        self._send(dict(type='gate', armed=self._armed, origins=sorted(self._allowed)))

    def post(self, data):
        self._send(dict(type='post', data=data))

    @Slot(str, str)
    def reply(self, request_id, raw):
        if self._armed:
            self.post(dict(type='reply', id=request_id, raw=raw))

    def grant(self, ident, allow):
        self._send(dict(type='permission', id=ident, allow=bool(allow and self._armed)))

    def _read(self):
        self._buffer.extend(bytes(self.process.readAllStandardOutput()))
        while not self._closing and b'\n' in self._buffer:
            raw, _, self._buffer = self._buffer.partition(b'\n')
            if len(raw) > _MAX_LINE:
                return self._fail('renderer')
            try:
                event = json.loads(raw)
            except (ValueError, RecursionError):
                return self._fail('renderer')
            if not isinstance(event, dict):
                return self._fail('renderer')
            kind = event.get('type')
            if kind == 'message' and isinstance(event.get('data'), dict):
                self.message.emit(event['data'])
            elif kind == 'permission' and type(event.get('id')) is int and 0 < event['id'] < 2**31:
                if event.get('device') in ('microphone', 'camera') and self._armed:
                    self.permission.emit(event['id'], event['device'])
                else:
                    self.grant(event['id'], False)
            elif kind == 'error':
                self._fail('runtime' if event.get('code') == 'runtime' else 'renderer')
        if len(self._buffer) > _MAX_LINE:
            self._fail('renderer')

    def _error(self, reason):
        if reason == QProcess.ProcessError.FailedToStart:
            self._fail('startup')
        elif reason != QProcess.ProcessError.Crashed:
            self._fail('renderer')

    def _fail(self, code):
        if not self._closing:
            self.shutdown()
            self.failed.emit(code)

    def _finished(self, *_):
        self._read()
        if not self._closing:
            self._fail('renderer')
        self._cleanup()

    def _cleanup(self):
        if self._profile is not None:
            threading.Thread(target=_remove_profile, args=(self._profile,), daemon=False).start()
            self._profile = None
            self.deleteLater()

    @Slot()
    def _app_quit(self):
        # Qt stops processing process events after aboutToQuit. Finish the
        # controller and start cleanup even when the window closed just now.
        self.shutdown()
        if self.process.state() != QProcess.ProcessState.NotRunning:
            if not self.process.waitForFinished(800):
                self.process.kill()
                self.process.waitForFinished(500)
        self._cleanup()

    @Slot()
    def shutdown(self):
        if self._closing:
            return
        self._closing = True
        self._armed = False
        if self.process.state() == QProcess.ProcessState.NotRunning:
            self._cleanup()
        else:
            self.process.write(b'{"type":"close"}\n')
            self.process.closeWriteChannel()
            QTimer.singleShot(1200, self, self.process.kill)
