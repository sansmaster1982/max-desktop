# Building the public Windows variant

Build MAXIM 1.3.0 Beta 3 from its own clean checkout. Prepare the pinned WebView2 SDK as described in [BUILDING.md](../BUILDING.md). It already includes
the replacement SVG patterns and notification WAV. Keep personal profiles,
the external call SDK and experimental call code outside the checkout.

Use Windows x64 and CPython **3.11.9**. Run these commands from the repository root.

```powershell
py -3.11 -m venv .venv
.venv\Scripts\python -m pip install -r tools/requirements-build.lock
.venv\Scripts\python tools/build_public.py --source . --out artifacts/build01
```

Use a new output directory for each build. Inside it, the script creates
`dist/MAXIM/MAXIM.exe`, a portable ZIP, logs and `build_receipt.json` with
the source manifest and SHA-256 hashes. The unsigned executable needs its
adjacent `_internal` directory and DLLs. Extract the whole ZIP before running.

## Ordinary MAX calls

The call panel uses the system WebView2 Runtime. The build compiles the x64 .NET Framework helper and packages two pinned Microsoft SDK DLLs. Mini-apps remain disabled. The only files
packaged from `maxclient/ui/calls_web` are `index.html`, `main.mjs` and
`session.mjs`. The build checks their hashes and verifies that required Qt
runtime files are present. It rejects additional call resources, standalone
third-party JavaScript and known profile files.

The SDK is a separate runtime dependency for calls. Neither the build nor
the offline self-test needs it. To enable calls, supply both matching local
SDK files outside the package as described in the release instructions.
The application checks them against the hashes in
`maxclient/core/call_assets.py`. Dark Message protects chat content only.

## Offline test and release checks

The smoke test uses `--selftest`, a mandatory empty data directory and a Python
audit hook blocking Python socket operations and access to `.local` paths.
It exercises the login window, offline QR, QtMultimedia and Dark Message.
It does not sign in, make a call, send a message or verify native Qt network
isolation. Never run smoke tests on a real profile.

Exact package versions are pinned. Bit-identical reproduction remains
unverified. Wheel downloads lack a hash lock and Python, Qt and compiler inputs
also need recording. To strengthen provenance, download wheels into a reviewed
wheelhouse, record SHA-256, and use
`pip --no-index --require-hashes` with that platform-specific lock.

Before publishing a ZIP, review `third_party_licenses/`, the root third-party
notice and Qt/WebView2/FFmpeg source/notice obligations for the exact collected
DLLs. Existing license files alone do not establish complete compliance.

For Windows CI, use `windows-2022` and Python 3.11.9. Install the lock, run
offline tests and build only on success. Retain receipts and the ZIP as workflow
artifacts. Run on pull requests and pushes to the default branch. Keep publication
in a separate, explicitly approved workflow. Pin third-party Actions by reviewed
commit SHA and store signing credentials only in protected CI secrets.
