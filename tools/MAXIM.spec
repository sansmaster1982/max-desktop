# Run via build_public.py; never collect_data_files(maxclient) or entire workspace.
import os
from pathlib import Path

root = Path(os.environ['MAXIM_PUBLIC_SOURCE']).resolve()
call_host = Path(os.environ['MAXIM_CALL_HOST']).resolve()
tools = Path(SPECPATH)
data = [(str(root / 'maxclient/resources/maxim.ico'), 'maxclient/resources'),
        (str(root / 'maxclient/resources/maxim_icon.png'), 'maxclient/resources')]
data += [(str(path), 'maxclient/assets') for path in sorted((root / 'maxclient/assets').glob('*.svg'))]
data += [(str(root / 'maxclient/assets/message.wav'), 'maxclient/assets')]
data += [(str(root / 'maxclient/ui/calls_web' / name), 'maxclient/ui/calls_web')
         for name in ('index.html', 'main.mjs', 'session.mjs')]
data += [(str(root / 'LICENSE'), '.')]
a = Analysis([str(root / 'run.py')], pathex=[str(root)], binaries=[], datas=data,
             hiddenimports=['qrcode.image.pil', 'maxclient.ui.call_window'],
             hookspath=[], hooksconfig={},
             runtime_hooks=[str(tools / 'runtime_selftest_guard.py')],
             excludes=['tkinter', 'pytest', 'IPython', 'matplotlib', 'numpy', 'scipy',
                       'PyQt5', 'PyQt6', 'PySide2',
                       'OpenSSL',
                       'clr', 'pythonnet', 'clr_loader',
                       'PySide6.QtWebEngineCore', 'PySide6.QtWebEngineWidgets',
                       'PySide6.QtWebEngineQuick', 'PySide6.QtWebChannel',
                       'PySide6.QtQml', 'PySide6.QtQuick', 'PySide6.QtQuickWidgets',
                       'maxclient.ui.miniapp_window',
                       'maxclient.ui.direct_web', 'maxclient.core.dark_call_signal'],
             noarchive=False, optimize=0)

# The virtual keyboard plugin alone brings in Qt Quick and QML. The
# video panel uses the system WebView2 runtime inside a native QWidget.
qt_runtime = {('qt6' + part + '.dll').lower() for part in (
    'Core Gui Multimedia MultimediaWidgets Network Pdf Svg Widgets'
).split()}
def runtime_file(item):
    path = item[0].replace('\\', '/').lower()
    if path.startswith('pyside6/resources/') and '.debug.' in path:
        return False
    if path.startswith('pyside6/qt6') and path.endswith('.dll'):
        return path.split('/')[-1] in qt_runtime
    return not path.startswith(('pyside6/qml/', 'pyside6/plugins/qmltooling/',
                                'pyside6/plugins/platforminputcontexts/'))

a.datas = [item for item in a.datas if runtime_file(item)]
a.binaries = [item for item in a.binaries if runtime_file(item)]
# Keep these private to the helper and byte-for-byte intact. Feeding them to
# Analysis can reclassify PE files and add unrelated DLLs from the build PC.
a.datas += [('call_host/' + file.name, str(file), 'DATA') for file in sorted(call_host.iterdir())]
modules = {name for name, _, _ in a.pure}
if not {'maxclient.ui.call_window', 'maxclient.core.call_assets'} <= modules:
    raise SystemExit('Missing ordinary call modules')
if modules & {'maxclient.ui.miniapp_window', 'maxclient.core.dark_call_signal', 'maxclient.ui.direct_web'}:
    raise SystemExit('Unexpected optional module in application archive')
pyz = PYZ(a.pure)
exe = EXE(pyz, a.scripts, [], exclude_binaries=True, name='MAXIM', debug=False,
          bootloader_ignore_signals=False, strip=False, upx=False, console=False,
          icon=str(root / 'maxclient/resources/maxim.ico'))
coll = COLLECT(exe, a.binaries, a.datas, strip=False, upx=False, name='MAXIM')
