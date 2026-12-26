"""Build the isolated x64 call host next to the Flutter Windows executable."""
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from uuid import uuid4

SDK = "1.0.4314.35"
DLLS = {
    "lib/net462/Microsoft.Web.WebView2.Core.dll": "acdd517b951829f763d1255f32df1e6a936cb8623a7ebff6b8b24172dede6bd6",
    "runtimes/win-x64/native/WebView2Loader.dll": "d3fce90bdeecb08596e377dea6a316354dd8949e32ff09b89d51be00c14e21b6",
}


def build(output: Path) -> Path:
    sdk = Path(os.environ["MAXIM_WEBVIEW2_SDK"]).resolve(strict=True)
    source = Path(__file__).resolve().parents[1] / "windows_calls" / "CallHost.cs"
    csc = Path(os.environ["SystemRoot"]) / "Microsoft.NET/Framework64/v4.0.30319/csc.exe"
    output.mkdir(exist_ok=True, parents=True)
    dest = output.resolve() / "call_host"
    files = {"MAXIM.CallHost.exe", *(Path(name).name for name in DLLS)}
    if dest.exists() and (dest.resolve() != dest or any(
        p.name not in files or not p.is_file() or p.is_symlink() for p in dest.iterdir()
    )):
        raise SystemExit("Unexpected files or links in call_host. Use a clean destination.")
    with tempfile.TemporaryDirectory(dir=output) as temp:
        stage = Path(temp).resolve()
        for name, expected in DLLS.items():
            data = (sdk / name).read_bytes()
            if hashlib.sha256(data).hexdigest() != expected:
                raise SystemExit(f"Expected Microsoft.Web.WebView2 {SDK}: {name}")
            (stage / Path(name).name).write_bytes(data)
        subprocess.run([
            str(csc), "/nologo", "/target:winexe", "/optimize+", "/platform:x64",
            "/out:MAXIM.CallHost.exe", "/reference:Microsoft.Web.WebView2.Core.dll",
            "/reference:System.Drawing.dll", "/reference:System.Windows.Forms.dll",
            "/reference:System.Web.Extensions.dll", str(source),
        ], cwd=stage, check=True)
        dest.mkdir(exist_ok=True)
        for name in sorted(files):
            # Inherit the runner folder's normal ACL, not the compiler's
            # private TemporaryDirectory permissions on Windows.
            target = dest / (uuid4().hex + ".tmp")
            with target.open("xb") as copy:
                copy.write((stage / name).read_bytes())
            target.replace(dest / name)
    return dest


if __name__ == "__main__":
    if len(sys.argv) != 2 or not os.environ.get("MAXIM_WEBVIEW2_SDK"):
        raise SystemExit("Set MAXIM_WEBVIEW2_SDK and run python tool/windows_calls.py <Windows runner directory>")
    print(build(Path(sys.argv[1])))
