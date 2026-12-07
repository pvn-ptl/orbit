# Orbit features

Orbit is a personal macOS file manager written from scratch in Swift + AppKit: dual panes, tabs, a sidebar,
remote locations, and tools for photos, disk care and recent work. It has no trial, licensing, update server or
analytics.

Status: `[x]` done · `[~]` partly done (see note) · `[ ]` not started. Shortcuts use ⌘ ⌥ ⌃ ⇧.

M1–M6 are built (2026-12-05). Remote locations (M5) are implemented but haven't been tried against a live
server yet. Orbit also has: a Windows-style address bar (type or paste a path, Tab completion,
recents, copy), a search language (`kind:` `ext:` `size:>2mb` `modified:<7d` `-word` `"phrases"`) with
relevance ranking, window-size scaling of every icon and text (tuned up to 34" ultrawides), MX Master 4
haptics on hover through the HapticWeb plug-in, a pointer-following halo behind the window, and its own icon set.

## Building and testing

- `./scripts/build-app.sh` builds `dist/Orbit.app` (Apple silicon, ad-hoc signed).
- `swift run OrbitChecks` runs the logic checks (names, sizes, dates, sorting, file operations, sidebar, session).
- `.build/debug/Orbit --selftest` drives a real window over a throwaway folder (panes, tabs, sorting, hidden files,
  create/rename/duplicate/delete, copy/move/paste, grid, navigation, jobs, name clashes, undo/redo,
  search, Applications gallery, Rewind, address bar, Calculate Size, Compress, preview, workspaces, window scaling, menus, session).
  It never touches your settings, session, sidebar or clipboard.
- `.build/debug/Orbit --icon-sheet out.png` renders every Orbit icon at list, sidebar and grid sizes, dark and light.
- `.build/debug/Orbit --snapshot out.png [--grid]` renders a window to an image; `--tool browse --folder /Applications`,
  `--tool rewind [--ask "…"]`, `--tool photos|globe|care…` render those windows. For the README's media:
  `--home H` (a demo home from `scripts/make-demo-home.swift`), `--backdrop IMG`, and `--record out.mov --demo search|preview|rewind`;
  `swift scripts/make-gif.swift out.mov out.gif` turns a clip into a GIF. `ORBIT_PERF=1` prints timings to stderr,
  and `--perf-drive` times key presses in Photo Desk and picking and frame rate on the globe.

## M1 — Core browser

### Window
- [x] Translucent window: blurs and darkens what's behind it; tint opacity comes from the theme
- [x] Tab bar in the title bar row beside the traffic lights, + to add a tab, Jobs button at the right
- [x] Full-screen windows are drawn opaque
- [x] Closing the last window doesn't quit the app
- [x] Reopen windows on launch: windows, tabs, panes, folders, views, sorts, expanded folders (not searches/selections)

### Tabs
- [x] ⌘T new tab copies the active tab: same pane count, each pane's view/sort/columns/icon size, starting at home
      (Inherit Defaults setting off → default pane count + default view/sort)
- [x] Tab title is the folder names of its panes ("Edits / Pictures")
- [x] ⌘W close tab (last tab closes the window); ⇧⌘T reopen closed tab with panes/folders/views in its old place, up to 10, forgotten at quit
- [x] ⌃Tab / ⌃⇧Tab next/previous tab; ⌘1–⌘8 tab N; ⌘9 last tab
- [x] With one pane in the tab, Tab / ⇧Tab switch tabs
- [x] Drag tabs to reorder; drop files on a tab's folder name, or hover to switch to it
- [x] ⇧⌘N new window with Default Pane Count panes (default 2)

### Panes
- [x] A tab holds side-by-side panes, two by default. Each pane has its own folder, history, view, sort, columns and icon size
- [x] ⌘[ / ⌘] new pane left/right of the active one, unlimited; ⌥⌘W close the active pane
- [x] Hover the line between panes or the outer edges → + button adds a pane there; dragging from + resizes
- [x] Hovering a pane's top edge shows a grip (drag to reorder) and × at its right end; side by side, the inactive pane's path is dimmed
- [x] Show Pane Buttons setting hides + and ×
- [x] Click a pane to activate it; Tab / ⇧Tab cycle panes
- [x] Drag the line between panes to resize; each tab keeps its own sizes
- [x] Drag a pane by its top bar to reorder; Esc during the drag puts it back
- [x] New panes open at Default Initial Path (home); right-click folder → Open in New Pane
- [x] Dim Non-focused Panes setting

### Navigation
- [x] Double-click or ⌘↓ opens; Return renames (doesn't open)
- [x] ⌘← back, ⌘→ forward, ⌘↑ parent; two-finger swipe and mouse back/forward buttons
- [x] ⌘-double-click a folder / ⌘-click a sidebar item or path-bar part → new tab; several folders → Open in New Tabs
- [x] Path bar breadcrumb ("This Mac › Users › …"); click a part to go there; drop files on a part
- [x] Click empty path-bar space → text field with the full path; ~ means home; Return goes, Esc reverts
- [x] Pathbar Mode: Inline (shorten names, hover for full; early folders fold into a “…” menu) / Wrap (every folder in full, onto more lines)
- [x] ⌘R refresh; folders refresh automatically when their contents change on disk

### List view (⌘L)
- [x] Columns: Name, Size, Kind, Date Modified, Date Created, Date Accessed, Date Added, Owner, Group, Permissions (Availability/Size on Disk in M6, Containing Folder for search results in M3)
- [x] Header right-click: toggle columns, Size "X" to Fit, Size All Columns to Fit, Reset Column Widths, Auto-Close Columns
- [x] Drag headers to reorder (Name stays first); drag dividers to resize (Name takes the remaining room); double-click a divider to fit
- [x] Narrow pane: columns shorten first (dates lose time, sizes lose decimals, permissions go octal), then close from the right; +N in the header lists hidden ones
- [x] Triangle opens a folder in place; → opens selected folders, ← closes; nested open folders are remembered
- [x] Animate Opening and Closing Folders setting (on)
- [x] Three icon sizes, small/medium/large, via ⌘= ⌘- ⌘0; rows grow with the icons
- [x] Alternating Row Backgrounds setting
- [x] Drag across rows to select; ⌘-drag adds/removes
- [x] App bundles show "Application" as their kind; packages behave as single items

### Grid view (⌘G)
- [x] Strict-order icon grid (no free placement); thumbnails for images/videos/PDFs
- [x] ⌘= ⌘- ⌘0 in small steps, plus trackpad pinch; Item Spacing setting
- [x] Box (marquee) selection; ⌘ adds/removes
- [x] No sizes in grid view

### Sorting
- [x] ⌥⌘1 Name, ⌥⌘2 Kind, ⌥⌘3 Modified, ⌥⌘4 Created, ⌥⌘5 Accessed, ⌥⌘6 Size, ⌥⌘7 Date Added; View › Sort lists all of them
- [x] Dates/sizes default to newest/largest first, others to A→Z; choosing the active sort again, or clicking its header, reverses it
- [x] Folders above files (Separate Files and Folders setting)

### Hidden files
- [x] ⇧⌘. toggles hidden files in every pane and window; hidden files dimmed (Dim Hidden Files setting)
- [x] .DS_Store, ._ files and other macOS bookkeeping files stay hidden unless switched on separately

### Creating, renaming, deleting
- [x] ⌘N new file, ⌥⌘N new folder: an empty inline name field where it'll go; Return creates, Esc cancels
- [x] In list view, creating while an expanded folder (or an item inside it) is selected creates inside that folder
- [x] ⌃⌥⌘N New Folder with Selection
- [x] Rename (Return / File › Rename) selects the name up to the extension; renaming to the same name is not an error
- [x] ⌘D Duplicate → "notes 2.txt", never asks
- [x] ⌃⌘A Create Symlink → "notes.txt alias"
- [x] ⌘⌫ Move to Trash; ⇧⌘⌫ Delete Permanently, which asks first (Warn Before Permanently Deleting setting)
- [x] Copy Path; Share (system share sheet); Services submenu
- [x] Open With lists apps for folders too; Open in Terminal (Terminal App setting) for folders and pane background
- [x] Edit › Select All ⌘A, Invert Selection

### Clipboard and drag-and-drop
- [x] ⌘X then ⌘V moves; ⌘C then ⌘V copies (clipboard kept); ⌘C then ⌥⌘V moves; a move empties the clipboard
- [x] Cut writes the files to the system clipboard plus an internal cut flag; pasting elsewhere copies
- [x] Paste goes into the pane folder, or into a selected expanded folder; Paste Into / Move Into on folders
- [x] Pasting copies into their own folder keeps both ("notes 2.txt")
- [x] Move Behavior setting: Both / Cut-Paste / Copy-Move
- [x] Drop: same volume moves, other volume copies; ⌥ copies, ⌘ moves
- [x] Drop targets: folders in list/grid (spring-open on hover), empty pane area, path-bar parts, tabs, sidebar folders/drives
- [x] Drag files out to other apps

### Sidebar
- [x] User categories at the top (starts with Favorites); categories and their folders are shared by all windows
- [x] Drag folders in (files in the drag are ignored); drop on a folder's name moves files into it, hover opens it
- [x] Reorder folders by drag; dragging into another category copies the entry
- [x] Right-click folder: Remove (folder untouched), Open in New Tab/Pane
- [x] New Category field below the last category; names must be unique (case-insensitive)
- [x] Category menu: Rename, Move Up, Move Down, Remove Category (asks first); drag headings to reorder
- [x] Click a heading to collapse (per window); missing folders dimmed
- [x] Volumes section: startup disk first, then other drives; Eject; used/total space (Inline / Usage Bar / Off)
- [x] ⌃⌘S toggle sidebar; drag edge to resize (fixed width as the window resizes); drag mostly closed to hide
- [x] Settings: Show Sidebar, Show Volumes, Reset to Default

### Quick Look, status bar
- [x] Space opens Quick Look; it follows the selection
- [x] Status bar (setting): item count, selected count and size, free space

## M2 — Jobs, transfers, undo
- [x] Job Manager: ring in the tab bar spins with overall progress; list of jobs shared by all windows
- [x] Transfer rows: "Copying X and 2 more" (hover for list), from/to folders (click to open with files selected), bytes, speed, current file, status text
- [x] Pause / Resume / Cancel (a cancelled transfer can be resumed until Discarded); finished jobs stay until dismissed
- [x] Needs Attention: failed items with reasons, toast in every window, Retry (▶) / Discard (×, cleans partial files)
- [x] Resume continues partly-copied files
- [x] Quitting with unfinished jobs asks: Keep Transferring / Quit Anyway; paused jobs: Cancel / Quit Anyway; compress etc.: Keep Working / Quit Anyway
- [x] Moves across volumes: copy everything, then delete sources (Move Source Deletion: Safe / Concurrent)
- [x] Transfer Conflict Resolver window: both files side by side (preview, path, created/modified/accessed, size);
      Skip this File / Overwrite Destination File / Abort Transfer / … Keep Both, Overwrite All, Skip All, Keep Both for All
- [x] Folder conflicts: Skip / Keep Both / Merge (nested same-name folders merge silently), … Move Existing to Trash and Replace;
      apps/packages and links: Skip / Keep Both / Replace
- [x] Undo/Redo (⌘Z / ⇧⌘Z): one app-wide history of the last 100 actions, menu names the action; Trash, moves, copies, duplicate, compress;
      partial-undo sheet when some items changed since; Stop and Put Back for running transfers (Jobs list)
      new file/folder/symlink, new folder with selection, rename; safety checks against the disk; partial-undo sheet with Skip This Action;
      undoing a running transfer offers Stop and Put Back / Stop and Remove
- [x] ⇧⌘S Calculate Size for selected folders (shown in Size column, preview pane, status bar)
- [x] Compress → zip naming rules (single item, several from one folder with rename field, mixed → Archive.zip), as a job
- [x] Dropzone at the bottom of the sidebar: holds one drop per window, drag out as one drag, empties when dragged from
- [x] ⇧⌘C Copy to Other Pane, ⇧⌘M Move to Other Pane, F5/F6; "other pane" = the last used one (runs as a job)
- [x] Toasts

## M3 — Search, preview pane
- [x] ⌘F name search (contains, case-insensitive) through the pane folder recursively, results streamed into the pane, field remembers text per pane
- [x] ⇧⌘F Advanced Search: filter cards (Name, Kind, Modified/Created/Accessed, Size), AND/OR, ⌥Return add filter, ⌘Return run, kept per pane
- [x] Results: "Search Results" tab title, Containing Folder column (clickable), Navigate into/Open Enclosing Folder in New Pane/Tab, ⌘← leaves, ⌘R reruns; search job in Job Manager with counts and ×
- [—] Finder colour tags: removed in 0.9.0 at the user's request (dots, ⌃1–⌃7, Tags column, sidebar section, Filter by Tag, Tags settings,
      tinted folders). Tags already on files are left alone, and copies still keep them. Older saved columns/sidebar orders load without them.
- [x] Preview pane (⌘P): images, video player, audio player, PDF with zoom, thumbnails otherwise, stack for multi-select
- [x] File details with hover-Copy, size with exact bytes, Calculate Size for folders
- [x] Media section: camera, lens, exposure bar (ISO, focal length, EV, aperture, shutter), date taken, dimensions, location + Show in Maps, Show All Metadata; video and music details
- [x] Permissions editor: rwx checkboxes, octal field, Apply/Revert, mixed state for multi-select

## M4 — Themes, settings, workspaces
- [x] Settings window: General, Appearance, Haptics, Workspaces, About
- [x] Themes: built-in dark/light, Match System/Light/Dark, Apply as Light/Dark/Both, New Theme (copies current), editor for Background,
      Text (Auto), Primary (Auto), Selection, Destructive, Appearance, Corner Radius, Window Opacity, Override Window Opacity;
      themes are JSON files in a themes folder, picked up live; delete moves to Trash
- [x] Text Size: Default / Large / Larger
- [x] Dates: Show Relative Times For, Use Today & Yesterday, Timestamp Format presets + Custom tokens with live preview, progressive shortening
- [x] Size Units: Decimal / Binary
- [x] All General settings (default pane count, initial path, inherit defaults, default view/sort, separate folders, terminal app, move behavior,
      move source deletion, warn before permanent delete, reopen windows, show sidebar/preview pane, sidebar sections, hidden-file switches)
- [x] Workspaces: ⌘S Save / Update, ⌥⇧⌘S Save As, ⌘K picker (fuzzy name/folder match, Return / ⇧Return new window), tab-bar button,
      Restore Previous Window (10 steps), Restore Saved Layout, Manage (Rename, Duplicate, Delete + Restore Deleted, Restore Previous Saved Version),
      pin to sidebar categories

## M5 — Remote locations
- [x] Connect dialog (⇧⌘K): SFTP (password / private key / SSH agent), FTP, FTPS, WebDAV (HTTPS/HTTP, password/token/none), SMB 2/3 (share list);
      paste a URL to fill the form; Advanced: port, initial folder, per-protocol options; name and color
- [x] Save location (password in Keychain) or This Session; status light; Edit…, Disconnect, Remove Saved Location, pin
- [x] known_hosts checks for SFTP; trust-on-first-use certificate fingerprint for FTPS
- [x] Remote folders open in panes like local ones; copy/move between any locations with resume; Delete Immediately (no Trash)
- [x] Quick Look / preview for remote files up to ~8 MB; Download to preview
- [x] Open remote files in any app: working copy, watch for saves, upload after ~1 s, badge, Saved toast, conflict detection (Upload Anyway), Retry
- [x] Drag/paste remote files into other apps with lazy download
- [x] Network section: Bonjour discovery of file-sharing devices
- [x] Remote folders in sidebar categories (drag a folder from a server pane onto a category)

## M6 — Cloud, drives, system integration
- [x] Cloud section: iCloud Drive first, then File Provider locations (Dropbox, Google Drive, OneDrive)
- [x] Sync badges (online-only, uploading, conflict, error) with progress bars; folders aggregate what's moving inside them
- [x] Download Now / Remove Download; Availability and Size on Disk columns
- [x] Drive colors (remembered by volume identity); Location Indication (Outline / Soft glow)
- [x] Folders on unplugged drives dimmed; Retry / Locate Folder… when restoring
- [x] Default File Browser setting ("Reveal in Finder" requests come to Orbit)

## M7 — Beyond the core (asked for)
- [x] Automatic preview pane: opens by itself for the selection (images, video, audio, PDF, text/code, folders), closes when nothing is selected;
      ⌘P pauses it; zoomable images with histogram; folder overview
- [x] New tab style: active tab is a glowing pill chip (no underline bar); pane grabber instead of a top stripe
- [x] App icon: a machined dial, anodized purple, with a steel ball in an engraved track around a pressed-in folder; two other designs in scripts/make-icon.swift
- [x] Mouse back/forward buttons (MX Master 4 buttons 4/5) and three-finger swipes navigate the pane under the pointer
- [x] Mac Care (⌃⌘M), built on Mole (`mo`), redesigned in 0.10.0. Every step runs inside the window and no Terminal ever opens.
      Each tool has a planet icon that spins while it works.
  - Status (Earth): health score, processor per core, memory and swap, disks, network, battery, fans, processes, busiest apps.
  - Clean (comet): a checklist after every scan, with groups sorted by safety (Safe, Rebuilds, Can't undo) and then by size.
    - Presets: Recommended (everything but the Trash), Everything, Safe only, None.
    - Expand a group to untick single folders. Unticked items stay unticked when you scan again.
    - Unticked items are added to Mole's keep list (`~/.config/mole/whitelist`) for that one run only. The original file is put back afterwards and recovered if Orbit quits mid-run.
    - Protected Paths… edits the permanent keep list, starting from Mole's defaults.
  - Apps (Saturn):
    - Applications: filter chips (Unused for 3 months, Large ≥1 GB, Intel, Homebrew, App Store) and sort by Suggested, Name, Size or Last opened.
    - The Suggested sort groups apps into "Not opened in 3 months", "Made for Intel" and the rest. A "Tick Them" banner selects the unused ones.
    - The side panel shows when each app was last opened, when it was added, its architecture and source, and every file Mole would move to the Trash (from a dry run).
    - Before uninstalling, Orbit runs a dry run for exactly the ticked apps. Then it asks with the full file list. Then Mole runs in a pseudo-terminal: Orbit answers its prompts, and an administrator step shows Touch ID or a password sheet in the window. The password goes to sudo and is never kept.
    - Startup Items: items left behind by removed apps (pre-ticked), your own items, and items installed for everyone (handled in Login Items Settings). Removing one stops it with launchctl and moves its file to the Trash.
  - Disk Space (Jupiter): treemap with folders on the left and boxes on the right. Labels switch between dark and light for contrast.
  - Project Junk (Mars): `mo purge --dry-run`, grouped by project, with a note on what brings each folder back. Ticked folders go to the Trash.
  - Installers (Moon): a native scan of DMG, PKG and installer ZIP files. Installers for apps you already have, and those older than a month, are pre-ticked.
  - Optimize (Sun): Mole's task catalogue as a checklist, marked Will change, Look at this, Password or Always skipped. Unticked tasks go into `whitelist_optimize` for that run only.
- [x] Photo Desk (⌥⌘I): opens when an SD / CFexpress card or camera is connected; RAW+JPEG pairing, bursts, shooting days,
      sharpness check (soft frames), picks/rejects/stars/colors by key, loupe, 2–4-up compare, focus meter, histogram;
      import with folder/file templates, backup copy, skip already imported, XMP sidecars, verify, eject
- [x] Photo Globe (⌥⌘G), rebuilt in 0.8.0 after the user's reference reel (Austin Mann's "Lightyears"): a SceneKit planet of its own
  - surface from Natural Earth (public domain): shaded relief, ocean depth bands and contours, crisp 3D coastlines, borders, state lines, graticule,
    glowing rim, stars — `swift scripts/make-globe.swift <data> macos/Globe` regenerates macos/Globe/earth.jpg + lines.bin (bundled in Resources/Globe)
  - photos as light: glowing pools with sunflowers of tiny prints (Lights), columns sized by count (Bars), buildings of prints (Towers),
    Apple's satellite map kept as a fourth style; a ring of every photo in time order orbits the planet, with year marks
  - Play the Years (photos light up where and when they were made, big year label), Journey, Photos That Rhyme (Vision feature-print look-alikes
    made far apart, drawn as arcs, listed with distances), floating place names when zoomed in, opening title with photo/state/country counts
  - Look: islands of prints by what Vision sees (Mountains, Lakes and rivers, Deserts and canyons…); Color: a hue/lightness/saturation space with a
    black-to-white axis and a colour nebula; search by content, place or year, with suggestion chips from the library
  - places list grouped by park/city from the names in the files; timeline filter; card with the spot's name; analysis cached in Photo Desk/looks.plist
- [x] Place Photos (Tools ▸ Place Photos…, or the globe's Place Photos button): lists photos without a location, matches each by capture time to
  known positions (phone photos in Lightroom's cloud catalog, read from a copy; geotagged pictures via Spotlight), search a place for the rest,
  writes GPS + IPTC/XMP place names (ExifTool when present; else lossless ImageIO for JPEG/HEIC/PNG/TIFF and an XMP sidecar for RAW), backing up each original first

- [x] 0.9.0 speed pass (release build, measured with `ORBIT_PERF=1`):
  - Photo Desk: capture data and sharpness remembered per file (`Photo Desk/shots.plist`), thumbnails cached on disk
    (`~/Library/Caches/io.github.pvn-ptl.orbit/Thumbs`, 1.5 GB cap) and loaded visible-first; arrow/rate/loupe keys redraw only what
    changed (13–40 ms → about 0.1 ms); colour labels (6–9) removed
  - Photo Globe: opens with the last photos for the folder, then checks Spotlight; the atlas and earth texture are cached; the map loads
    only for the Satellite style; picking is computed from the camera ray instead of SceneKit's hit test (16.7 ms → 0.01 ms)
  - Mac Care: Overview, Clean, Uninstall and Disk Space show the last results at once (`Mac Care/*.txt`) while Mole runs again
- [x] Applications gallery: a pane on /Applications, ~/Applications, /System/Applications or any folder that's mostly apps shows the apps
  instead of a list. Cards for what's open, apps not opened in 3 months and the space they take, Intel-only apps (Rosetta), and the largest;
  a Recently Used row; category shelves (from each app's own category) side by side; tiles with version, size on disk (measured once,
  remembered in `Apps/sizes.json`), last opened, a Dock-style dot for open apps, an INTEL chip. Filters (All, Open, Recent, Unused, Large,
  Intel, App Store), sort by category/name/last opened/size (size bars), type to find. Double-click opens; right-click: Show/Quit, Show
  Package Contents, Show in File List, Copy Path/Bundle ID, Uninstall with Mac Care, Move to Trash; drag to the Dock. Its selection is the
  pane's, so ⌘C, ⌘⌫, Space and the preview pane work. View › Show Apps as Gallery turns it off and on; the list button shows files here.
- [x] Rewind (⌥⌘Y, sidebar Tools): what you worked on over the last 30 days, from the dates Spotlight keeps (created, changed, last opened,
  added, where downloaded from). Nothing is recorded. Your folders only: app data in Library, build output, caches and packages are left out,
  and in cloud folders a sync doesn't count as work. Files become sessions per project (two folders down from home; Downloads and Desktop as
  a whole), split after 45 quiet minutes, with chips (created, edited, opened, downloaded, added), Quick Look thumbnails, Open Folder and
  Reopen (the folder in Orbit, the documents in their apps, or both). An activity strip shows every hour of the last 7/14/30 days: click a
  day or drag across hours to narrow. Ask in plain words, understood on the Mac without a model: "the pdf I downloaded from comcast last
  week", "photos from saturday", "what I worked on yesterday afternoon", "spreadsheets in november", "screenshots this morning"; it says how
  it read the question, lights the matching hours, and lists the files (↑↓, Return opens, ⌘Return shows in Orbit).

## Out of scope unless asked
Column view, bulk rename, archive browsing, S3, direct Google Drive/Dropbox APIs, checksum verification, saved searches.
