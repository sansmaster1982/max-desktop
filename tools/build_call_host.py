"""Build only the small Windows bridge. The Evergreen runtime stays on the PC."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys

SDK_VERSION = '1.0.4314.35'
DLLS = {
    'lib/net462/Microsoft.Web.WebView2.Core.dll': 'acdd517b951829f763d1255f32df1e6a936cb8623a7ebff6b8b24172dede6bd6',
    'runtimes/win-x64/native/WebView2Loader.dll': 'd3fce90bdeecb08596e377dea6a316354dd8949e32ff09b89d51be00c14e21b6',
}


def build_host(out: Path) -> Path:
    tools = Path(__file__).resolve().parent
    if not os.environ.get('MAXIM_WEBVIEW2_SDK'):
        raise SystemExit('Set MAXIM_WEBVIEW2_SDK to the extracted WebView2 SDK directory. See BUILDING.md.')
    sdk = Path(os.environ['MAXIM_WEBVIEW2_SDK']).resolve()
    compiler = Path(os.environ['SystemRoot']) / 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
    dest = out.resolve() / 'call_host'
    dest.mkdir(parents=True, exist_ok=False)
    for name, digest in DLLS.items():
        lib = sdk / name
        if not lib.is_file() or hashlib.sha256(lib.read_bytes()).hexdigest() != digest:
            raise SystemExit(f'Expected Microsoft.Web.WebView2 {SDK_VERSION} in MAXIM_WEBVIEW2_SDK: {name}')
        shutil.copyfile(lib, dest / lib.name)
    subprocess.run([str(compiler), '/nologo', '/target:winexe', '/optimize+', '/platform:x64',
                    '/out:MAXIM.CallHost.exe', '/reference:Microsoft.Web.WebView2.Core.dll',
                    '/reference:System.Drawing.dll', '/reference:System.Windows.Forms.dll',
                    '/reference:System.Web.Extensions.dll', str(tools / 'CallHost.cs')],
                   cwd=dest, check=True)
    return dest


if __name__ == '__main__':
    print(build_host(Path(sys.argv[1])))
