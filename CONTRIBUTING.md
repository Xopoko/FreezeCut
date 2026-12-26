# Contributing

Build and test as described in the [README](README.md#building). Run the server tests too if you touch the library.

On a Mac with a graphical session, set `FREEZECUT_TEST_WINDOW=1` when running `swift test` to include a ScreenCaptureKit test. It briefly opens and captures a solid-color panel owned by the test process.

The two text recognition tests first send a sample directly to Vision. If macOS cannot run that request, the suite reports the system error and skips those two tests. Run them on a physical Mac before release. Image preparation, word selection and copying are tested independently.

When changing capture or shortcuts, say which OS you tested on, and for Linux whether it was X11 or Wayland. Screenshots in issues and pull requests should use sample content, not your own desktop, settings, tokens or logs with personal paths.

Capture must keep working with no library configured. For upload changes, also try an unreachable server, a restart with captures still queued, and a destination change while a capture is queued. The macOS app and its tests live in `macOS/`. In the Windows and Linux client, platform-specific calls belong in `src/platform` or behind `Q_OS_…` checks; see [architecture](docs/architecture.md).
