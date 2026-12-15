"""Offline --check-calls. Exit 0 ready, 2 module absent, 1 failed. No login or hardware."""
import os


def check_calls():
    # WebView2 requires a real HWND. No window is displayed on the desktop.
    os.environ['QT_QPA_PLATFORM'] = 'windows'
    from PySide6.QtCore import QTimer, Qt
    from PySide6.QtWidgets import QApplication, QMainWindow
    from ..core.call_assets import calls_assets_available, shell_available
    from ..core.call_runtime import CallRuntime, CallConfig
    from .call_window import CallWindow
    if not shell_available():
        return 1
    if not calls_assets_available():
        return 2

    class Offline:
        def rpc(self, *_):
            raise AssertionError('Offline check')

    app = QApplication(['maxim-offline-calls'])
    app.setQuitOnLastWindowClosed(False)
    host = QMainWindow()
    host.setAttribute(Qt.WidgetAttribute.WA_DontShowOnScreen, True)
    host.resize(940, 600)
    host.show()
    runtime = CallRuntime(Offline(), is_authorized=lambda: False)
    panel = CallWindow(runtime, CallConfig('test', 'https://rtc.invalid', 'test'),
                       contact_id=77, title='MAXIM', parent=host, check=True)
    runtime.setParent(panel)
    done = False

    def finish(value):
        nonlocal done
        if done:
            return
        done = True
        valid = (value and panel.gate is not None and not panel.gate.armed and not runtime._used
                 and not runtime._token_requests and all(
                     c.isEnabled() and c.isVisible() and host.childAt(c.mapTo(host, c.rect().center())) is c
                     for c in (panel.audio_call, panel.video_call, panel.back)))
        panel.close()
        host.close()
        QTimer.singleShot(1500, lambda: app.exit(0 if valid else 1))

    def ready(event, _):
        if event == 'ready' and panel.gate is not None:
            panel.gate.post(dict(type='check'))

    panel.checked.connect(finish)
    if panel.gate is not None:
        panel.gate.failed.connect(lambda _: finish(False))
    runtime.event.connect(ready)
    panel.show()
    QTimer.singleShot(20000, lambda: finish(False))
    return app.exec()
