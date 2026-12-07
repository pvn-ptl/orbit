# Orbit

A dual-pane file manager for macOS, written from scratch in Swift and AppKit. Tabs, a sidebar with your own
categories, a typeable address bar, a search language (`kind:pdf size:>10mb modified:<7d`), remote locations
(SFTP, FTP, WebDAV, SMB), and a few tools beside the files: Photo Desk for culling and importing camera cards,
a photo globe, Rewind for what you made and downloaded lately, and Mac Care for disk space and cleanup.

The full list is in [FEATURES.md](FEATURES.md).

## Build

Needs macOS 14 or later on Apple silicon, and Xcode or the Command Line Tools (Swift 6).

```sh
./scripts/build-app.sh          # builds dist/Orbit.app
open dist/Orbit.app
```

The app is signed ad hoc, not notarized. The first time, open it from Finder with right-click › Open, or allow it
in System Settings › Privacy & Security.

## Test

```sh
swift run OrbitChecks           # the logic checks
.build/release/Orbit --selftest # drives a real window over a throwaway folder
```

## Credits

- Mac Care is a front end for [Mole](https://github.com/tw93/mole) (GPL-3.0). Orbit runs the `mo` command you
  install yourself (`brew install mole`) and doesn't include any of its code.
- The photo globe's map comes from [Natural Earth](https://www.naturalearthdata.com) (public domain).

## License

MIT, see [LICENSE](LICENSE).
