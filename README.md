<p align="center">
  <img src="resources/FreezeCut.png" width="104" alt="FreezeCut icon">
</p>

<h1 align="center">FreezeCut</h1>

<p align="center">
  <strong>Capture it. Mark it up. Share it.</strong><br>
  A fast, native screenshot tool for Windows, macOS and Linux,<br>
  with a local screenshot library.
</p>

<p align="center">
  <a href="https://apps.microsoft.com/detail/9mz173h585q8"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/media/badge-windows-light.svg"><img src="docs/media/badge-windows-dark.svg" height="56" alt="Install FreezeCut for Windows from the Microsoft Store"></picture></a>
  <a href="https://github.com/Xopoko/FreezeCut/releases/download/v0.5.1/FreezeCut-0.5.1-macOS-universal.dmg"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/media/badge-macos-light.svg"><img src="docs/media/badge-macos-dark.svg" height="56" alt="Download FreezeCut for macOS (universal DMG)"></picture></a>
  <a href="https://snapcraft.io/freezecut"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/media/badge-ubuntu-light.svg"><img src="docs/media/badge-ubuntu-dark.svg" height="56" alt="Install FreezeCut on Ubuntu from the Snap Store"></picture></a>
</p>

<p align="center">
  <a href="https://github.com/Xopoko/FreezeCut/actions/workflows/build.yml"><img src="https://github.com/Xopoko/FreezeCut/actions/workflows/build.yml/badge.svg" alt="Build and test"></a>
  <img src="https://img.shields.io/badge/Swift-6.4-f05138?style=flat-square&labelColor=151a20" alt="Swift 6.4">
  <img src="https://img.shields.io/badge/Qt-6-5fe3b5?style=flat-square&labelColor=151a20" alt="Qt 6">
  <img src="https://img.shields.io/badge/C%2B%2B-20-5fe3b5?style=flat-square&labelColor=151a20" alt="C++20">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-5fe3b5?style=flat-square&labelColor=151a20" alt="MIT license"></a>
</p>

<p align="center">
  <img src="docs/media/demo.gif" width="880" alt="Capturing part of a sample API keys page, redacting the production key, blurring the test keys, adding an arrow and copying the result">
</p>

## Why FreezeCut

- **One shortcut away.** Press `⌘⌥⇧2` or `Ctrl+Alt+Shift+2` in any app. Click a highlighted window or drag over the frozen screen to capture a region.
- **Markup before sharing.** Redact covers sensitive details in the edited image. Blur softens details. Annotate with arrows, pen or rectangles, with full undo.
- **Copy text from a screenshot.** Scan on your device, then select words on the image or copy all the text at once.
- **Native on every desktop.** Swift, AppKit and SwiftUI on macOS, C++ and Qt Widgets on Windows and Linux. Capture, edit and save without an account. It follows your system's light or dark appearance.
- **Automatic local history.** Open Library to find your captures on this device. On Windows and Linux, the direct downloads can also share screenshots across devices through Tailscale or an existing SSH library.
- **Scriptable.** Capture from the command line or a desktop shortcut, straight to a PNG.

## A closer look

<table>
  <tr>
    <td width="50%"><img src="docs/media/region.png" alt="Region selection outlined with corner marks and a pixel-size label at the selection edge"></td>
    <td width="50%"><img src="docs/media/editor-themes.png" alt="The editor in dark and light themes, with annotation tools on the left and colors, stroke widths and zoom below the screenshot"></td>
  </tr>
  <tr>
    <td><strong>Select on a frozen screen.</strong> Crosshair guides line up the first corner and the badge shows the exact size in pixels.</td>
    <td><strong>Mark up in light or dark.</strong> Choose a tool on the left, then adjust its color or stroke width below the screenshot.</td>
  </tr>
  <tr>
    <td><img src="docs/media/library.png" alt="Library grid of screenshots from several devices"></td>
    <td><img src="docs/media/viewer.png" alt="Library viewer showing one screenshot full size"></td>
  </tr>
  <tr>
    <td><strong>Find past captures.</strong> Browse your screenshots newest first, with the device and time on each.</td>
    <td><strong>Open, copy, save again.</strong> Step through with the arrow keys, view at actual size, copy to the clipboard.</td>
  </tr>
</table>

## Install

Install FreezeCut from the [Microsoft Store](https://apps.microsoft.com/detail/9mz173h585q8) on Windows or the [Snap Store](https://snapcraft.io/freezecut) on Ubuntu.

[GitHub Releases](https://github.com/Xopoko/FreezeCut/releases/latest) offers a Windows ZIP, macOS DMG and Ubuntu DEB. On Windows, use the ZIP to sync your Library across devices.

Version 0.5.0 was released as Frameline. Its Windows launcher is `bin/FramelineGUI.exe`, its macOS app is `Frameline.app`, and its Ubuntu package is `frameline_0.5.0_amd64.deb`. Packages built from the current source use the following names.

- **Windows 10 1809+ / 11, x64**: extract the ZIP and run `bin/FreezeCutGUI.exe`. The CLI is `bin/freezecut.exe`.
- **macOS 14.4+**: move `FreezeCut.app` to Applications, allow it in **System Settings → Privacy & Security → Screen & System Audio Recording**, then reopen it.
- **Ubuntu 24.04, amd64**: `sudo apt install ./freezecut_<version>_amd64.deb`. Works on X11 and on GNOME Wayland through the screenshot portal.

FreezeCut was previously called Frameline and ScreenFrame. Quit the old app before opening FreezeCut for the first time. Your settings, local captures and library carry over, along with queued uploads on Windows and Linux. On Ubuntu the new package replaces `frameline` and `screenframe` and keeps both commands working. On macOS, grant screen recording permission if prompted.

## Usage

FreezeCut starts in English. To change the interface language, open **Settings → Language**, choose one of 33 options, and click **Save**. Quit FreezeCut from the menu bar or system tray and reopen it to apply the change. Text recognition uses its own language settings.

| Action | Windows and Linux | macOS |
| --- | --- | --- |
| Capture the screen under the pointer | `Ctrl+Alt+Shift+1` | `⌘⌥⇧1` |
| Capture a region or window | `Ctrl+Alt+Shift+2` | `⌘⌥⇧2` |

Global shortcuts work while FreezeCut is running, including from the tray. In **Settings** you can move region capture to the system key instead: `Win+S`, `⌘⇧5` or `Super+S`. On macOS, first turn off **Screenshot and recording options** under **System Settings → Keyboard → Keyboard Shortcuts → Screenshots**.

On macOS, FreezeCut stays in the menu bar and never shows a Dock icon. Choose **Open FreezeCut** from the menu bar to reopen the editor.

Turn on **Start FreezeCut when I sign in** in **Settings** and save to start FreezeCut in the tray at your next login. If you move the app to a new location, enable the setting from that copy.

Choose **Capture Region** and move the pointer over the frozen screen.

- **Click a highlighted window** to capture that window alone, including parts covered by other windows. FreezeCut reads the window when you click.
- **Drag and release** to capture exactly what was visible in the rectangle when the screen froze.
- **Click where no window is highlighted** to capture the display under the pointer. Press `Esc` or right-click to cancel.

FreezeCut copies the screenshot to the clipboard and shows a thumbnail for six seconds. Hover to keep it visible. **Drag the thumbnail** into a chat or folder to share a full-resolution PNG. Click it to edit, or use **Copy**, **Save…** or **×** directly. The original stays in Library. In **Settings → Capture**, you can switch **Show notification after capture** and **Copy screenshots to clipboard** on or off independently.

| In the editor | Keys |
| --- | --- |
| Arrow, Pen, Rectangle, Blur, Redact | `A` `P` `R` `B` `X` |
| Copy, save | `⌘C` `⌘S` / `Ctrl+C` `Ctrl+S` |
| Undo, redo | `⌘Z` `⇧⌘Z` / `Ctrl+Z` and `Ctrl+Y` (Windows) or `Ctrl+Shift+Z` (Linux) |
| Zoom | `+` `-`, `Ctrl`+scroll or pinch; `0` fits, `1` is actual size |

Use Redact rather than Blur for sensitive details. In the library viewer, `←` and `→` move between screenshots.

### Scan text

Open a screenshot in the editor or Library and click **Scan text** (`T`). Click a highlighted word or drag across words and lines. Use **Copy selection** (`Ctrl+C` or `⌘C`) or **Copy all text**. Press `Esc` or click **Done** to return to the image.

The editor scans the image with your edits applied. Library scans the version you opened, which may be the original capture. Highlights stay out of the saved image.

- **Windows** uses the recognition languages installed in Windows. If more than one is available, click the language code in the toolbar to scan again in another language.
- **macOS** uses Apple Vision with automatic language detection.
- **Ubuntu** uses Tesseract. The DEB and Snap include support for English and Russian. The DEB can also use an installed language pack matching your system language.

### Linux notes

Window highlighting on X11 needs a compositing window manager. On Wayland, the system screenshot picker controls window selection. If the portal returns a single desktop image, FreezeCut lets you drag for a region or click for the entire image. GNOME may also save a copy in Pictures.

On Wayland, automatic copying uses `wl-clipboard`, which is installed with the `.deb` package.

The Ubuntu 24.04 package uses that release's Qt 6.4, which does not report the system appearance, so FreezeCut stays dark there. Start it with `FREEZECUT_THEME=light` for the light appearance.

GNOME can run `freezecut capture region` on `Super+S` even when FreezeCut is closed:

```sh
python3 /usr/share/freezecut/configure-gnome-shortcut.py install   # or: status, remove
```

If the global shortcuts portal is missing, bind `freezecut capture full` and `freezecut capture region` as custom shortcuts in your desktop settings.

## Library

FreezeCut saves the original of each new capture on this device and shows it in **Library**. Open it from the editor, the tray or `freezecut library`.

On macOS, Library is local only. It shows the original captures in your history and can also read a library folder that an earlier version hosted on the same Mac. The app does not sync, upload or host screenshots, and it cannot open a library on another computer.

### Sync across devices on Windows and Linux

These steps apply to the Windows ZIP and Ubuntu DEB.

<img src="docs/media/settings.png" width="340" align="right" alt="FreezeCut settings with a shared library ready and a copy connection code button">

To share screenshots, open **Settings → Sync across devices → Host here** on the host computer and select **Create shared library**.

To connect another computer, including over the internet:

1. Install Tailscale on both computers and sign in with the same account. [Get Tailscale](https://tailscale.com/download)
2. On the computer with the library, turn on **Access from other devices**, select **Apply sharing**, then **Copy connection code**. If FreezeCut has not detected Tailscale yet, select **Check Tailscale**.
3. On the other computer, open **Settings → Sync across devices → Connect**, paste the code and select **Connect**. FreezeCut checks the connection before saving it. Keep the code private. It grants read and write access to your library.

If the connection check fails, make sure the library computer is awake, FreezeCut is running, and both computers are connected to Tailscale with the same account. **Start FreezeCut when I sign in** brings the library back when you sign in on its computer.

Enable **Upload screenshots from this device** for automatic uploads. FreezeCut uploads the final image when you close the editor, take another capture or quit. Failed uploads stay in the queue and retry. In Library, use **Shared** to browse the connected library.

For a separately managed server, choose **Advanced** and see the [standalone server instructions](server/README.md).

<br clear="right">

## Command line

```sh
freezecut                     # open the editor
freezecut --tray              # start in the tray
freezecut library
freezecut settings
freezecut capture full
freezecut capture region --output area.png
freezecut capture full --output shot.png --no-preview
```

On macOS the binary is `FreezeCut.app/Contents/MacOS/FreezeCut`. `--output` writes the unedited capture; `--no-preview` exits right after. Exit codes: `0` success, `1` error, `2` cancelled.

## Building

### macOS

Use Xcode 27 with Swift 6.4. The Mac app uses Apple frameworks and has no external package dependencies. Open [macOS/Package.swift](macOS/Package.swift) in Xcode to work on the source. From the repository root, run

```sh
swift test --package-path macOS
bash scripts/build-macos.sh build-macos
open build-macos/FreezeCut.app
```

Add `--universal` to the build command for an Apple Silicon and Intel bundle. Quit any other running copy before launching it. The app uses the existing profile and bundle identifier, and macOS may ask for Screen Recording permission again after a build or signature change. See [the release guide](docs/release.md#macos-app) for DMG and App Store builds.

### Windows and Linux

Requirements: CMake 3.21.1+, a C++20 compiler and Qt 6.4+ (Qt 6.8+ with MSVC on Windows). Pass `-DCMAKE_PREFIX_PATH=/path/to/Qt` if CMake does not find Qt.

```sh
sudo apt install build-essential cmake ninja-build qt6-base-dev qt6-wayland libx11-dev libxcb1-dev libxcb-composite0-dev libxcb-shape0-dev tesseract-ocr tesseract-ocr-rus  # Ubuntu
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build build
ctest --test-dir build --output-on-failure
python3 -B -m unittest discover -s server
```

`cmake --install build --prefix <dir>` stages a self-contained app on Windows. On Ubuntu, `cpack --config build/CPackConfig.cmake -B dist` builds the DEB.

The screenshots and demo above use the Qt interface. On Windows or Linux, `build/freezecut_shots <dir>` renders every window and state, and `--demo-editor` / `--demo-region` record the demo frames. See [architecture](docs/architecture.md).

## Contributing

Bug reports and pull requests are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) first, use sample content in screenshots, and report security issues privately as described in [SECURITY.md](SECURITY.md). More: [architecture](docs/architecture.md), [releasing](docs/release.md).

FreezeCut is MIT-licensed. Bundled Qt components keep their own licenses.
