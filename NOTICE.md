# Notice

Byte Connect
Copyright © 2026 [EgeGurkan](https://github.com/EgeGurkan), for the changes and the new parts

Byte Connect is a modified version of [RustDesk](https://github.com/rustdesk/rustdesk), Copyright © Purslane Tech Pte. Ltd. It is licensed under the GNU Affero General Public License v3.0 (`LICENSE`). It is not affiliated with, sponsored by or endorsed by Purslane Tech Pte. Ltd. or the RustDesk project. "RustDesk" is used only to name the origin of the code.

This file, `LICENSE` and the folder `licenses/` are part of every released `ByteConnect.exe` and `ByteConnect.apk`.

## Components

| Component | Origin | License | State |
|---|---|---|---|
| App (`client/`) | [RustDesk 1.5.5](https://github.com/rustdesk/rustdesk), © Purslane Tech Pte. Ltd. | AGPL-3.0 (`LICENSE`, `client/LICENCE`) | Modified, see below |
| Connections (`link/`, `bytelink.dll`, `libbytelink.so`) | This project, using [iroh 1.7](https://github.com/n0-computer/iroh), © N0, INC. | AGPL-3.0; iroh is MIT or Apache-2.0, parts BSD-3-Clause (`licenses/iroh-MIT.txt`, `licenses/Apache-2.0.txt`, `licenses/iroh-BSD3.txt`) | iroh and its library `netwatch` have small changes in `link/iroh` and `link/netwatch`, marked *Changed for Byte Connect* |
| LAN rooms (`lan/`, `ByteConnectLan.exe`, `libbytelan.so`) | This project, using [EasyTier 2.7.2](https://github.com/EasyTier/EasyTier) | AGPL-3.0; EasyTier is LGPL-3.0 (`licenses/EasyTier-LGPL-3.0.txt`, which builds on `licenses/GPL-3.0.txt`) | EasyTier is not modified. `lan/` and the build scripts are enough to link the program with a changed EasyTier |
| Remote Desktop (`rdp/`, `byterdp.dll`, `libbyterdp.so`) | This project, using [IronRDP](https://github.com/Devolutions/IronRDP), © Devolutions Inc. | AGPL-3.0; IronRDP is MIT or Apache-2.0 (`licenses/IronRDP-MIT.txt`, `licenses/Apache-2.0.txt`) | IronRDP is not modified |
| Password proof | [RustCrypto SPAKE2 0.4](https://github.com/RustCrypto/PAKEs), © Brian Warner and the RustCrypto developers | MIT or Apache-2.0 (`licenses/RustCrypto-PAKEs-MIT.txt`) | Not modified |
| Virtual network card (`wintun.dll`) | [Wintun](https://www.wintun.net/), © WireGuard LLC | Prebuilt Binaries License (`licenses/Wintun.txt`) | Not modified, signed by its author, and used only through its published interface. Only in the released `ByteConnect.exe`, not in this repository |
| Virtual display driver (`usbmmidd_v2`) | © Amyuni Technologies Inc., [amyuni.com](https://www.amyuni.com) | Its own license (`licenses/Amyuni-usbmmidd.txt`) | Not modified. Only in the released `ByteConnect.exe`, not in this repository |
| FFmpeg 7.1.1 | [ffmpeg.org](https://ffmpeg.org), © the FFmpeg developers | LGPL-2.1 or later, and GPL-2.0 or later for the parts that are built with it (`licenses/ffmpeg.txt`); used here under version 3 (`licenses/GPL-3.0.txt`) | Modified: patches in `client/res/vcpkg/ffmpeg` |
| libvpx, libaom, libyuv, Opus, libjpeg-turbo | Their projects | `licenses/libvpx.txt`, `aom.txt`, `libyuv.txt`, `opus.txt`, `libjpeg-turbo.txt` | Patches, where there are any, in `client/res/vcpkg` |
| OpenSSL, libsodium (Android) | [openssl.org](https://www.openssl.org), [libsodium.org](https://libsodium.org) | Apache-2.0 (`licenses/Apache-2.0.txt`), ISC (in `licenses/third-party-libraries.txt`) | Not modified |
| User interface framework | [Flutter](https://flutter.dev), © The Flutter Authors | BSD-3-Clause (`licenses/Flutter-BSD3.txt`) | Modified: `third_party/flutter`, and on Windows the [engine of RustDesk](https://github.com/rustdesk/engine) |
| Calls and shared screens (`libwebrtc.dll`, `libjingle_peerconnection_so.so`) | [WebRTC](https://webrtc.org), © The WebRTC project authors, built by the [WebRTC SDK project](https://github.com/webrtc-sdk) | BSD-3-Clause, and the licenses of its parts (`licenses/WebRTC.txt`) | Not modified |
| Plugin for WebRTC | [flutter_webrtc 1.8.0](https://github.com/flutter-webrtc/flutter-webrtc), © CloudWebRTC, with a part of Shiguredo Inc. | MIT (`licenses/flutter_webrtc-MIT.txt`) and Apache-2.0 (`licenses/Apache-2.0.txt`) | Modified in `client/flutter/packages/flutter_webrtc`, marked *Changed for Byte Connect* |
| Casting to a TV (`client/src/cast`) | This project, after the Cast Streaming part of [Open Screen](https://chromium.googlesource.com/openscreen), © The Chromium Authors | AGPL-3.0; Open Screen is BSD-3-Clause (`licenses/openscreen-BSD3.txt`) | Written anew in Rust, not affiliated with Google |
| Noise suppression of the calls (`noise/`, `bytenoise.dll`, `libbytenoise.so`) | This project, using [GTCRN](https://github.com/Xiaobin-Rong/gtcrn), © Xiaobin Rong; [DeepFilterNet3](https://github.com/Rikorose/DeepFilterNet), © Hendrik Schröter; [nnnoiseless](https://github.com/jneem/nnnoiseless), a Rust version of [RNNoise](https://github.com/xiph/rnnoise), © its authors, Jean-Marc Valin, Mozilla and Xiph.Org | AGPL-3.0; GTCRN is MIT, DeepFilterNet MIT or Apache-2.0, RNNoise BSD-3-Clause (`licenses/noise-suppression.txt`) | The model of GTCRN (`noise/gtcrn.onnx`) has faster steps with the same result; the others are not modified |
| Emoji | [Twemoji](https://github.com/twitter/twemoji), © Twitter, Inc and other contributors, as the font of [Mozilla](https://github.com/mozilla/twemoji-colr) | CC-BY 4.0 (`licenses/Twemoji-CC-BY-4.0.txt`) | Not modified |
| Android libraries | AndroidX and Kotlin, © Google and JetBrains; [XXPermissions](https://github.com/getActivity/XXPermissions) | Apache-2.0 (`licenses/Apache-2.0.txt`) | Not modified |

This software uses code of [FFmpeg](https://ffmpeg.org), whose source code is available at [ffmpeg.org](https://ffmpeg.org/download.html). This software is based in part on the work of the Independent JPEG Group. The virtual display driver was made by Amyuni Technologies Inc.

All other Rust, Dart and native libraries are named with their versions, licenses and copyright notices in `licenses/third-party-libraries.txt`.

## Services

The app uses servers of others, which are not part of it and may change or end at any time: the public relays and the address service of [n0](https://www.iroh.computer) (iroh) to find devices, the STUN servers of Cloudflare, Google and Nextcloud to find a direct way, and GitHub for updates. Their own terms apply. Byte Connect is not affiliated with them.

## Trademarks

RustDesk, iroh, WebRTC, DeepFilterNet, RNNoise, Mozilla, Twitter, EasyTier, IronRDP, Devolutions, WireGuard, Wintun, Amyuni, FFmpeg, Flutter, Android, Google, Windows, Microsoft, GitHub, Cloudflare, Nextcloud, Xiaomi, Chromecast, Miracast, Samsung, Smart View and all other names belong to their owners. They are used only to say what a part is or works with. The AGPL gives no right to any name or logo.

## Video formats

Some video formats, such as H.264 and H.265, may be covered by patents in some countries. No license for patents of others is given with this software. Whoever distributes or uses it has to check what applies there.

## Changes to RustDesk (2026)

Name, icon and interface; connections without a server; proof of the password without sending it; Wake on LAN; sessions that survive a locked phone or a restart; staying reachable; fixed access; messages with files and voice; calls and shared screens; casting to a TV; LAN rooms; Remote Desktop (RDP) sessions; updates from the releases of this project.

## Source code & warranty

The complete corresponding source code of every released version is publicly available in this repository ([github.com/EgeGurkan/ByteConnect](https://github.com/EgeGurkan/ByteConnect)), under the GNU Affero General Public License v3.0: at the tag of the current release, and for earlier versions in the history of the `main` branch, at the commit that names the version.

This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU Affero General Public License v3.0 (`LICENSE`, sections 15 to 17) for more details. As far as the law permits, the authors and copyright holders are not liable for any damage that comes from the use of the software or from not being able to use it, such as lost data, a computer that was switched off, or access by somebody who had the password.

Whoever uses the software is responsible for having the right to access the devices and for keeping the laws that apply there.
