<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="Orbit's icon: a steel ball in an engraved track around a folder">
</p>

<h1 align="center">Orbit</h1>

<p align="center">
  A two-pane file manager for the Mac, with a desk for your camera cards, a globe of your photos<br>
  and a way to ask what you were working on last week.
</p>

<p align="center">
  <a href="#build-it">Build it</a> ·
  <a href="FEATURES.md">Every feature</a> ·
  <a href="#keys">Keys</a>
</p>

![Orbit with two panes: a folder tree on the left, photo thumbnails on the right](docs/hero.png)

Orbit is a native macOS app written from scratch in Swift and AppKit. You get two panes and tabs, a sidebar you arrange
yourself, a path bar you can type into, and copies and moves you can pause, resume and undo. Next to the files are tools
for photographers and for keeping a Mac tidy. There are no accounts, no analytics and no update server.

## Search as you type

![Typing kind:pdf into the search button lists every PDF below the folder](docs/search.gif)

Press ⌘F, or click the round button in the corner, and start typing. Results stream in from every folder below the one
you're in. Plain words match names, and a small language narrows things down: `kind:pdf`, `ext:raf`, `size:>2mb`,
`modified:<7d`, `-draft` and `"exact phrase"`. ⇧⌘F opens filter cards for name, kind, dates and size.

## A preview that follows the selection

![Stepping through photos with the arrow keys while the preview pane shows each one with its histogram](docs/preview.gif)

Select something and the preview pane opens by itself. It shows photos with a histogram and the camera's settings, plays
video and audio, and shows PDFs, text, code and folder overviews. Select nothing and it closes again. ⌘P keeps it out of
the way.

## Rewind: what was I working on?

![Asking "the pdf I downloaded last week" finds two PDFs and lights up the hours they came in](docs/rewind.gif)

Rewind lays out the last 30 days as sessions per project, with the files you created, edited, opened and downloaded.
Ask in plain words: "the pdf I downloaded last week", "photos from saturday", "what I worked on yesterday afternoon".
Rewind works the answer out on your Mac from dates Spotlight already keeps. Nothing is recorded, and there's no model and
no server involved. ⌥⌘Y.

## Photo Desk

![Photo Desk showing a shooting day of six photos, two marked soft, with focus, histogram and import settings](docs/photo-desk.png)

Put in an SD or CFexpress card, or plug in a camera, and Photo Desk opens:

- It pairs RAW with JPEG, groups bursts and shooting days, and flags soft frames.
- Pick, reject and rate from the keyboard, and compare two to four shots side by side.
- Import with your own folder and file name templates, and optionally make a backup copy and verify it.
- It skips what you've already imported, and saves ratings in XMP files Lightroom reads.

⌥⌘I.

## Photo Globe

![A globe of photo locations with a ring of every photo in time order and a list of seven places](docs/photo-globe.png)

Your geotagged photos on a planet drawn from Natural Earth's map data. Places are grouped from the names in the files.
Play the Years lights up each spot when its photos were taken. You can also browse by what's in the pictures
(mountains, lakes, deserts) or by colour, or find look-alikes taken far apart. Photos without a location can be placed
from your phone's positions at the same time. ⌥⌘G.

## Applications, as a gallery

![The Applications folder as a gallery of app tiles, with cards for open apps, Apple silicon and the largest app](docs/gallery.png)

Open /Applications, or any folder that's mostly apps, and you get a gallery instead of a list. It shows what's running,
what you haven't opened in three months and how much space that takes, Intel apps that still need Rosetta, and every app's
version, size and when you last opened it.

## Mac Care

![Mac Care's status page: a health score of 100, processor, memory, disk, network and the busiest apps](docs/mac-care.png)

A window over [Mole](https://github.com/tw93/mole): health and live status, cleanup with a checklist sorted by how safe
each item is, an app uninstaller that shows every file it will remove before it asks, a disk space map, build leftovers
in your projects, and old installers. Nothing runs in Terminal. Install Mole first with `brew install mole`. ⌃⌘M.

## And the rest

- **Tabs and panes**: as many panes per tab as you like. Drag to resize or reorder them, and ⇧⌘T reopens a closed tab.
- **Copies and moves**: a jobs list with speed and progress, plus pause, resume and retry. Name clashes show both
  files side by side, and undo covers the last 100 actions.
- **Address bar**: type or paste a path, with Tab completion and your recent folders.
- **Cloud folders**: iCloud Drive, Dropbox, Google Drive and OneDrive, with sync badges and Download Now.
- **Remote**: SFTP, FTP and FTPS, WebDAV and SMB, with passwords kept in the Keychain. This part is still early and
  hasn't been tried against many servers yet.
- **Workspaces**: save a window's tabs and panes and bring them back with ⌘K.
- **Themes**: dark and light, or make your own from JSON files.
- **Default file browser**: "Show in Finder" requests from other apps open in Orbit. As an experiment, Open and Save
  dialogs can start in Orbit's current folder.

The full list, with every setting and shortcut, is in [FEATURES.md](FEATURES.md).

## Keys

| Action | Keys |
| --- | --- |
| New tab / new pane left / right | ⌘T · ⌘[ · ⌘] |
| Search / advanced search | ⌘F · ⇧⌘F |
| Copy / move to the other pane | ⇧⌘C · ⇧⌘M (or F5 · F6) |
| List / grid | ⌘L · ⌘G |
| Hidden files | ⇧⌘. |
| Quick Look | Space |
| Rewind · Photo Desk · Photo Globe · Mac Care | ⌥⌘Y · ⌥⌘I · ⌥⌘G · ⌃⌘M |

## Build it

Orbit needs macOS 14 or later on Apple silicon, and Xcode or the Command Line Tools (Swift 6).

```sh
git clone https://github.com/pvn-ptl/orbit.git
cd orbit
./scripts/build-app.sh          # builds dist/Orbit.app
open dist/Orbit.app
```

The app is signed ad hoc, not notarized. The first time, open it from Finder with right-click › Open, or allow it in
System Settings › Privacy & Security.

## Test

```sh
swift run OrbitChecks           # the logic checks
.build/release/Orbit --selftest # drives a real window over a throwaway folder
```

The screenshots and GIFs come from a made-up home folder. `scripts/make-demo-home.swift` draws the photos and writes
the files, then `Orbit --snapshot` records each screen against that folder. They don't show anyone's real files.

## Credits

- Mac Care is a front end for [Mole](https://github.com/tw93/mole) (GPL-3.0). Orbit runs the `mo` command you install
  yourself and doesn't include any of its code.
- The photo globe's map comes from [Natural Earth](https://www.naturalearthdata.com) (public domain).

## License

MIT, see [LICENSE](LICENSE).
