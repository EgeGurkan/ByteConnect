# Notice

Byte Connect
Copyright © 2026 [EgeGurkan](https://github.com/EgeGurkan), for the changes and the new parts

Byte Connect is a modified version of [RustDesk](https://github.com/rustdesk/rustdesk), Copyright © Purslane Tech Pte. Ltd. It is licensed under the GNU Affero General Public License v3.0 (`LICENSE`). It is not affiliated with, sponsored by or endorsed by Purslane Tech Pte. Ltd. or the RustDesk project. "RustDesk" is used only to name the origin of the code.

## Components

| Component | Origin | License | State |
|---|---|---|---|
| App (`client/`) | [RustDesk 1.5.5](https://github.com/rustdesk/rustdesk), © Purslane Tech Pte. Ltd. | AGPL-3.0 (`LICENSE`, `client/LICENCE`) | Modified, see below |
| Connections (`link/`, `bytelink.dll`, `libbytelink.so`) | This project, using [iroh 1.7](https://github.com/n0-computer/iroh), © N0, INC. | AGPL-3.0; iroh is MIT or Apache-2.0, parts BSD-3-Clause (`licenses/iroh-MIT.txt`, `licenses/Apache-2.0.txt`, `licenses/iroh-BSD3.txt`) | iroh and its library `netwatch` have small changes in `link/iroh` and `link/netwatch`, marked *Changed for Byte Connect* |
| LAN rooms (`lan/`, `ByteConnectLan.exe`, `libbytelan.so`) | This project, using [EasyTier 2.7.2](https://github.com/EasyTier/EasyTier) | AGPL-3.0; EasyTier is LGPL-3.0 (`licenses/EasyTier-LGPL-3.0.txt`) | EasyTier is not modified |
| Password proof | [RustCrypto SPAKE2 0.4](https://github.com/RustCrypto/PAKEs), © Brian Warner and the RustCrypto developers | MIT or Apache-2.0 (`licenses/RustCrypto-PAKEs-MIT.txt`) | Not modified |
| Virtual network card (`wintun.dll`) | [Wintun](https://www.wintun.net/), © WireGuard LLC | Prebuilt Binaries License (`licenses/Wintun.txt`) | Not modified, signed by its author. Only in the released `ByteConnect.exe`, not in this repository |
| Virtual display driver (`usbmmidd_v2`) | © Amyuni Technologies Inc., [amyuni.com](https://www.amyuni.com) | Its own license (`licenses/Amyuni-usbmmidd.txt`) | Not modified. Only in the released `ByteConnect.exe`, not in this repository |
| FFmpeg | [ffmpeg.org](https://ffmpeg.org) | `licenses/ffmpeg.txt` | Patches in `client/res/vcpkg/ffmpeg` |
| libvpx, libaom, libyuv, Opus, libjpeg-turbo | Their projects | `licenses/libvpx.txt`, `aom.txt`, `libyuv.txt`, `opus.txt`, `libjpeg-turbo.txt` | Patches, where there are any, in `client/res/vcpkg` |
| User interface framework | [Flutter](https://flutter.dev), © The Flutter Authors | BSD-3-Clause (`licenses/Flutter-BSD3.txt`) | Not modified |

This software uses code of FFmpeg, whose source code is available at [ffmpeg.org](https://ffmpeg.org/download.html).

All other Rust and Flutter libraries, with their exact versions, are listed in `client/Cargo.lock`, `link/Cargo.lock`, `lan/Cargo.lock` and `client/flutter/pubspec.lock`. Each comes with its own license.

## Changes to RustDesk (2026)

Name, icon and interface; connections without a server; proof of the password without sending it; Wake on LAN; sessions that survive a locked phone or a restart; staying reachable; fixed access; messages; LAN rooms; updates from the releases of this project.

## Source code & warranty

The complete corresponding source code of every released version is publicly available in this repository ([github.com/EgeGurkan/ByteConnect](https://github.com/EgeGurkan/ByteConnect)), at the tag of each release, under the GNU Affero General Public License v3.0.

This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU Affero General Public License v3.0 (`LICENSE`) for more details.
