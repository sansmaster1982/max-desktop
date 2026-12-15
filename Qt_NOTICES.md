# Qt / PySide notices for the MAXIM portable build

Updated 2026-12-15 for the Windows calls build. This appendix covers PySide6, PySide6-Essentials, PySide6-Addons and Shiboken6 **6.11.1**. It records the installed package metadata, upstream sources and license materials available offline.

## Open-source terms

The installed [PySide6-Addons package](https://pypi.org/project/PySide6-Addons/6.11.1/) lists `LGPL-3.0-only OR GPL-2.0-only OR GPL-3.0-only`. These open-source options remain available alongside the packaged `LicenseRef-Qt-Commercial.txt` reference. Qt modules and their third-party components retain their respective licenses.

The full LGPL 3, GPL 2, GPL 3 and other upstream license texts are in [`third_party_licenses/Qt-6.11.1/LICENSES`](third_party_licenses/Qt-6.11.1/LICENSES). [`qt-license-sources.json`](third_party_licenses/qt-license-sources.json) maps 96 official source entries from seven module families to 46 distinct retained texts, with Git blob hashes. Duplicated identical texts share one local file. The inclusion of a license text is not a declaration that every component using it is present in this binary.

See [Qt licensing](https://doc.qt.io/qt-6.11/licensing.html), [Qt third-party code](https://doc.qt.io/qt-6.11/licenses-used-in-qt.html) and the [PySide source for v6.11.1](https://github.com/pyside/pyside-setup/tree/v6.11.1). Online documentation may advance to a newer patch release. The retained license texts use the specific source tag.

## Included module families and third-party attributions

The portable build is intended to retain the Qt Core/Gui/Widgets/Network, Multimedia/MultimediaWidgets and Svg dependencies collected for the application. The final binary inventory, not this intended list, determines what was actually redistributed. QtDeclarative license texts are also supplied because dependency collection can include QML/Quick support.

- [`Qt-6.11.1/attributions`](third_party_licenses/Qt-6.11.1/attributions) contains 33 original attribution JSON files from direct `src/3rdparty` directories of QtBase, QtMultimedia and QtSvg at `v6.11.1`. They retain component names, copyright statements, license identifiers and source information. [`qt-attribution-sources.json`](third_party_licenses/qt-attribution-sources.json) records their source URLs and eight directories without a direct attribution file. This source set can include platform-specific components absent from the Windows bundle and does not constitute a build-specific SBOM.
- [`FFmpeg-Qt-6.11.1`](third_party_licenses/FFmpeg-Qt-6.11.1) contains the original Qt Multimedia FFmpeg attribution and eight accompanying license texts. The pinned Qt source identifies **FFmpeg 7.1.3**, plus its libjpeg, zlib and Boost attributions. The record describes the upstream Qt online-installer FFmpeg configuration; it does not independently prove the configure options of every DLL in a Python wheel. [Exact upstream record](https://github.com/qt/qtmultimedia/blob/v6.11.1/src/3rdparty/ffmpeg/qt_attribution.json).
- See the sources for [QtBase v6.11.1](https://github.com/qt/qtbase/tree/v6.11.1), [QtMultimedia v6.11.1](https://github.com/qt/qtmultimedia/tree/v6.11.1), [QtSvg v6.11.1](https://github.com/qt/qtsvg/tree/v6.11.1) and [FFmpeg n7.1.3](https://github.com/FFmpeg/FFmpeg/tree/n7.1.3), along with the [Qt FFmpeg build instructions](https://doc.qt.io/qt-6.11/qtmultimedia-building-ffmpeg.html).

## WebView2 for calls

MAXIM uses the system Microsoft Edge WebView2 Runtime. No Qt WebEngine, Qt WebChannel, QML or Quick binaries ship in this build. The old notice files are retained for reference. The SDK loader and managed assembly are covered by [the WebView2 license](third_party_licenses/WebView2/LICENSE.txt) and [third-party notices](third_party_licenses/WebView2/NOTICE.txt).

## Distribution boundaries still requiring review

Keep these notices and all bundled license files with the portable directory. Preserve the dynamically linked library layout. The publisher must select and satisfy applicable terms, including source availability and replacement or relinking rights where required. Check the applicable source delivery or offer requirements separately before relying on upstream links.

The Qt catalog covers source components across platforms. Compare the final Windows package with its actual dependencies and build options, including any additional third-party code. This review does not establish a complete binary inventory, verify all wheel build flags or address codec patents. Other runtime dependencies and any external call SDK require their own license review.
