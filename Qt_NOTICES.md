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

## Qt WebEngine and Chromium

The call window uses Qt WebEngine Core, Qt WebEngine Widgets, the Qt WebEngine process and its resources. The development installation reports Qt WebEngine **6.11.1** and Chromium **140.0.7339.225**. The [Qt WebEngine licensing guide](https://doc.qt.io/qt-6.11/qtwebengine-licensing.html) describes how the Qt terms and the licenses of components incorporated into Chromium apply together.

The [offline Chromium notices](third_party_licenses/QtWebEngine-6.11.1/THIRD_PARTY_NOTICES.txt) contain the full attribution blocks from all **121 distinct pages** in the [Qt WebEngine 6.11.1 documentation archive](https://download.qt.io/online/qtsdkrepository/all_os/extensions/qtwebengine/6111/src_doc_examples/extensions.qtwebengine.6111.doc/6.11.1-0-202605090527qtwebengine-documentation.tar.xz). The archive's 123 index rows repeat Lit and inspector protocol. Each appears once in the text file. Each entry gives the Qt license label, the source page reference and the project URL where supplied. The file preserves the notice text with HTML entities decoded and layout whitespace normalized.

The separate [Chromium license](third_party_licenses/QtWebEngine-6.11.1/CHROMIUM_LICENSE.txt) and [Chromium FFmpeg license information](third_party_licenses/QtWebEngine-6.11.1/FFMPEG_LICENSE.md) come from the [Chromium revision used by Qt WebEngine v6.11.1](https://github.com/qt/qtwebengine-chromium/tree/58c11ad487f8a237cf0ac71cc3e818b52db150df). The [source record](third_party_licenses/QtWebEngine-6.11.1/sources.json) gives the archive URLs and SHA-256 checksums, including those for the [Qt WebEngine 6.11.1 source](https://download.qt.io/archive/qt/6.11/6.11.1/submodules/qtwebengine-everywhere-src-6.11.1.tar.xz.mirrorlist) and [Qt WebChannel 6.11.1 source](https://download.qt.io/archive/qt/6.11/6.11.1/submodules/qtwebchannel-everywhere-src-6.11.1.tar.xz.mirrorlist).

## Qt WebChannel

The call window reads [qwebchannel.js](https://github.com/qt/qtwebchannel/blob/v6.11.1/src/webchannel/qwebchannel.js) from Qt's embedded resource `:/qtwebchannel/qwebchannel.js`. The script carries the following copyright and license information.

```text
Copyright (C) 2016 The Qt Company Ltd.
Copyright (C) 2016 Klarälvdalens Datakonsult AB, a KDAB Group company, info@kdab.com, author Milian Wolff <milian.wolff@kdab.com>
SPDX-License-Identifier: LicenseRef-Qt-Commercial OR LGPL-3.0-only OR GPL-2.0-only OR GPL-3.0-only
```

The [Qt license index](third_party_licenses/qt-license-sources.json) maps the Qt WebChannel license files to their local copies. See also the [Qt WebChannel module documentation](https://doc.qt.io/qt-6.11/qtwebchannel-index.html).

## Distribution boundaries still requiring review

Keep these notices and all bundled license files with the portable directory. Preserve the dynamically linked library layout. The publisher must select and satisfy applicable terms, including source availability and replacement or relinking rights where required. Check the applicable source delivery or offer requirements separately before relying on upstream links.

The Qt catalog covers source components across platforms. Compare the final Windows package with its actual dependencies and build options, including any additional third-party code. This review does not establish a complete binary inventory, verify all wheel build flags or address codec patents. Other runtime dependencies and any external call SDK require their own license review.
