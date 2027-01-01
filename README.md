<p align="center">
  <img src="assets/icon.png" alt="Byte Connect icon" width="112" height="112"><br>
  <strong>Byte Connect</strong><br>
  Remote control, Remote Desktop (RDP), voice and video calls with noise suppression, screen sharing, casting to a TV, file transfer, messages and virtual LAN rooms. No account, no server of your own.
</p>

<p align="center">
  <a href="https://github.com/EgeGurkan/ByteConnect/releases/latest"><b>Download</b></a> ·
  <a href="#getting-started"><b>Getting started</b></a> ·
  <a href="#build-from-source"><b>Build</b></a> ·
  <a href="#license"><b>License</b></a>
</p>

<img width="1170" height="793" alt="GUI" src="https://github.com/user-attachments/assets/2b5939d6-3b9f-4f97-9406-d26a05b955b5" />

---

Byte Connect is built on the source code of [RustDesk](https://github.com/rustdesk/rustdesk) (AGPL-3.0). It is a personal project and **not affiliated with or endorsed by RustDesk**. The interface is available in English and Turkish.

## Contents

- [Download](#download)
- [Getting started](#getting-started)
- [Automatic updates](#automatic-updates)
- [Installing on Android](#installing-on-android)
- [How devices find each other](#how-devices-find-each-other)
- [What a device is made of](#what-a-device-is-made-of)
- [ID and password](#id-and-password)
- [LAN Bridge: virtual LAN rooms](#lan-bridge-virtual-lan-rooms)
- [Remote Desktop (RDP)](#remote-desktop-rdp)
- [Messages](#messages)
- [Calls and shared screens](#calls-and-shared-screens)
- [Casting to a TV](#casting-to-a-tv)
- [Staying reachable](#staying-reachable)
- [During a session](#during-a-session)
- [Security](#security)
- [Where data is stored](#where-data-is-stored)
- [Build from source](#build-from-source)
- [Components and versions](#components-and-versions)
- [Privacy and services of others](#privacy-and-services-of-others)
- [License](#license)
- [Disclaimer](#disclaimer)

## Download

Get the files from the [latest release](https://github.com/EgeGurkan/ByteConnect/releases/latest).

| File | For |
|---|---|
| `ByteConnect.exe` | Windows (64-bit). One file, runs without installation. It can install itself if you want it to. |
| `ByteConnect.apk` | Every Android device, if you do not know which of the two below it needs. A very small file that downloads the right one and installs it in its own place. Not for a device that has Byte Connect already. |
| `ByteConnect-<version>-64bit.apk` | Android phones and tablets (arm64), Android 5.1 or newer. |
| `ByteConnect-<version>-32bit.apk` | TV boxes and old devices with a 32-bit Android (armeabi-v7a), such as many with Android TV or Google TV. |

The files contain nothing personal: every installation creates its own key and ID on its first start.

## Getting started

1. Open `ByteConnect.exe` on the computer and install the APK on the phone. Give each device a name.
2. Enter the **ID** and the **password** of the device you want to reach.

That is all. The *Devices* tab holds the devices you added yourself. *Nearby* shows the devices that answer in the same network right now, *Recent Sessions* lists earlier connections. The list is only a convenience: it neither gives nor blocks access.

| Status | Meaning |
|---|---|
| **Connected** | The device can be reached from anywhere. |
| **Connecting** | The app just started or the network changed. |
| **No internet, local network only** | Only devices in the same network can connect. |
| **Connection failed** | There is no network. |

## Automatic updates

The app updates itself from the [latest release](https://github.com/EgeGurkan/ByteConnect/releases/latest) of this repository; only that one is kept. It looks shortly after the start, every 30 minutes, and when you return to the app.

| Where | What happens |
|---|---|
| **Windows, installed** | The background service downloads and installs the new version without a question. |
| **Windows, single file** | The file replaces itself and starts again. |
| **Android** | The app downloads the new version by itself and starts the installation. The first time, Android asks you to allow *Install unknown apps* for Byte Connect. Android 12 and newer then update without a question; Xiaomi phones and older versions want one tap on *Update*, and Google Play Protect may scan the new version first. |

- An update never starts during a session or a call, while a chat is open or a file is on its way, or within 30 seconds after you clicked or typed in the app. On Windows the window comes back as it was: open, minimized or in the notification area.
- Every download is compared with a list that is signed with an Ed25519 key. A file that was changed on the way, or on GitHub, is refused.
- Turn it off under *Settings › General › Updates*. *Check for Updates* on the same page looks right away.
- The check is a plain request to GitHub. It sends no ID and no other information about the device.

## Installing on Android

Google Play Protect may refuse the **first** installation with *"App blocked to protect your device"*. Remote control of a phone needs an Android accessibility service, and [Google blocks apps that declare one](https://developers.google.com/android/play-protect/warning-dev-guidance) when they are opened from a browser, a messaging app or a file manager. It does not mean that something was found in the app.

Installing from a computer works: turn on *USB debugging* on the phone and run

```
adb install ByteConnect-<version>-64bit.apk
```

Later versions are installed by the app itself.

**On a TV** the remote is enough. The arrows move a blue frame from button to button, *OK* opens, holding *OK* on a device opens its menu, and a text field opens the keyboard only with *OK*. Hold *Back* for a pointer that works like a mouse: *OK* clicks, holding *OK* is the right button, and pushing against the edge scrolls. A session starts with the pointer; there, holding *Back* sends the arrows to the other device instead, and *Back* leaves.

When another device controls a TV (Android 13 or newer), a click presses the button under it, dragging and the wheel become the arrows of the remote, and the TV shows a pointer. From a phone or tablet you choose between *Mouse mode* and *Touch mode* in the bar of the session, for every Android device you control.

## How devices find each other

Devices meet through the public relays of the [iroh](https://github.com/n0-computer/iroh) project and then talk to each other **directly**.

- **Speed:** picture and files go from device to device, at the speed of your network.
- **Changing networks:** when a phone moves from Wi-Fi to mobile data, the session pauses for a few seconds and goes on.
- **No direct way:** some mobile and company networks do not allow one. The data then passes through a shared relay, which is slow. The shield icon of the session tells you which way is used.
- **Who sees what:** the content is encrypted from device to device. A relay sees only IP addresses, times and the amount of data.
- **No guarantee:** the public relays are free and may be unavailable. Devices in the same network still reach each other.
- **Your own relay (optional):** run an [iroh-relay](https://github.com/n0-computer/iroh/tree/main/iroh-relay) and put its address in the `link-relays` option on every device.

## What a device is made of

*Info* in the menu of a device, and the button before *Send Ping* in a LAN room, show its system and build, processor, graphics card and its memory, RAM and version of Byte Connect. Every device looks itself up once when the app starts. It tells the result only to devices that it has in its list or had a session with, and to members of its rooms.

The CL of the RAM comes from the model number of the modules, because Windows does not tell it. Android tells neither the speed nor the CL. Graphics inside of the processor show only when the computer has no graphics card.

## ID and password

- The **one-time password** has 10 characters. It changes on every start, after every session and after 10 wrong attempts.
- The **permanent password** has at least 6 characters with upper case, lower case and punctuation.
- **Fixed access** gives a device a name of your choice instead of a random ID.
- When a connection breaks, the app tries again by itself. After a restart of the computer the same session returns without a password within 20 minutes, once.

## LAN Bridge: virtual LAN rooms

Computers and phones in a room see each other at `10.201.x.y` as if they were in the same house: for games, shared folders, printers and web pages.

- A device can be in up to 10 rooms, a room has up to 100 members. Each room is its own encrypted network.
- Join with the name and the password of the room, or leave the password empty to send a **join request**. Any member can accept or decline it. Room names are case-sensitive.
- Invite a device from its menu; it answers under *My Invitations*.
- Every member is equal and holds a copy of the room. It works without the device that created it and ends when the last member leaves.
- Removing somebody renews the secret key of the room. Change the password too if that person knows it.
- After 10 wrong passwords a device has to wait 5 minutes.
- **Shared folders and printers on Windows:** if the Windows account of a computer has a password, Windows asks for it (password-protected sharing stays on). If it has none, whatever is shared with everybody opens at once. While a room is open, `ByteConnectLAN` is set to *Private* and Network Discovery, automatic device setup, and File and Printer Sharing are enabled for private networks only (public networks stay closed), then restored afterwards.
- **Windows Firewall:** `ByteConnect.exe` and `ByteConnectLan.exe` automatically configure inbound and outbound allow rules for both private and public networks. On Windows, the **+** button in the *LAN Bridge* tab also lets you allow any `.exe`, `.msi`, or `.dll` game or application through Windows Firewall for all inbound and outbound traffic on all networks.
- The network adapter on Windows is called `ByteConnectLAN`.
- Android runs one VPN at a time, so other VPN apps stop while a room is open.
- Very old games that only speak IPX need IPXWrapper.

Members can reach the network shares and open ports of your device as in a home network. They **cannot** control it, lock it or shut it down without a session that you allowed. Do not share a room with people you do not know.

## Remote Desktop (RDP)

The *Remote Desktop (RDP)* tab connects to a Windows computer that does not have Byte Connect, such as the one at work. It needs Windows Pro, Enterprise or Server there, with Remote Desktop turned on.

- Enter the address and your Windows account once. A saved computer opens with one tap and does not ask again. Without *Save this computer in the list* it connects once and nothing is kept. **+** at the top adds more of them; beside it they can be searched, sorted, shown in another way, or marked and deleted together.
- If the computer is behind a VPN, turn that VPN on first. Android runs one VPN at a time, so leave the LAN rooms of Byte Connect meanwhile.
- **Copied text and files** can be turned on or off for every computer. They work only if the remote computer allows it too; many companies turn it off.
- On Windows, Alt+Tab, Alt+F4, the Windows key and Alt+Esc go to the remote computer while its window has the keyboard, and files can be dropped into the window. On a tablet they go there as in [any session](#during-a-session).
- **Speaker and microphone** are chosen for every computer: off, this device or the remote device. The menu of the session changes them for that session, which takes a few seconds. The sound plays on this device and the microphone is off until you choose something else. RDP itself cannot play the sound on both. On Android, RDP needs version 8 or later.
- The size of the picture follows the window, or is one from 1920x1080 to 3840x2160. More points give more room; *Size of Text and Icons* makes them bigger or smaller. Both can be changed in the menu of the session and are remembered for that computer. The FPS are up to the remote Windows, usually 30.
- On a slow connection the desktop picture stays away, and the app says so.
- While a session is open, neither side goes to sleep or locks its screen by itself. For the remote computer the pointer moves one point aside and back when nothing happened for a minute; it can be turned off for every computer. A company may have its own rules about locking.
- Computers that you opened stand in *Recent Sessions* too, marked **MRDP**.
- The app does not ask about the identity (certificate) of the computer, because Windows makes up its own. Use RDP only in networks that you trust or through a VPN.

The connection goes directly to the address that you enter, not through the relays. Ask your company whether other RDP programs are allowed.

## Messages

Devices that know each other, and members of the same room, can write to each other. Messages are encrypted from device to device and stored nowhere else. If the other device is off, the message waits on yours. Up to 1000 messages of the last 60 days are kept.

- **Sent, received, read:** under every message to a device you see how far it came. It counts as read when the other user has the chat in front of them.
- **Files:** the paper clip sends files of up to 100 MB each, and on Windows you can also drop them on the chat. A transfer that was cut off goes on where it stopped. A tap on a file saves it to your Downloads folder once, nothing is opened by itself. When a file of that name is there already, the new one is called `name - ByteConnect`. When the files of one device take more than 500 MB, or all of them more than 1 GB, the oldest make room.

- **Voice messages:** the microphone button records up to 10 minutes. Play them at 1 to 5 times the speed without a higher voice, and tap the wave to jump.
- **Emoji:** the button beside the text field, in every chat.
- **Edit and delete:** right-click a message, or hold it on Android. Your own messages can be edited for everyone, or deleted either on this device only or for everyone; messages of others go from this device only. The bin in the title empties a chat on this device. Versions before 1.7.6 keep the old text.

All chats stand in one list: the *Chats* tab in the top bar on both Windows and Android, with search, new chat (`+`), multi-select, view style, and sorting in the right corner. Whatever was written in last is on top by default.

- **New chat:** choose one person, or several for a **group chat**. A group can have a name. Up to 50 groups are possible, with up to 100 devices in each.
- **People:** everybody in a group can add and remove others, rename it and see who is in it. Whoever is added sees only what is written from then on. Whoever is removed keeps the chat to read, and nothing new comes. A device that is off gets the group once it is back, from any member that knows it.
- **Add somebody to the chat with one device:** that starts a new group. The chat of the two stays as it is.
- **Delete a chat:** right-click it on Windows, or swipe it to either side or hold it on Android (or use multi-select in the top bar). The messages go from this device only. With a group you leave it too, and the remaining members see a centered notice in the chat that your device left; a LAN room stays, and its chat shows again with the next message.
- Every device in a group needs version 1.7.9. An older one gets the group after its update.

All of it works in the chat of a group or a room too. There, every member keeps the files and fetches them from whichever member has them, up to 500 MB for each of them. An older version sees only the name of a file in a room.

## Calls and shared screens

The chat of a device, a group or a room has buttons for a **voice call**, a **video call** and **sharing a screen**.

- **It rings** on the other devices, with *Join* and *Decline*. In a room or a group anybody can come in later, as long as the call goes on.
- **It goes on** when you close the chat or use another app. A green bar leads back; only the red button ends it for you.
- **Share** a whole screen or one window on Windows, and the screen or, on Android 14 and newer, one app on Android. Choose the resolution and up to 240 pictures a second; what your screen does not have cannot be chosen. The sound can go along and be turned off and on meanwhile (Android 10 and newer). The voices of the call are left out of it.
- **Several people** can share at once. A shared screen stands as a card in the chat, and you see it once you press *Join* on the card, several of them beside each other. That also leads into the call if you are not in it yet. Each picture, also of a camera, can fill the screen or go into a small window that stays on top, and arrows lead from one to the next there. On Android 8 and newer it goes into that window by itself when you leave the app.
- **Take control:** the button on a screen that you watch asks the one who shares it. After *Allow* there, the session opens without a password; when you close it, you are back in the chat. It opens the whole device, not only the shared window, and only for the device that asked. It ends with the sharing or the call, and the red mouse button takes it back at any time. An Android device also needs *Input Control*, or you only see its screen.
- **How fast it gets** depends on the devices and the network. Every device sends its picture to each of the others by itself, so with many viewers choose less, and a slow relay is enough for voices only.
- **Sound:** *Settings → Sound and Picture* has the microphone, speaker and camera of every call, how loud both sides are, audio quality (**64, 128, 256 (default) or 384 kbps**), and a threshold below which your microphone is silent. *Test* plays your own voice back as the others would hear it. The same settings in a call change only that call. On Windows voice messages and the sound of a remote session use the same microphone and speaker, and on slow links remote audio steps down automatically (never below 64 kbps) and recovers once the link clears.
- **Noise suppression:** off, WebRTC (as before), a noise gate, RNNoise, GTCRN or DeepFilterNet. It works on your device, nothing is sent anywhere for it. A device that is too slow for one of the last two changes to RNNoise by itself.
- **Pictures and sound:** screens and cameras stand in boxes above the chat, and on a phone in a row that you swipe or move with the arrows. What a device can send is shared out among all who look. Sound always keeps priority over video (at least 64 kbps even on slow networks, with in-band FEC and continuous timestamps so games and videos stay in sync).
- **People:** a tap on a name in the call makes that person louder, quieter or mute, only for you. The headphones button turns off everybody and your microphone.
- **In the background:** voice and shared screen go on when the phone is locked or another app is open, and when the window on Windows is minimized or in the notification area. The camera pauses until you are back. On a device without a camera its buttons cannot be pressed. Android 15 and newer may end a shared screen when the phone locks.
- **A green dot** marks a room or device with a call. It blinks while you have not taken it.
- **Private:** voice and picture go over the same connection as everything else, encrypted from device to device and once more by WebRTC. Nobody in between can listen, and no member learns the address of another one from a call.

Android asks for the microphone and the camera with the first call. A phone rings while Byte Connect is running, also in the background.

## Casting to a TV

Shows the screen of this device on a TV in the same network. On Windows the cast icon sits on the right side of the bottom status bar in the left sidebar; on an Android phone or tablet it is under *Share screen*.

- **Chromecast:** choose the resolution (720p to 4K), 30 or 60 pictures a second and whether the sound goes along, then the TV. The app speaks to it directly, so no browser runs for it, and a graphics card or phone chip that can encode H.264 does the work. A TV that knows less gets less, and the window shows what it really gets. On Windows 10 2004+ / Windows 11, system audio is captured at full level before the PC's master volume and mute, so muting or lowering the computer's speaker does not affect the TV (control volume on the TV instead). Audio uses the quality chosen in *Settings → Sound and Picture* (default 256 kbps), keeps priority over video so higher video quality does not starve or desync sound, and steps down dynamically (to a 64 kbps floor) on slow networks before recovering once the link clears. The TV shows the picture a little later, because it keeps about half a second in reserve against a weak Wi-Fi.
- **Miracast:** opens the wireless display page of Windows or Android, such as Smart View. The system does the rest and chooses resolution and speed.
- Once casting starts you can hide the cast window while the stream keeps running in the background. The active cast appears in *Active Connections*, where you can reopen its details or stop it with the close button. Android asks before the screen may be seen, and may end it when the phone locks. The sound of an Android device needs Android 11.

Byte Connect cannot receive a cast.

## Staying reachable

- **Stay reachable** keeps a computer that is plugged in from going to sleep.
- On Android the **Background Service** keeps the device online while the app is closed, and starts again with the phone. It is on from the start; turn it off under *Settings > Enhancements*. It does not share the screen: that still needs *Share Screen*.
- **Installed**, the app runs as a service and can be reached on the lock screen and before anybody signs in. Stopping or starting the service in *Settings* happens in place without closing the window or resetting your settings or LAN Bridge rooms; if you stop the service and close the app, opening Byte Connect again automatically starts the service back up.
- **Wake on LAN** wakes a sleeping computer through your other devices in its network. Up to five of them send the signal together. It has to be enabled in the BIOS and in the settings of the network card, and you must have connected to the computer once before.

**Lock, sleep, restart and shut down** from the menu of a device work after you have connected to it once with its password (or were let in). It counts in this direction only. The switch for remote restart under *Settings › Security › Permissions* turns off sleep, restart and shutdown.

## During a session

- **Speaker:** the sound plays on both devices until you choose *Mute (Both Devices)*, *On This Device* or *On the Remote Device*; the choice is remembered for every device. Only the speaker of a Windows computer can be silent while its sound plays here. The sound keys of a phone or tablet change its own volume only.
- **Microphone:** off at the start of every session. *Only This Device* plays your voice through the speaker of the other device; meanwhile its own sound does not come here, or you would hear yourself. *Only the Remote Device* lets you hear the room over there, after somebody there accepted it.
- **Privacy mode** for Windows computers has two ways. *Black Screen* (Windows 10 2004 or newer) turns the screens black for whoever sits in front of them and locks the mouse and keyboard there, while you see and control everything as usual; Ctrl+P on that keyboard ends it. *Virtual Display* moves the session to a screen that exists only for you.
- **FPS:** the display menu offers 15, 30, 60, 120 and 240 FPS, as far as the screen of the other device can show them. *Automatic* is 30 FPS. The picture quality beside it changes only how much detail is sent, not the FPS or the resolution.
- **Resolution:** the same menu changes the resolution of the other screen, to any size that it supports. The choice is remembered for that device, and the screen gets its own size back when the session ends.
- **Awake:** as long as a session is open, neither device goes to sleep or locks its screen by itself, also when the window is minimized. Turn it off under *Settings*, for each direction.
- **Slow connection:** the picture becomes simpler first, then the FPS go down. The desktop picture of a Windows computer turns black for that session, and the app says so.
- **View Only** shows the other screen without sending your mouse and keyboard. **Lock Panning and Zoom** keeps the picture in its place on a touch screen.
- The session menu can restart, shut down or put the other computer to sleep.
- On a phone, *Send File* puts files in the *Downloads* folder of the computer while the session stays open.
- **Several connections at once:** on a phone or tablet the button beside *Hide Toolbar* in the bar of the session goes back to the menu and leaves the session open; in an RDP session it is *Active Connections* in the menu. The first tab, *Active Connections*, brings you back without connecting again. No picture is sent for a session that waits there. On a computer every session has its own window, and the same tab brings it to the front. An active TV cast also appears there so you can reopen its details or stop it.
- The small buttons at the edge open the keyboard, a mouse with a scroll strip and its three buttons, and the menu. They can be dragged. The back swipe of Android from the edge does nothing during a session, so it cannot end one by accident.
- **Esc, Alt+Tab, Alt+F4 and the Windows key** of a keyboard on a tablet reach the other device when Byte Connect is turned on under *Accessibility*. Only Esc and what is pressed together with Alt or the Windows key is taken over, and only during a session.
- **Alt+F4 with media keys:** some keyboards send "darker" where F4 is printed. Byte Connect knows the Samsung Book Cover Keyboard; for others open *Settings > Teach the F Keys* once and press them.
- **Rotate** in the display window (the screen icon of the menu) turns the phone or tablet and keeps it that way until you unlock it or the session ends. A tablet with Android 12 or later asks once for *Modify system settings* for this, and gets its own rotation setting back afterwards.
- To let others control a phone, start *Share Screen* and allow *Input Control* (the accessibility setting of Android). Android shows *Restricted setting* for apps from outside the Play Store: open *Settings › Apps › Byte Connect › ⋮ › Allow restricted settings*.

## Security

- You need the **ID and the password** of a device to connect. Whoever knows both has full control by default; limit it under *Settings › Security › Permissions*.
- **The password is never sent.** Both sides prove that they know it (SPAKE2), and the proof is bound to the encrypted connection.
- The ID is an address, not a secret.
- Unknown devices have to wait 60 minutes after 30 wrong attempts.
- A device that is not known here gets only a few connections and little memory, so it cannot keep the others out. It does not learn your ID either.
- When only certain IDs are allowed, an ID of a device that connected before counts for that very device only. After such a device was set up again, delete its old entry once.
- On Android, a link of a web page or another app connects to a device only after you said yes.
- Passwords of saved RDP computers are encrypted by Windows (DPAPI) or by the Android Keystore and can be read on that device only.
- Every device has its own secret key, created on the first start and stored encrypted.
- Logs are off by default, and Android cloud backup is disabled for the app.

Please report a vulnerability through [GitHub security advisories](https://github.com/EgeGurkan/ByteConnect/security/advisories/new), not in a public issue.

Use Byte Connect only on devices that are yours or whose owners agreed.

## Where data is stored

| Place | Content |
|---|---|
| `%LocalAppData%\ByteConnect\config` | Settings; secrets are encrypted for this computer |
| `%LocalAppData%\ByteConnect\config\link` | Key of the device, device list, messages and rooms, encrypted, each with a second copy (`.bak`) |
| `%LocalAppData%\ByteConnect\config\link\files` | Files of messages |
| `%LocalAppData%\ByteConnect\Portable` | The program unpacked by the single file. Once Byte Connect is installed, it removes this folder |
| `C:\Program Files\ByteConnect` | The program, when installed |
| Private storage of the app | Everything on Android |

## Build from source

| Folder | Content |
|---|---|
| `client/` | The app, based on RustDesk (Rust, Flutter) |
| `link/` | Connections between the devices, built on iroh |
| `noise/` | Noise suppression of the calls |
| `setup/` | The small `ByteConnect.apk` that fetches the right APK for a device |
| `lan/` | Network of the LAN rooms, built on EasyTier |
| `rdp/` | Remote Desktop sessions, built on IronRDP |
| `scripts/` | Build and release scripts (Windows) |
| `licenses/` | Licenses of the bundled components and libraries |
| `third_party/` | Changes to the Flutter SDK, and the Windows drivers for the build (`windows/`, not in this repository) |

**Tools:** Rust 1.75 (`client/`) and stable (`link/`, `lan/`, `rdp/`, `noise/`), `cargo-ndk`, Flutter 3.24.5, LLVM 15, vcpkg, Visual Studio 2022 with C++, Android SDK with NDK r28c, JDK 17, Python 3 with `brotli` and `cryptography`. The scripts look for them in the folder of `BYTECONNECT_TOOLS` (default `C:\rdbuild`); the exact places are in [`scripts/env.ps1`](scripts/env.ps1).

**Before the first build**

1. Install the libraries of `client/vcpkg.json` with vcpkg and the overlays in `client/res/vcpkg`. For 32-bit Android use the triplet `arm-neon-android` and call its folder in `installed` `arm-android`.
2. Create the bridge between Rust and Flutter with `flutter_rust_bridge_codegen` 1.80.1, from `client/src/flutter_ffi.rs`.
3. Put the 64-bit [`wintun.dll`](https://www.wintun.net/) into `third_party/windows/` and the Amyuni driver into `third_party/windows/usbmmidd_v2/`.
4. Apply `third_party/flutter/flutter-3.24.5.patch` to the Flutter SDK with `git apply` (change the path of `cmake.exe` in it to yours), and put the files of the [engine of RustDesk](https://github.com/rustdesk/engine/releases/download/main/windows-x64-release.zip) into its `bin/cache/artifacts/engine/windows-x64-release`.
5. Create your own Android key and describe it in `client/flutter/android/key.properties`.

**Build**

```powershell
.\scripts\build_all.ps1             # dist\ByteConnect.exe and the APKs
.\scripts\build_all.ps1 -NoEngine   # when link/, lan/, rdp/ and noise/ did not change
.\scripts\link.ps1 test             # tests of the connection engine
.\scripts\rdp.ps1 test              # tests of the Remote Desktop sessions
```

**Publish:** raise the version in `client/Cargo.toml`, `client/libs/portable/Cargo.toml`, `client/Cargo.lock` and `client/flutter/pubspec.yaml`, build, then run `python scripts/publish.py`. It signs the files and creates the release that the apps look for. When the libraries changed, run `python scripts/licenses.py` before.

A fork needs its own update key and repository: change `UPDATE_REPO_OWNER` and `UPDATE_REPO_NAME` in `client/src/common.rs`, the public key in `client/src/update_metadata.rs` and `REPO` in `scripts/publish.py`.

## Components and versions

| Project | Version | Used for |
|---|---|---|
| [RustDesk](https://github.com/rustdesk/rustdesk) | 1.5.5 and 27 later fixes | Remote control, files, clipboard |
| [iroh](https://github.com/n0-computer/iroh) | 1.7.0, slightly changed | Finding devices, encrypted connections |
| [EasyTier](https://github.com/EasyTier/EasyTier) | 2.7.2 | LAN rooms |
| [IronRDP](https://github.com/Devolutions/IronRDP) | 0.3 (`ironrdp-client`) | Remote Desktop sessions |
| [libvpx](https://github.com/webmproject/libvpx) | 1.15.2 with the fix for CVE-2026-2447 | VP8 and VP9 video |
| [libaom](https://aomedia.googlesource.com/aom) | 3.14.1 | AV1 video |
| [FFmpeg](https://ffmpeg.org) | 7.1.1 | Hardware H.264 and H.265 |
| [Opus](https://github.com/xiph/opus) | 1.5.2 | Sound |
| [libjpeg-turbo](https://github.com/libjpeg-turbo/libjpeg-turbo) | 3.2.0 | Camera picture |
| [libyuv](https://chromium.googlesource.com/libyuv/libyuv) | 1857 | Color conversion |
| [Wintun](https://www.wintun.net/) | 0.14.1 | Virtual network card on Windows |
| [RustCrypto SPAKE2](https://github.com/RustCrypto/PAKEs) | 0.4.0 | Proving the password |
| [GTCRN](https://github.com/Xiaobin-Rong/gtcrn), [DeepFilterNet](https://github.com/Rikorose/DeepFilterNet), [nnnoiseless](https://github.com/jneem/nnnoiseless) | 3 / 0.5 | Noise suppression |
| [WebRTC](https://webrtc.org) through [flutter_webrtc](https://github.com/flutter-webrtc/flutter-webrtc) | m150 / 1.8.0, slightly changed | Calls and shared screens |
| [Open Screen](https://chromium.googlesource.com/openscreen) | its protocol, written anew | Casting to a TV |
| [Flutter](https://flutter.dev) | 3.24.5, slightly changed | Interface |
| Amyuni `usbmmidd` | v2 | Virtual display on Windows, made by [Amyuni Technologies Inc.](https://www.amyuni.com) |

## Privacy and services of others

There is no account, no advertisement and no statistics, and the developer receives no data. To work, the app contacts these services, which see your IP address as every website does:

| Service | Used for |
|---|---|
| Relays and address service of [n0 / iroh](https://www.iroh.computer) | Finding devices, and carrying encrypted data when there is no direct way |
| STUN servers of Cloudflare, Google and Nextcloud | Finding a direct way between two devices |
| GitHub | Updates |

They belong to others, their own terms apply, and nobody promises that they stay available.

## License

Byte Connect is free software under the [GNU Affero General Public License v3.0](LICENSE), like RustDesk. You may use, change and share it. If you share a changed version, or let others use one over a network, you have to offer its source code under the same license.

The origin, copyright and license of every component, and what was changed, are in [NOTICE.md](NOTICE.md). The license texts are in [`licenses/`](licenses), and all of it is also inside the released files.

RustDesk and all other product names belong to their owners and are used only to describe where a part comes from or what it works with.

## Disclaimer

Byte Connect is provided **as is, without any warranty**, as sections 15 to 17 of the license say. As far as the law permits, the authors are not liable for any damage from its use, such as lost data, an interrupted connection or access by somebody who had your password.

Remote control is a powerful tool. Use it only on devices that are yours or whose owners agreed, and keep the laws of your country. Anybody who asks you on the phone or by message to install a remote control app and to tell the password is most likely a fraud.
