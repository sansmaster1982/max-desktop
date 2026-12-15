"""Offline --check-calls. Exit 0 ready, 2 module absent, 1 failed. No login or hardware."""
import os


def check_calls():
    os.environ['QT_QPA_PLATFORM'] = 'offscreen'
    os.environ['QTWEBENGINE_CHROMIUM_FLAGS'] = '--disable-gpu --disable-background-networking --mute-audio'
    from PySide6.QtCore import QTimer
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
    host.resize(940, 600)
    host.show()
    runtime = CallRuntime(Offline(), is_authorized=lambda: False)
    panel = CallWindow(runtime, CallConfig('test', 'https://rtc.invalid', 'test'),
                       contact_id=77, title='MAXIM', parent=host)
    runtime.setParent(panel)
    panel.page.setAudioMuted(True)
    panel.page.permissionRequested.connect(lambda request: request.deny())
    timer = QTimer(app)
    done = False

    def finish(value):
        nonlocal done
        if done or value not in ('ok', 'failed'):
            return
        done = True
        timer.stop()
        valid = (value == 'ok' and not panel.gate.armed and not runtime._used
                 and not runtime._token_requests and all(
                     c.isEnabled() and c.isVisible() and host.childAt(c.mapTo(host, c.rect().center())) is c
                     for c in (panel.audio_call, panel.video_call, panel.back)))
        panel.close()
        host.close()
        QTimer.singleShot(150, lambda: app.exit(0 if valid else 1))

    def ready(event, _):
        if event != 'ready':
            return
        panel.page.runJavaScript("""
          const probe = document.createElement('script');
          probe.type = 'module';
          probe.textContent = `
            import(new URL('./vendor/C5-Rnmn1.js', location.href).href).then(sdk => {
              const required = ['init','authorize','callTo','acceptCall','declineCall','hangup',
                                'processPush','toggleLocalAudio','toggleLocalVideo'];
              window.probeResult = required.every(k => typeof sdk[k] === 'function') &&
                sdk.MediaOption && 'AUDIO' in sdk.MediaOption && 'VIDEO' in sdk.MediaOption
                ? 'ok' : 'failed';
            }).catch(() => {window.probeResult = 'failed'});
          `;
          document.head.appendChild(probe);
        """)
        timer.start(100)

    timer.timeout.connect(lambda: panel.page.runJavaScript('window.probeResult || ""', 0, finish))
    runtime.event.connect(ready)
    panel.show()
    QTimer.singleShot(15000, lambda: finish('failed'))
    return app.exec()
