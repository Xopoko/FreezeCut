# Architecture

## Native Mac app

The Swift 6.4 package in `macOS/` builds the menu bar app and the command-line executable from the same sources. `scripts/build-macos.sh` packages the executable, icon, shared translation catalogs and localized permission prompts. The app runs as an accessory and sets `LSUIElement` in the bundle.

| Module under `macOS/Sources/FreezeCut` | Role |
| --- | --- |
| `Launch`, `Application`, `Menus`, `Shortcuts` | Parse commands, route desktop launches to the open instance, own windows and the status item, and register global Carbon hotkeys. Capture commands run independently. |
| `Capture` | Freeze displays with ScreenCaptureKit, overlay the selection in AppKit, crop across displays, and capture an individual window on click. |
| `Notification`, `ImageActions` | Show a nonactivating panel, drag PNGs through the pasteboard and save with the system save panel. |
| `Editor`, `OCR` | SwiftUI controls, an AppKit canvas, Core Graphics and Accelerate markup, and on-device Vision text recognition with selectable word bounds. |
| `Welcome`, `Preferences`, `Settings`, `Localization` | First launch, login registration, capture preferences and language. |
| `History`, `LibrarySource`, `LibraryUI` | Store original PNGs, thumbnails and metadata, and browse the captures on this Mac. |

The default profile is `~/.frameline`. The Store build uses its own container and the `APP_STORE` compilation condition. Both read the original capture format. The app reads language and capture options from the old `settings.json` until the first save. It stores the new choices in `preferences.json` and leaves the older file untouched.

The Mac app is local only. It has no library server, remote connections, uploads or sync, and the Store build needs no network entitlements. Library reads the original captures in `history` and the standard `library` folders under the current and legacy profiles. Each refresh builds an in-memory list of metadata so paging through the grid does not rescan the folders. Library connections and hosting described below apply to Windows and Linux.

## Windows and Linux app

Everything except `main.cpp` is built into the `freezecut_core` static library, which the app and the tests link.

| Module | Role |
| --- | --- |
| `main.cpp`, `singleinstance` | Parses the command line and routes window activation to the running desktop instance. Capture commands can run independently. |
| `application` | Owns the windows, tray, shortcuts, library client and hosted library. Keeps the latest capture available for editing. |
| `capture` | Grabs screens and lists available windows. Uses GDI and PrintWindow on Windows, Qt and XComposite on X11, and the screenshot portal on Wayland. |
| `regionselector` | Highlights the frontmost window under the pointer and handles clicks and drags across monitors with different scale factors. |
| `capturenotification` | Shows a temporary, non-activating thumbnail with edit, copy, save and dismiss actions. Dragging offers a full-resolution PNG file and image data to the destination. |
| `editor`, `annotations` | Editor window. Annotations are vectors applied to the image in order; undo keeps small pixel patches and replays from the original once they are evicted. |
| `imageactions`, `textscan` | The editor and Library viewer share image actions and a selectable text overlay. A worker runs Windows OCR or Tesseract on the displayed image. Word bounds stay in image pixels across zoom changes. |
| `shortcuts` | Global hotkeys: `RegisterHotKey` and a low-level hook for `Win+S` (`platform/windows_shortcuts`), the GlobalShortcuts portal on Wayland, XCB grabs on X11. |
| `settings`, `settingswindow` | `~/.frameline/settings.json`, library connection codes and the settings dialog. |
| `platform/autostart` | Manages launch at sign-in through Windows Run or an MSIX startup task, and XDG autostart on Linux. |
| `libraryclient`, `librarystorage`, `librarywindow` | Local screenshot history, optional upload queue and shared library connection, and the library browser. |
| `libraryserver` | Embedded library storage and API. |
| `libraryprotocol` | The token, screenshot ID and size rules that the client, the embedded server and the settings share. |
| `tailscale`, `tailrelay` | Detection of the private network and its addresses, and the relay that keeps library connections on it. |
| `theme` | Design tokens: light and dark palettes that follow the system, the type scale, the shared style sheet and painting helpers (shadows, viewfinder brackets, key caps). |
| `controls` | Self-painted controls used by every window: buttons, toggle, segmented control, floating islands, toasts, banners and empty states. |
| `pngexport` | PNG writing and the save dialog. |

`tools/shots.cpp` builds `freezecut_shots`, which renders each window and state to a PNG for visual review. Run `freezecut_shots <dir> [port token]` and pass a running library's port and token to include the grid and viewer. For the selection overlay, run `QT_QPA_PLATFORM=offscreen freezecut_shots <dir> --region`. `FREEZECUT_THEME=light` or `dark` overrides the system appearance.

Record the README demo with `freezecut_shots <editor-dir> --demo-editor` and `QT_QPA_PLATFORM=offscreen freezecut_shots <region-dir> --demo-region`. Each `frames.txt` records the cursor tip or crosshair center in the pixels of its matching PNG. The editor and region recordings can use different display scales.

Compose the GIF on Windows with PowerShell and FFmpeg.

```powershell
./scripts/compose-demo.ps1 -EditorFrames dist/demo/editor -RegionFrames dist/demo/region -OutputPath docs/media/demo.gif
```

Check a frame mid-drag in Region, Redact, Blur and Arrow. The hotspot should follow the moving corner or arrow tip. Check the result at its README size and watch the loop through the Copy confirmation.

Platform code sits behind `Q_OS_…` checks next to the feature it serves, or in `src/platform` when it needs a file of its own.

## Capturing

`FreezeCutApplication::beginCapture` hides FreezeCut's windows, waits for the compositor where needed, and asks `ScreenCapture` for frames. For region capture, `RegionSelector` also receives window bounds in stacking order. A drag crops the frozen frames. A click outside a target returns the clicked frame. A click on a window requests its pixels directly from the platform and reports an error if the window is unavailable. Window captures use the existing `region` library type for compatibility with shared servers.

Every successful capture goes to `~/.frameline/history` before the notification appears. Library reads that folder directly and can also show captures from older libraries hosted on this computer. Clicking the notification opens the pending image in the editor. Dismissing the notification leaves the image available through **Open FreezeCut** while the tray app runs.

On Windows and Linux with uploads enabled, closing the editor, replacing a capture or quitting queues the latest version. The original is queued immediately when notifications are off. `freezecut capture … --no-preview` queues the original immediately.

## Library queue

The queue is part of the Windows and Linux app. The client writes each capture (PNG, thumbnail, `metadata.json`) to a staging directory and then renames it into the queue, so a queued entry is always complete. Queues live in `~/.frameline/queues/<key>`. The key hashes the transport, destination, port and token so captures queued for one library stay with that library.

Several FreezeCut processes (tray, CLI, GNOME hotkey) may share a queue. Each entry is uploaded under a lock file, and before queueing or uploading the client rereads the saved settings so that a process started with old settings stops when archiving is turned off or the destination changes. Uploads use the capture's UUID, so retrying after a failure is safe: the server answers an identical retry with `204`.

For SSH destinations the client runs `ssh -L` with `BatchMode=yes` and `StrictHostKeyChecking=yes` and waits for a marker line before sending requests.

For Tailscale destinations, the client verifies that the address in the code is reachable through Tailscale. It relays HTTP through a local listener bound to the private route. If the private route is unavailable, uploads stay queued.

## Library servers

The embedded library runs in the Windows and Linux desktop process, including when FreezeCut starts in the tray at login. The application saves the hosting settings and starts the server again on subsequent launches. It stores each capture and its metadata under `~/.frameline/library` by default, separate from the standalone server's SQLite database.

The server listens on loopback for the local client. When sharing is enabled and Tailscale is connected, it also listens on the computer's verified Tailscale address. The connection code carries this address, the server port and a generated access token. Devices that receive the code need access to the same Tailscale network.

`server/freezecut_server.py` provides the same library API for separately managed deployments. It uses only the Python standard library, listens on loopback and checks the access token and upload limits. It stores images as files and metadata in SQLite. See the [standalone server instructions](../server/README.md).
