# Multimedia components

The Windows player uses the unmodified, dynamically loaded `libmpv-2.dll` from the [media-kit distribution for Windows x64](https://github.com/media-kit/libmpv-win32-video-build/releases/tag/2023-09-24). It includes code from [FFmpeg](https://ffmpeg.org/) licensed under the GNU Lesser General Public License. The DLL can be replaced with an ABI-compatible build. Keep a backup and close the app before replacing it.

| Component | Upstream version | License information |
|---|---|---|
| [mpv](https://github.com/mpv-player/mpv/tree/652a1dd90711839acdccc08004056d25514ef2d8) | 0.36.0-403-g652a1dd907, GPL features disabled | mpv-Copyright, COPYING.LGPLv2.1 |
| [FFmpeg](https://github.com/FFmpeg/FFmpeg/tree/n6.0) | n6.0, version 3 enabled, GPL and nonfree features disabled | FFmpeg-LICENSE.md, COPYING.LGPLv3, COPYING.GPLv3 |

The [media-kit packaging repository](https://github.com/media-kit/libmpv-win32-video-build) supplies the prebuilt DLL. Its SHA-256 is `d5f0694b08c124e785d858d00082f3e3b158dd9138bfc48c0382bf1eb443a5fc`. The links above identify upstream sources. They do not certify a byte-for-byte rebuild.

The graphics runtime comes from [ANGLE for Flutter Windows](https://github.com/alexmercerind/flutter-windows-ANGLE-OpenGL-ES/releases/tag/v1.0.1). Flutter engine and plugin notices, including graphics components, are in the gzip-compressed file `data/flutter_assets/NOTICES.Z`. WebView2 notices are in the application directory. MAX-Desktop-MIT.txt covers components from the MAX Desktop project.
