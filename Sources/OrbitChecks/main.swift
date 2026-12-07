// Checks for OrbitCore. Run with `swift run OrbitChecks`; exits non-zero on any failure.
import Foundation
import OrbitCore

var failures = 0
var count = 0
func check(_ cond: @autoclosure () -> Bool, _ what: String, file: String = #file, line: Int = #line) {
    count += 1
    if !cond() { failures += 1; print("FAIL \(what) (line \(line))") }
}
func eq<T: Equatable>(_ a: T, _ b: T, _ what: String, line: Int = #line) {
    count += 1
    if a != b { failures += 1; print("FAIL \(what): got \(a), expected \(b) (line \(line))") }
}

let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-checks-\(UUID().uuidString)")
try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tmp) }
func touch(_ name: String, in dir: URL = tmp, _ text: String = "") -> URL {
    let u = dir.appendingPathComponent(name)
    try! text.write(to: u, atomically: true, encoding: .utf8)
    return u
}
func mkdir(_ name: String, in dir: URL = tmp) -> URL {
    let u = dir.appendingPathComponent(name, isDirectory: true)
    try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

// MARK: Names
do {
    let none: (String) -> Bool = { _ in false }
    eq(NameRules.nextNumbered("notes.txt", hasExtension: true, exists: none), "notes 2.txt", "duplicate name")
    eq(NameRules.nextNumbered("notes 2.txt", hasExtension: true, exists: none), "notes 3.txt", "duplicate continues the number")
    eq(NameRules.nextNumbered("Report 2024.pdf", hasExtension: true, exists: none), "Report 2024 2.pdf", "years aren't counters")
    eq(NameRules.nextNumbered("Photos", hasExtension: false, exists: none), "Photos 2", "folder")
    eq(NameRules.nextNumbered("v1.2", hasExtension: false, exists: none), "v1.2 2", "folder names with dots")
    eq(NameRules.nextNumbered("notes.txt", hasExtension: true, exists: { $0 == "notes 2.txt" }), "notes 3.txt", "skips taken numbers")
    eq(NameRules.nextNumbered(".zshrc", hasExtension: true, exists: none), ".zshrc 2", "dotfile")
    eq(NameRules.aliasName("notes.txt", exists: none), "notes.txt alias", "alias")
    eq(NameRules.aliasName("notes.txt", exists: { $0 == "notes.txt alias" }), "notes.txt alias 2", "second alias")
    eq(NameRules.renameSelection("notes.txt", hasExtension: true), NSRange(location: 0, length: 5), "rename selects stem")
    eq(NameRules.renameSelection("Photos", hasExtension: false), NSRange(location: 0, length: 6), "rename folder selects all")
    eq(NameRules.renameSelection("Report v1.2 final", hasExtension: true).length, 17, "spaces mean no extension")
    eq(NameRules.renameSelection("archive.tar.gz", hasExtension: true).length, 11, "last extension only")
    check(NameRules.problem(with: "a/b") != nil, "slash rejected")
    check(NameRules.problem(with: "  ") != nil, "blank rejected")
    check(NameRules.problem(with: "ok.txt") == nil, "plain name accepted")
}

// MARK: Sizes and dates
do {
    eq(SizeFormat.string(6_090_000, units: .decimal), "6.09 MB", "decimal MB")
    eq(SizeFormat.string(6_386_000, units: .binary), "6.09 MiB", "binary MiB")
    eq(DiskSpace.percentFree(free: 312_000_000_000, total: 494_000_000_000), "63%", "disk: percent free")
    eq(DiskSpace.percentFree(free: 2_000_000, total: 494_000_000_000), "<1%", "disk: never 0% while space is left")
    eq(DiskSpace.percentFree(free: 493_000_000_000, total: 494_000_000_000), "99%", "disk: never 100% while some is used")
    eq(DiskSpace.level(free: 312_000_000_000, total: 494_000_000_000, system: true), .fine, "disk: 63% free is fine")
    eq(DiskSpace.level(free: 60_000_000_000, total: 494_000_000_000, system: true), .low, "disk: 12% free is low")
    eq(DiskSpace.level(free: 20_000_000_000, total: 494_000_000_000, system: true), .critical, "disk: 4% free is critical")
    eq(DiskSpace.level(free: 20_000_000_000, total: 100_000_000_000, system: true), .low, "disk: startup disk under 25 GB is low")
    eq(DiskSpace.level(free: 10_000_000_000, total: 32_000_000_000, system: false), .fine, "disk: a 32 GB stick with 10 GB free is fine")
    eq(SizeFormat.string(512, units: .decimal), "512 bytes", "bytes")
    eq(SizeFormat.string(0, units: .decimal), "Zero bytes", "zero")
    eq(SizeFormat.string(6_090_000, units: .decimal, compact: true), "6 MB", "compact")
    eq(SizeFormat.string(999_999, units: .decimal), "1.00 MB", "rounding moves up a unit")
    eq(SizeFormat.exactBytes(6_091_234), "6,091,234 bytes", "exact bytes")

    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC")!
    let d = cal.date(from: DateComponents(year: 2026, month: 7, day: 8, hour: 1, minute: 28, second: 5))!
    eq(TimestampFormat.default.string(from: d, calendar: cal), "7/8/2026, 1:28 AM", "default timestamp")
    let custom = try! TimestampFormat("[Week of] MMM D")
    eq(custom.string(from: d, calendar: cal), "Week of Jul 8", "bracketed literal")
    let full = try! TimestampFormat("dddd, MMMM D, YYYY HH:mm:ss")
    eq(full.string(from: d, calendar: cal), "Wednesday, July 8, 2026 01:28:05", "long form")
    eq(full.shortened(1)!.string(from: d, calendar: cal), "July 8, 2026 01:28", "drop seconds and weekday")
    eq(full.shortened(2)!.string(from: d, calendar: cal), "Jul 8, 2026 01:28", "short month")
    eq(full.shortened(3)!.string(from: d, calendar: cal), "Jul 8, 2026", "drop time")
    eq(full.shortened(4)!.string(from: d, calendar: cal), "Jul 8, 26", "two-digit year")
    eq(TimestampFormat.default.shortened(3)!.string(from: d, calendar: cal), "7/8/2026", "default without time")
    check((try? TimestampFormat("[oops")) == nil, "unclosed bracket rejected")

    let disp = DateDisplay(relativeWithin: 3600)
    eq(disp.string(d.addingTimeInterval(-45 * 60), now: d, calendar: cal), "45m ago", "relative minutes")
    eq(disp.string(d.addingTimeInterval(-10), now: d, calendar: cal), "Just now", "just now")
    eq(disp.string(d.addingTimeInterval(-7200), now: d, calendar: cal), "7/7/2026, 11:28 PM", "past the threshold")
    let ty = DateDisplay(relativeWithin: 0, useTodayYesterday: true)
    eq(ty.string(d.addingTimeInterval(-3600), now: d, calendar: cal), "Today, 12:28 AM", "today")
    eq(DateDisplay.relative(5 * 86400), "5d ago", "days")
    eq(PermissionsFormat.symbolic(0o755, isDirectory: true), "drwxr-xr-x", "symbolic permissions")
    eq(PermissionsFormat.octal(0o644), "644", "octal permissions")
}

// MARK: Paths
do {
    let home = URL(fileURLWithPath: "/Users/me")
    let cur = URL(fileURLWithPath: "/Users/me/Documents")
    eq(PathInput.resolve("~/Downloads", relativeTo: cur, home: home)?.path, "/Users/me/Downloads", "tilde")
    eq(PathInput.resolve("~", relativeTo: cur, home: home)?.path, "/Users/me", "bare tilde")
    eq(PathInput.resolve("Projects/x", relativeTo: cur, home: home)?.path, "/Users/me/Documents/Projects/x", "relative")
    eq(PathInput.resolve("/tmp/../etc", relativeTo: cur, home: home)?.path, "/etc", "standardised")
    check(PathInput.resolve("   ", relativeTo: cur, home: home) == nil, "empty input")
    eq(PathInput.crumbs(for: URL(fileURLWithPath: "/Users/me")).map(\.title), ["This Mac", "Users", "me"], "crumbs")
    eq(PathInput.crumbs(for: URL(fileURLWithPath: "/Volumes/Backup/Photos")).map(\.title), ["Backup", "Photos"], "drive crumbs")
    eq(PathInput.crumbs(for: URL(fileURLWithPath: "/")).map(\.title), ["This Mac"], "root crumb")
    eq(PathInput.crumbs(for: URL(fileURLWithPath: "/Users/me/.Trash")).map(\.title), ["This Mac", "Users", "me", "Trash"], "the Trash is named as Finder does")
}

// MARK: Sorting
do {
    let dir = mkdir("sort")
    _ = mkdir("Beta", in: dir)
    _ = mkdir("alpha", in: dir)
    let small = touch("file10.txt", in: dir, "x")
    let big = touch("file2.txt", in: dir, String(repeating: "y", count: 500))
    try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1000)], ofItemAtPath: small.path)
    try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2000)], ofItemAtPath: big.path)
    let items = try! DirectoryLoader.list(dir, options: ListingOptions())
    eq(Sorter.sort(items, by: .byName, foldersFirst: true).map(\.name), ["alpha", "Beta", "file2.txt", "file10.txt"], "name, folders first, natural numbers")
    eq(Sorter.sort(items, by: .byName, foldersFirst: false).map(\.name), ["alpha", "Beta", "file2.txt", "file10.txt"], "mixed")
    eq(Sorter.sort(items, by: SortOrder(key: .size), foldersFirst: true).map(\.name), ["alpha", "Beta", "file2.txt", "file10.txt"], "size: largest first")
    eq(Sorter.sort(items, by: SortOrder(key: .modified), foldersFirst: true).suffix(2).map(\.name), ["file2.txt", "file10.txt"], "modified: newest first")
    eq(SortOrder(key: .size).ascending, false, "sizes start descending")
    eq(SortOrder.byName.choosing(.name), SortOrder(key: .name, ascending: false), "same key reverses")
    eq(SortOrder.byName.choosing(.modified), SortOrder(key: .modified, ascending: false), "new key uses its default")
    eq(items.first { $0.name == "alpha" }?.kind, "Folder", "folder kind")
    eq(items.first { $0.name == "file2.txt" }?.size, 500, "file size")
}

// MARK: Hidden files
do {
    let o = ListingOptions(showHidden: false)
    check(!o.includes(name: ".zshrc", isHidden: true), "dotfiles hidden by default")
    check(o.includes(name: "a.txt", isHidden: false), "normal files shown")
    let h = ListingOptions(showHidden: true)
    check(h.includes(name: ".zshrc", isHidden: true), "dotfiles shown when asked")
    check(!h.includes(name: ".DS_Store", isHidden: true), ".DS_Store still hidden")
    check(!h.includes(name: "._photo.jpg", isHidden: true), "AppleDouble still hidden")
    check(ListingOptions(showHidden: true, showDSStore: true).includes(name: ".DS_Store", isHidden: true), ".DS_Store switch")
}

// MARK: File operations
do {
    let dir = mkdir("ops")
    let f = try! FileOps.createFile(named: "notes.txt", in: dir)
    check((try? FileOps.createFile(named: "notes.txt", in: dir)) == nil, "create refuses to overwrite")
    eq(try! FileOps.duplicate(f).lastPathComponent, "notes 2.txt", "duplicate on disk")
    eq(try! FileOps.duplicate(f).lastPathComponent, "notes 3.txt", "second duplicate")
    eq(try! FileOps.createSymlink(to: f).lastPathComponent, "notes.txt alias", "symlink")
    let renamed = try! FileOps.rename(f, to: "Notes.txt")
    eq(renamed.lastPathComponent, "Notes.txt", "case-only rename")
    eq(try! FileOps.rename(renamed, to: "Notes.txt"), renamed, "renaming to the same name is fine")
    check((try? FileOps.rename(renamed, to: "notes 2.txt")) == nil, "rename refuses to overwrite")
    let a = touch("a.txt", in: dir), b = touch("b.txt", in: dir)
    let folder = try! FileOps.newFolder(named: "Bundle", in: dir, containing: [a, b])
    eq(Set(try! FileManager.default.contentsOfDirectory(atPath: folder.path)), ["a.txt", "b.txt"], "new folder with selection")
    let sub = try! FileOps.createFolder(named: "Sub", in: dir)
    check(FileOps.isSameOrInside(sub.appendingPathComponent("x"), sub), "inside")
    check(!FileOps.isSameOrInside(dir, sub), "not inside")
    check(FileOps.sameVolume(dir, sub), "same volume")
}

// MARK: Clipboard
do {
    let cut = CutState(changeCount: 5, urls: [])
    eq(CutState.pasteOp(cut: cut, clipboardChangeCount: 5, forceMove: false), .move, "cut then paste moves")
    eq(CutState.pasteOp(cut: cut, clipboardChangeCount: 6, forceMove: false), .copy, "clipboard changed since the cut")
    eq(CutState.pasteOp(cut: nil, clipboardChangeCount: 6, forceMove: false), .copy, "copy then paste copies")
    eq(CutState.pasteOp(cut: nil, clipboardChangeCount: 6, forceMove: true), .move, "copy then Move moves")
}

// MARK: Sidebar
do {
    var s = SidebarConfig.defaults(home: URL(fileURLWithPath: "/Users/me"))
    eq(s.categories.map(\.name), ["Favorites"], "default category")
    let fav = s.categories[0].id
    check((try? s.addCategory("favorites")) == nil, "category names are unique ignoring case")
    let work = try! s.addCategory("Work")
    s.addEntries(["/Users/me/Projects"], to: work, at: nil)
    s.addEntries(["/Users/me/Projects"], to: work, at: 0)
    eq(s.categories[1].entries.count, 1, "no duplicates within a category")
    let firstFav = s.categories[0].entries[0].id
    s.moveEntry(firstFav, toCategory: work, at: 0)
    eq(s.categories[1].entries.map(\.path), ["/Users/me", "/Users/me/Projects"], "dragging to another category copies")
    eq(s.categories[0].entries.count, 7, "the original stays")
    s.moveEntry(firstFav, toCategory: fav, at: 3)
    eq(s.categories[0].entries[2].path, "/Users/me", "reorder within a category")
    s.moveCategory(work, by: -1)
    eq(s.categories.map(\.name), ["Work", "Favorites"], "move category up")
    try! s.renameCategory(work, to: "Clients")
    eq(s.categories[0].name, "Clients", "rename category")
}

// MARK: Session state
do {
    var pane = PaneState(path: "/Users/me")
    pane.expanded = ["/Users/me/src"]
    let tab = TabState(panes: [pane, pane.copy(at: "/tmp")], activePane: 1)
    let session = SessionState(windows: [WindowState(tabs: [tab])])
    let data = try! JSONEncoder().encode(session)
    eq(try! JSONDecoder().decode(SessionState.self, from: data), session, "session round trip")
    eq(tab.fractions, [0.5, 0.5], "even split")
    eq(pane.copy(at: "/x").expanded, [], "copied panes start collapsed")
    let old = #"{"path":"/a","viewMode":"grid"}"#.data(using: .utf8)!
    let decoded = try! JSONDecoder().decode(PaneState.self, from: old)
    check(decoded.viewMode == .grid && decoded.columns.count == ColumnID.allCases.count, "older state files still load")
}

// MARK: Transfer engine
do {
    let root = mkdir("engine")
    let src = mkdir("src", in: root), dst = mkdir("dst", in: root)
    let big = src.appendingPathComponent("big.bin")
    FileManager.default.createFile(atPath: big.path, contents: Data(repeating: 7, count: 3_500_000))
    _ = touch("a.txt", in: src, "AAA")
    let sub = mkdir("sub", in: src)
    _ = touch("inner.txt", in: sub, "inner")
    _ = touch("a.txt", in: dst, "old")
    let existingSub = mkdir("sub", in: dst)
    _ = touch("keep.txt", in: existingSub, "keep")

    // Copy with a conflict answered "keep both" for a.txt, and the sub folder merged.
    let e = TransferEngine(op: .copy, sources: [big, src.appendingPathComponent("a.txt"), sub], destination: dst)
    var asked: [ConflictKind] = []
    e.resolve = { q in
        asked.append(q.kind)
        return q.kind == .folder ? ConflictDecision(.merge) : ConflictDecision(.keepBoth)
    }
    eq(e.run(control: TransferControl()), .finished, "copy finishes")
    eq(asked, [.file, .folder], "asked about the file clash and the folder clash")
    eq((try? Data(contentsOf: dst.appendingPathComponent("big.bin")))?.count, 3_500_000, "big file copied whole")
    eq(try? String(contentsOf: dst.appendingPathComponent("a.txt"), encoding: .utf8), "old", "keep both leaves the existing file")
    eq(try? String(contentsOf: dst.appendingPathComponent("a 2.txt"), encoding: .utf8), "AAA", "keep both makes “a 2.txt”")
    check(FileManager.default.fileExists(atPath: existingSub.appendingPathComponent("keep.txt").path)
          && FileManager.default.fileExists(atPath: existingSub.appendingPathComponent("inner.txt").path), "merge keeps both folders' contents")
    check(!(try! FileManager.default.contentsOfDirectory(atPath: dst.path)).contains { $0.hasSuffix(".orbitpart") }, "no partial files left")
    eq(e.progress.doneBytes, e.progress.totalBytes, "progress reaches the total")

    // Overwrite for all.
    let e2 = TransferEngine(op: .copy, sources: [src.appendingPathComponent("a.txt")], destination: dst)
    e2.resolve = { _ in ConflictDecision(.overwrite, forAll: true) }
    e2.run(control: TransferControl())
    eq(try? String(contentsOf: dst.appendingPathComponent("a.txt"), encoding: .utf8), "AAA", "overwrite replaces")

    // Copy into its own folder keeps both without asking.
    let e3 = TransferEngine(op: .copy, sources: [src.appendingPathComponent("a.txt")], destination: src)
    e3.resolve = { _ in check(false, "same-folder copy shouldn't ask"); return ConflictDecision(.skip) }
    e3.run(control: TransferControl())
    check(FileManager.default.fileExists(atPath: src.appendingPathComponent("a 2.txt").path), "same-folder copy → “a 2.txt”")

    // Folder into itself.
    let e4 = TransferEngine(op: .copy, sources: [sub], destination: sub)
    e4.run(control: TransferControl())
    check(e4.failures.first?.reason.contains("into itself") == true, "a folder can't go into itself")

    // Cancel part way, then resume: the partial file continues.
    let resumeDst = mkdir("resume", in: root)
    let control = TransferControl()
    let e5 = TransferEngine(op: .copy, sources: [big], destination: mkdir("x", in: root))
    _ = e5
    // Force the chunked path (not a clone) by copying across "volumes": write the partial by hand.
    let part = resumeDst.appendingPathComponent(".big.bin.orbitpart")
    FileManager.default.createFile(atPath: part.path, contents: Data(repeating: 7, count: 1_000_000))
    let e6 = TransferEngine(op: .copy, sources: [big], destination: resumeDst)
    control.cancel()
    eq(e6.run(control: control), .cancelled, "a cancelled run stops")
    control.reset()
    eq(e6.run(control: control), .finished, "and resumes")
    eq((try? Data(contentsOf: resumeDst.appendingPathComponent("big.bin")))?.count, 3_500_000, "resumed file is whole")

    // Move within a volume: a rename; skip leaves the source.
    let mv = mkdir("mv", in: root)
    let m1 = touch("m1.txt", in: src, "m")
    let e7 = TransferEngine(op: .move, sources: [m1], destination: mv)
    e7.run(control: TransferControl())
    check(!FileManager.default.fileExists(atPath: m1.path) && FileManager.default.fileExists(atPath: mv.appendingPathComponent("m1.txt").path), "move renames")
    eq(e7.placed.map(\.dest.lastPathComponent), ["m1.txt"], "move reports where it went")
    let m2 = touch("m1.txt", in: src, "again")
    let e8 = TransferEngine(op: .move, sources: [m2], destination: mv)
    e8.resolve = { _ in ConflictDecision(.skip) }
    e8.run(control: TransferControl())
    check(FileManager.default.fileExists(atPath: m2.path), "skipped move leaves the source")
    let e9 = TransferEngine(op: .move, sources: [m2], destination: mv)
    e9.resolve = { _ in ConflictDecision(.abort) }
    eq(e9.run(control: TransferControl()), .aborted, "abort stops the job")

    // Copies keep a file's extended attributes (Finder's tags among them), though Orbit no longer shows tags.
    let tagged = touch("tagged.txt", in: root, "t")
    let attr = "com.apple.metadata:_kMDItemUserTags"
    let value = try! PropertyListSerialization.data(fromPropertyList: ["Project X"], format: .binary, options: 0)
    _ = value.withUnsafeBytes { setxattr(tagged.path, attr, $0.baseAddress, value.count, 0, 0) }
    let e10 = TransferEngine(op: .copy, sources: [tagged], destination: dst)
    e10.run(control: TransferControl())
    check(getxattr(dst.appendingPathComponent("tagged.txt").path, attr, nil, 0, 0, 0) == value.count, "copies keep extended attributes")
}

// MARK: Search filters
do {
    let it = DirectoryLoader.item(at: touch("Report 2026.pdf", "x"))!
    var f = SearchFilter(field: .name, op: .contains, text: "report")
    check(f.matches(it), "name contains, any case")
    f.op = .beginsWith; f.text = "rep"; check(f.matches(it), "begins with")
    f.op = .endsWith; f.text = ".PDF"; check(f.matches(it), "ends with")
    let k = SearchFilter(field: .kind, op: .isKind, text: "PDF")
    check(k.matches(it), "kind PDF")
    let d = SearchFilter(field: .modified, op: .withinDays, number: 1)
    check(d.matches(it), "modified within a day")
    let sz = SearchFilter(field: .size, op: .greaterThan, number: 10)
    check(!sz.matches(it), "size greater than")
    check(SearchSpec(join: .any, filters: [sz, k]).matches(it), "any joins with OR")
    check(!SearchSpec(join: .all, filters: [sz, k]).matches(it), "all joins with AND")
}

// MARK: Search language
do {
    let q = SearchQuery.parse("invoice kind:pdf size:>2mb modified:<7d -draft \"tax return\"")
    eq(q.words, ["invoice", "tax return"], "plain words and quoted phrases")
    eq(q.excluded, ["draft"], "minus excludes")
    eq(q.spec?.filters.map(\.field), [.kind, .size, .modified], "tokens become filters")
    eq(q.spec?.filters[1].number, 2_000_000, "size units")
    eq(q.spec?.filters[2].op, .withinDays, "modified:<7d is within")
    let e = SearchQuery.parse("ext:png")
    eq(e.spec?.filters.first?.text, ".png", "ext token")
    let it = DirectoryLoader.item(at: touch("Invoice March.pdf", "x"))!
    check(SearchQuery.parse("invoice kind:pdf").matches(it), "query matches a file")
    check(!SearchQuery.parse("invoice -march").matches(it), "exclusion works")
    check(SearchQuery.parse("kind:pdf").matches(it), "filters alone match")
    check(SearchQuery.parse("invoice").score(it, depth: 0) > SearchQuery.parse("march").score(it, depth: 3), "prefix and shallow rank higher")
}

// MARK: Path suggestions
do {
    let base = mkdir("suggest")
    _ = mkdir("Documents", in: base); _ = mkdir("Downloads", in: base); _ = mkdir("My Docs", in: base); _ = mkdir(".hidden", in: base)
    _ = touch("Doc file.txt", in: base, "x")
    eq(PathInput.suggestions(base.path + "/Do", relativeTo: base).map(\.lastPathComponent), ["Documents", "Downloads", "My Docs"], "prefix first, then contains")
    eq(PathInput.suggestions(base.path + "/", relativeTo: base).count, 3, "trailing slash lists folders, no files or hidden")
    eq(PathInput.suggestions("Dow", relativeTo: base).map(\.lastPathComponent), ["Downloads"], "relative to the current folder")
    eq(PathInput.suggestions(base.path + "/.h", relativeTo: base).map(\.lastPathComponent), [".hidden"], "typing a dot shows hidden folders")
}

// MARK: Remote parsing
do {
    let ref = Date(timeIntervalSince1970: 1_798_000_000)   // Dec 2026
    let l = ListingParser.unixLine("drwxr-xr-x    5 alice  staff   160 Dec  4 23:00 My Folder", now: ref)
    check(l?.name == "My Folder" && l?.isDir == true && l?.size == 160, "ls -l line with spaces in the name")
    let l2 = ListingParser.unixLine("-rw-r--r--   1 ftp ftp  1048576 Jan 12  2024 archive.tar.gz", now: ref)
    check(l2?.name == "archive.tar.gz" && l2?.isDir == false && l2?.size == 1_048_576, "ls -l line with a year")
    check(ListingParser.unixLine("lrwxr-xr-x 1 a b 4 Mar 3 10:00 link -> target", now: ref)?.name == "link", "symlink names drop the target")
    check(ListingParser.unixLine("total 24") == nil, "total line ignored")
    let m = ListingParser.mlsdLine("type=file;size=42;modify=20240102030405; notes.txt")
    check(m?.name == "notes.txt" && m?.size == 42 && m?.isDir == false && m?.date != nil, "MLSD line")
    check(ListingParser.mlsdLine("type=cdir;modify=20240102030405; .") == nil, "MLSD current dir ignored")
    let xml = Data("""
    <?xml version="1.0"?><d:multistatus xmlns:d="DAV:"><d:response><d:href>/dav/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat></d:response>
    <d:response><d:href>/dav/a%20b.txt</d:href><d:propstat><d:prop><d:resourcetype/><d:getcontentlength>12</d:getcontentlength><d:getlastmodified>Wed, 02 Dec 2026 10:00:00 GMT</d:getlastmodified></d:prop></d:propstat></d:response></d:multistatus>
    """.utf8)
    let entries = DAVParser.parse(xml)
    check(entries.count == 2 && entries[0].isCollection && entries[1].length == 12 && entries[1].modified != nil, "WebDAV multistatus")
    let loc = RemoteLocation.parse("sftp://me@files.example.com:2222/srv/www")
    check(loc?.kind == .sftp && loc?.user == "me" && loc?.port == 2222 && loc?.initialPath == "/srv/www", "paste an sftp URL")
    check(RemoteLocation.parse("https://cloud.example.com/remote.php/dav")?.kind == .webdav, "https means WebDAV")
    check(RemoteLocation.parse("smb://nas.local/Media/Movies")?.smbShare == "Media", "smb share from the URL")
    if let loc { check(loc.owns(loc.rootURL.appendingPathComponent("x")), "a location owns its URLs") }
}

// MARK: Workspaces and archives
do {
    var lib = WorkspaceLibrary()
    let w = WindowState(tabs: [TabState(panes: [PaneState(path: "/Users/me/Projects/orbit")])])
    lib.workspaces = [Workspace(name: "Web Work", window: w), Workspace(name: "Photos", window: w)]
    eq(lib.search("wbw").first?.name, "Web Work", "fuzzy workspace match")
    eq(lib.search("orbit").count, 2, "matches folder names too")
    eq(lib.uniqueName("Photos"), "Photos 2", "unique workspace names")
    let id = lib.workspaces[1].id
    lib.delete(id)
    eq(lib.workspaces.count, 1, "delete")
    lib.restoreDeleted(id)
    eq(lib.workspaces.count, 2, "restore deleted")
    var ws = lib.workspaces[0]
    ws.update(WindowState(tabs: []))
    eq(ws.history.count, 1, "saving keeps the previous version")
    let a = URL(fileURLWithPath: "/x/one.txt"), b = URL(fileURLWithPath: "/x/two.txt")
    eq(ArchiveNaming.name(for: [a], exists: { _ in false }), "one.txt.zip", "single item archive name")
    eq(ArchiveNaming.name(for: [a, b], exists: { $0 == "Archive.zip" }), "Archive 2.zip", "several → Archive, numbered")
}

// MARK: Photo Desk
do {
    let d0 = Date(timeIntervalSince1970: 1_700_000_000)
    let files: [(path: String, size: Int64, modified: Date)] = [
        ("/c/DCIM/100CANON/IMG_0001.CR3", 30_000_000, d0), ("/c/DCIM/100CANON/IMG_0001.JPG", 8_000_000, d0),
        ("/c/DCIM/100CANON/IMG_0002.cr3", 31_000_000, d0.addingTimeInterval(0.4)), ("/c/DCIM/100CANON/IMG_0002.xmp", 2_000, d0),
        ("/c/DCIM/100CANON/IMG_0003.CR3", 29_000_000, d0.addingTimeInterval(0.9)),
        ("/c/DCIM/100CANON/IMG_0009.JPG", 7_000_000, d0.addingTimeInterval(3600)),
        ("/c/PRIVATE/M4ROOT/CLIP/C0001.MP4", 900_000_000, d0.addingTimeInterval(86_400)),
        ("/c/PRIVATE/M4ROOT/CLIP/C0001M01.XML", 3_000, d0.addingTimeInterval(86_400)),
        ("/c/DCIM/100CANON/notes.txt", 10, d0),
    ]
    var shots = ShotGrouper.group(files)
    eq(shots.count, 5, "RAW+JPEG pair into one shot; text files ignored")
    eq(shots[0].files.map(\.kind), [.raw, .jpeg], "RAW first in the pair")
    check(shots[0].isRawPlusJpeg && shots[0].badge == "RAW+JPG", "RAW+JPG badge")
    eq(shots[0].display.kind, .jpeg, "the JPEG is shown")
    eq(shots[1].sidecars.count, 1, "XMP sidecar travels with its shot (case-insensitive name)")
    eq(shots[4].sidecars.count, 1, "Sony clip metadata travels with its clip")
    check(shots[4].isVideo, "clip is video")
    ShotGrouper.markBursts(&shots)
    eq(shots[0].burstSize, 3, "three frames within a second are a burst")
    check(shots[3].burst == nil, "an hour later isn't")
    let days = ShotGrouper.days(shots)
    eq(days.count, 2, "two shooting days")
    eq(days[0].indices, [4], "newest day first")

    let store = CullStore(file: tmp.appendingPathComponent("cull/card.json"))
    var m = store[shots[0]]; m.rating = 4; m.flag = 1; store[shots[0]] = m
    store.save()
    let again = CullStore(file: store.file)
    eq(again[shots[0]], CullMark(rating: 4, flag: 1, label: 0), "marks persist")
    var moved = shots[0]; moved.files = moved.files.map { var f = $0; f.path = f.path.replacingOccurrences(of: "/c/", with: "/Volumes/EOS/"); return f }
    eq(again[moved].rating, 4, "marks follow the card to another mount path")

    var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
    let d = Date(timeIntervalSince1970: 1_732_890_045) // 2024-11-29 14:20:45 UTC
    eq(ImportNaming.render("{yyyy}/{date} {event}", date: d, name: "IMG_1", camera: nil, seq: 1, event: "Lisbon", calendar: cal), "2024/2024-11-29 Lisbon", "folder template")
    eq(ImportNaming.render("{yyyy}/{date} {event}", date: d, name: "IMG_1", camera: nil, seq: 1, event: "", calendar: cal), "2024/2024-11-29", "empty event tidied")
    eq(ImportNaming.render("{yyyy}{MM}{dd}_{time}_{camera}_{seq}", date: d, name: "IMG_1", camera: "Canon EOS R5", seq: 7, event: "", calendar: cal), "20241129_142045_Canon EOS R5_0007", "file template")
    eq(ImportNaming.render("{name}_{camera}", date: d, name: "IMG_1", camera: "", seq: 1, event: "", calendar: cal), "IMG_1", "empty camera tidied")
    eq(ImportNaming.render("{MMM} {dd}/{name}", date: d, name: "A/B", camera: nil, seq: 1, event: "", calendar: cal), "Nov 29/A-B", "slashes inside values")

    let real = touch("IMG_7.CR3", "x")
    let ledger = ImportLedger(file: tmp.appendingPathComponent("ledger.json"))
    ledger.record(name: "IMG_7.CR3", size: 1, at: real.path)
    ledger.save()
    let l2 = ImportLedger(file: ledger.file)
    eq(l2.destination(name: "img_7.cr3", size: 1), real.path, "ledger remembers imports")
    check(l2.destination(name: "IMG_7.CR3", size: 2) == nil, "different size is a different shot")
    try? FileManager.default.removeItem(at: real)
    check(l2.destination(name: "IMG_7.CR3", size: 1) == nil, "a deleted copy no longer counts")

    let x = XMPSidecar.make(CullMark(rating: 3, flag: 0, label: 3))
    check(x.contains("xmp:Rating=\"3\"") && x.contains("xmp:Label=\"Green\""), "XMP rating and label")
    check(XMPSidecar.make(CullMark(rating: 5, flag: -1)).contains("xmp:Rating=\"-1\""), "rejects are rating −1")

    // Sharpness: a checkerboard is sharp, a flat field is not, a blurred edge sits between.
    let w = 64, h = 64
    let flat = [UInt8](repeating: 128, count: w * h)
    let checker = (0..<(w * h)).map { i in UInt8(((i % w) / 2 + (i / w) / 2) % 2 == 0 ? 20 : 230) }
    let ramp = (0..<(w * h)).map { i in UInt8(min(255, (i % w) * 4)) }
    check(Sharpness.score(flat, width: w, height: h) == 0, "flat field scores zero")
    check(Sharpness.score(checker, width: w, height: h) > Sharpness.score(ramp, width: w, height: h) * 10, "fine detail beats a soft ramp")
    eq(Sharpness.soft([100, 110, 5, nil, 90]), [false, false, true, false, false], "soft shots stand out from their day")
}

// MARK: Mole
do {
    eq(MoleOutput.bytes("2.67GB"), 2_670_000_000, "GB")
    eq(MoleOutput.bytes("170.8MB"), 170_800_000, "MB")
    eq(MoleOutput.bytes("4KB"), 4_000, "KB")
    eq(MoleOutput.bytes("0B"), 0, "bytes")
    check(MoleOutput.bytes("--") == nil, "no size")
    let sample = """
    \u{1B}[1;35mClean Your Mac\u{1B}[0m

    ◎ System caches need sudo, run sudo -v && mo clean --dry-run for full preview

    ➤ User essentials
      → User app cache · 27 items, 2.67GB dry
      → User app logs · 15 items, 170.8MB dry

    ➤ Cloud & Office
      ✓ Nothing to clean

    ➤ Developer tools
      → npm cache · would clean
      ⊙ Docker unused data · review with docker system df
      → Claude Code old version · 398.4MB dry

    Potential space: 8.73GB | Items: 250 | Categories: 6
    Detailed file list: /Users/x/.config/mole/clean-list.txt
    """
    let p = MoleCleanPreview.parse(sample)
    eq(p.sections.map(\.name), ["User essentials", "Developer tools"], "empty sections dropped")
    eq(p.sections[0].items[0].bytes, 2_670_000_000, "item size")
    eq(p.sections[0].items[0].detail, "27 items, 2.67GB", "item detail")
    check(p.sections[1].items[0].bytes == nil && p.sections[1].items[1].reviewOnly, "unsized and review-only items")
    eq(p.totalBytes, 8_730_000_000, "potential space")
    eq(p.itemCount, 250, "item count")
    eq(p.listFile, "/Users/x/.config/mole/clean-list.txt", "detailed list")
    eq(p.notes.count, 1, "notes kept")
    let apps = MoleApp.parseList(Data(#"[{"name": "Foo", "bundle_id": "a.b", "source": "App", "uninstall_name": "Foo", "path": "/Applications/Foo.app", "size": "392.3MB"}]"#.utf8))
    eq(apps.first?.bytes, 392_300_000, "app list")
    let rep = MoleDiskReport.parse(Data(#"{"path": "/x", "overview": false, "entries": [{"name": "a", "path": "/x/a", "size": 10, "is_dir": true}]}"#.utf8))
    eq(rep?.entries.first?.size, 10, "disk report")
    let st = MoleStatus.parse(Data(#"{"health_score": 91, "cpu": {"usage": 11.7}, "memory": {"used": 1, "total": 2, "used_percent": 50}, "disks": []}"#.utf8))
    eq(st?.health_score, 91, "status")
}

// Placing photos: MessagePack, Lightroom records, dates, matching
do {
    // {"type":"asset","captureDate":"2026-07-11T13:38:00-07:00","location":{"latitude":36.5,"longitude":-118.75,"city":"Sequoia"}}
    var b: [UInt8] = [0x83]
    func s(_ x: String) -> [UInt8] { [UInt8(0xa0 | x.utf8.count)] + Array(x.utf8) }
    func f64(_ d: Double) -> [UInt8] { [0xcb] + withUnsafeBytes(of: d.bitPattern.bigEndian, Array.init) }
    b += s("type") + s("asset")
    b += s("captureDate") + [0xd9, 25] + Array("2026-07-11T13:38:00-07:00".utf8)
    b += s("location") + [0x83] + s("latitude") + f64(36.5) + s("longitude") + f64(-118.75) + s("city") + s("Sequoia")
    let v = MessagePack.decode(b)
    eq(v?["location"]?["latitude"]?.number, 36.5, "msgpack: nested double")
    eq(MessagePack.decode([0xd0, 0xfe])?.number, -2, "msgpack: int8")
    eq(MessagePack.decode([0xff])?.number, -1, "msgpack: negative fixint")
    check(MessagePack.decode([0x92, 0x01]) == nil, "msgpack: truncated input fails")
    let tp = LightroomCloudRecord.trackPoint(b)
    eq(tp?.city, "Sequoia", "lightroom record: city")
    eq(tp?.date, ISO8601DateFormatter().date(from: "2026-07-11T20:38:00Z"), "lightroom record: offset applied")
    check(LightroomCloudRecord.trackPoint([0x81] + s("type") + s("album")) == nil, "lightroom record: non-assets skipped")

    let la = LocationMatcher.zoneGuess(lat: 37.7, lon: -119.6)
    eq(la.identifier, "America/Los_Angeles", "zone: California")
    eq(LocationMatcher.zoneGuess(lat: 36.9, lon: -111.4).identifier, "America/Phoenix", "zone: Arizona")
    eq(LocationMatcher.zoneGuess(lat: 37.6, lon: -112.2).identifier, "America/Denver", "zone: Utah")
    eq(LocationMatcher.zoneGuess(lat: 19.7, lon: 72.8).identifier, "Asia/Kolkata", "zone: India")
    let naive = LocationMatcher.parseDate("2023-02-25T12:05:53", zone: { la })
    eq(naive, ISO8601DateFormatter().date(from: "2023-02-25T20:05:53Z"), "date: no zone → local zone")
    eq(LocationMatcher.parseDate("2026-06-14T01:17:19.262Z", zone: { la }), ISO8601DateFormatter().date(from: "2026-06-14T01:17:19Z"), "date: Z with fraction")
    eq(LocationMatcher.parseDate("2023-03-04T17:36:36-0800", zone: { la }), ISO8601DateFormatter().date(from: "2023-03-05T01:36:36Z"), "date: ±hhmm")

    let t0 = Date(timeIntervalSince1970: 1_000_000)
    let track = [TrackPoint(date: t0, lat: 10, lon: 10, city: "A", source: "phone"),
                 TrackPoint(date: t0 + 3600 * 3, lat: 10.2, lon: 10.2, city: "B", source: "phone"),
                 TrackPoint(date: t0 + 3600 * 20, lat: 40, lon: 40, city: "Far", source: "phone")]
    let near = LocationMatcher.suggest(for: t0 + 1200, in: track)
    check(near?.city == "A" && near?.between == false && abs((near?.minutesApart ?? 0) + 20) < 0.01, "match: nearest within the window")
    let mid = LocationMatcher.suggest(for: t0 + 5400, in: track, window: 60)
    check(mid?.between == true && (mid?.lat ?? 0) > 10 && (mid?.lat ?? 99) < 10.2, "match: between two close positions")
    check(LocationMatcher.suggest(for: t0 + 3600 * 11, in: track) == nil, "match: nothing near → no guess")
    check(LocationMatcher.suggest(for: t0, in: []) == nil, "match: empty track")
    eq(GPSFormat.exif(-33.5, 151.2).latRef, "S", "gps: southern hemisphere")
    eq(GPSFormat.xmp(36.58157, positive: "N", negative: "S"), "36,34.894200N", "gps: XMP form")
}

// MARK: Tags removed: older saved state still loads
do {
    let oldPane = #"{"path":"/a","columns":[{"id":"name","visible":true,"width":300},{"id":"tags","visible":true,"width":90},{"id":"size","visible":true,"width":120}],"tagFilter":["Red"]}"#
    let p = try! JSONDecoder().decode(PaneState.self, from: oldPane.data(using: .utf8)!)
    eq(Array(p.columns.map(\.id).prefix(2)), [.name, .size], "a saved Tags column is dropped, the others keep their order")
    eq(p.columns.count, ColumnID.allCases.count, "and columns it didn't list are added")
    eq(p.columns.first?.width, 300, "and their widths")
    let oldSidebar = #"{"categories":[],"sectionOrder":["tags","volumes","photos"],"hiddenTags":["Work"]}"#
    let sb = try! JSONDecoder().decode(SidebarConfig.self, from: oldSidebar.data(using: .utf8)!)
    eq(Array(sb.sectionOrder.prefix(2)), [.volumes, .photos], "a saved Tags sidebar section is dropped, the order kept")
}

// MARK: Applications gallery
do {
    func bytes(_ b: [UInt8]) -> Data { Data(b) }
    eq(AppCatalog.arch(header: bytes([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0, 0, 0x01])), .apple, "arch: thin arm64")
    eq(AppCatalog.arch(header: bytes([0xCF, 0xFA, 0xED, 0xFE, 0x07, 0, 0, 0x01])), .intel, "arch: thin x86_64")
    var fat: [UInt8] = [0xCA, 0xFE, 0xBA, 0xBE, 0, 0, 0, 2]
    fat += [0x01, 0, 0, 0x07] + [UInt8](repeating: 0, count: 16)
    fat += [0x01, 0, 0, 0x0C] + [UInt8](repeating: 0, count: 16)
    eq(AppCatalog.arch(header: bytes(fat)), .universal, "arch: fat with both is Universal")
    eq(AppCatalog.arch(header: bytes([0xCA, 0xFE, 0xBA, 0xBE, 0, 0, 0, 0x34])), .unknown, "arch: a Java class file isn't an app")
    eq(AppCatalog.arch(header: bytes([1, 2])), .unknown, "arch: too short")
    eq(AppCatalog.categoryName("public.app-category.graphics-design"), "Graphics & Design", "category: named")
    eq(AppCatalog.categoryName("public.app-category.productivity"), "Productivity", "category: plain")
    eq(AppCatalog.categoryName("public.app-category.puzzle-games"), "Games", "category: games fold together")
    eq(AppCatalog.categoryName(nil), "Other", "category: none")
    check(AppCatalog.isAppFolder("/Applications/") && AppCatalog.isAppFolder("/x/Applications", home: "/x"), "app folders: the usual ones")
    check(!AppCatalog.isAppFolder("/Users/me/Documents"), "app folders: not others")
    check(AppCatalog.looksLikeAppFolder(["A.app", "B.app", "C.app", "D.app", "readme.txt", ".DS_Store"]), "app folders: mostly apps")
    check(!AppCatalog.looksLikeAppFolder(["A.app", "B.app", "x", "y", "z", "w", "v"]), "app folders: a few apps among files")

    let apps = mkdir("apps-\(UUID().uuidString)")
    func makeApp(_ name: String, in dir: URL, header: [UInt8], category: String?, receipt: Bool = false) {
        let app = dir.appendingPathComponent(name + ".app/Contents")
        try! FileManager.default.createDirectory(at: app.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        var plist: [String: Any] = ["CFBundleExecutable": name, "CFBundleIdentifier": "test." + name, "CFBundleShortVersionString": "2.1"]
        if let category { plist["LSApplicationCategoryType"] = category }
        try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: app.appendingPathComponent("Info.plist"))
        try! Data(header + [UInt8](repeating: 0, count: 64)).write(to: app.appendingPathComponent("MacOS/" + name))
        if receipt {
            try! FileManager.default.createDirectory(at: app.appendingPathComponent("_MASReceipt"), withIntermediateDirectories: true)
            try! Data("r".utf8).write(to: app.appendingPathComponent("_MASReceipt/receipt"))
        }
    }
    makeApp("Painter", in: apps, header: fat, category: "public.app-category.graphics-design", receipt: true)
    makeApp("Old", in: apps, header: [0xCF, 0xFA, 0xED, 0xFE, 0x07, 0, 0, 0x01], category: nil)
    makeApp("Tool", in: mkdir("Utilities", in: apps), header: [0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0, 0, 0x01], category: "public.app-category.utilities")
    _ = touch("notes.txt", in: apps, "x")
    let found = AppCatalog.apps(in: apps).map { $0.deletingPathExtension().lastPathComponent }.sorted()
    eq(found, ["Old", "Painter", "Tool"], "apps: found at the top and one folder down")
    let painter = AppCatalog.info(at: apps.appendingPathComponent("Painter.app"), in: apps)
    eq(painter?.arch, .universal, "info: architecture from the executable")
    eq(painter?.category, "Graphics & Design", "info: category")
    eq(painter?.version, "2.1", "info: version")
    check(painter?.appStore == true && painter?.group == nil, "info: App Store receipt, top level")
    let tool = AppCatalog.info(at: apps.appendingPathComponent("Utilities/Tool.app"), in: apps)
    check(tool?.group == "Utilities" && tool?.arch == .apple && tool?.appStore == false, "info: group from its folder")
    eq(AppCatalog.info(at: apps.appendingPathComponent("Old.app"), in: apps)?.arch, .intel, "info: Intel only")
    check(AppCatalog.info(at: apps.appendingPathComponent("notes.txt")) == nil, "info: not an app")
}

// MARK: Rewind
do {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC")!
    cal.firstWeekday = 1
    func d(_ y: Int, _ m: Int, _ day: Int, _ h: Int = 0, _ min: Int = 0) -> Date { cal.date(from: DateComponents(year: y, month: m, day: day, hour: h, minute: min))! }
    let now = d(2026, 12, 6, 15)   // a Sunday
    func ask(_ s: String) -> RewindQuery { RewindQuery.parse(s, now: now, calendar: cal) }

    let q1 = ask("the invoice pdf I downloaded from comcast last week")
    check(q1.kinds == [.pdf] && q1.actions == [.downloaded] && q1.words == ["invoice", "comcast"], "ask: kind, action and words")
    check(q1.from == d(2026, 11, 29) && q1.to == d(2026, 12, 6), "ask: last week is the week before this one")
    eq(q1.summary, "PDFs you downloaded last week matching “invoice”, “comcast”", "ask: says what it understood")
    let y = ask("what did I work on yesterday afternoon")
    check(y.actions == [.edited] && y.from == d(2026, 12, 5) && y.to == d(2026, 12, 6) && y.hours == 12...16 && y.words.isEmpty, "ask: worked on yesterday afternoon")
    let sat = ask("photos from saturday")
    check(sat.kinds == [.image, .raw] && sat.from == d(2026, 12, 5), "ask: a weekday is the latest one")
    eq(ask("last tuesday").from, d(2026, 12, 1), "ask: last Tuesday")
    eq(ask("sunday").from, d(2026, 12, 6), "ask: today's weekday is today")
    eq(ask("last sunday").from, d(2026, 11, 29), "ask: last Sunday is a week back")
    check(ask("last 3 days").from == d(2026, 12, 4) && ask("past 3 days").to == d(2026, 12, 7), "ask: the last few days include today")
    check(ask("2 days ago").from == d(2026, 12, 4) && ask("2 days ago").to == d(2026, 12, 5), "ask: n days ago is that day")
    check(ask("spreadsheets in november").from == d(2026, 11, 1) && ask("in november").to == d(2026, 12, 1), "ask: a month")
    eq(ask("photos from jan").from, d(2026, 1, 1), "ask: a short month name")
    check(ask("may I see code").from == nil && ask("in may").from == d(2026, 5, 1), "ask: “may” is a month only after “in”")
    let shots = ask("screenshots this morning")
    check(shots.kinds == [.image] && shots.words == ["screenshot"] && shots.hours == 5...11 && shots.from == d(2026, 12, 6), "ask: screenshots this morning")
    eq(shots.summary, "Images this morning matching “screenshot”", "ask: summary keeps the time of day once")
    check(ask("").isEmpty && !ask("orbit").isEmpty, "ask: empty")

    let home = "/Users/u"
    let bill = WorkEvent(path: home + "/Downloads/Comcast Invoice Nov.pdf", date: d(2026, 12, 2, 10), action: .downloaded, source: "comcast.com")
    check(q1.matches(bill, calendar: cal), "match: the downloaded invoice")
    check(!q1.matches(WorkEvent(path: bill.path, date: d(2026, 12, 6, 9), action: .downloaded), calendar: cal), "match: not outside the dates")
    check(!q1.matches(WorkEvent(path: home + "/Downloads/notes.pdf", date: d(2026, 12, 2), action: .downloaded), calendar: cal), "match: every word must be there")
    check(ask("comcast").matches(WorkEvent(path: home + "/Downloads/bill.pdf", date: now, action: .downloaded, source: "comcast.com"), calendar: cal),
          "match: the download site counts")
    check(!y.matches(WorkEvent(path: home + "/a.swift", date: d(2026, 12, 5, 9), action: .edited), calendar: cal), "match: the time of day")

    let since = d(2026, 11, 6)
    let dl = Rewind.events(for: WorkFile(path: bill.path, created: d(2026, 12, 2, 10, 0), modified: d(2026, 12, 2, 10, 0), lastUsed: d(2026, 12, 3, 9),
                                         added: d(2026, 12, 2, 10, 0), source: "comcast.com"), home: home, since: since)
    eq(dl.map(\.action), [.downloaded, .opened], "events: a download, then opening it")
    let edit = Rewind.events(for: WorkFile(path: home + "/Claude/orbit/x.swift", created: d(2026, 11, 1), modified: d(2026, 12, 4, 10),
                                           lastUsed: d(2026, 12, 4, 10, 1)), home: home, since: since)
    eq(edit.map(\.action), [.edited], "events: an edit; opening it at the same time isn't separate")
    check(Rewind.events(for: WorkFile(path: home + "/Library/CloudStorage/OneDrive/a.docx", created: d(2025, 1, 1), modified: d(2025, 1, 1),
                                      added: d(2026, 12, 1), cloud: true), home: home, since: since).isEmpty, "events: a cloud sync isn't work")
    eq(Rewind.events(for: WorkFile(path: home + "/Pictures/a.jpg", created: d(2025, 1, 1), modified: d(2025, 1, 1), added: d(2026, 12, 1)),
                     home: home, since: since).map(\.action), [.added], "events: copied in from elsewhere")

    eq(Rewind.project(for: home + "/Claude/orbit/Sources/Orbit/x.swift", home: home), home + "/Claude/orbit", "project: two folders deep")
    eq(Rewind.project(for: home + "/Downloads/sub/a.pdf", home: home), home + "/Downloads", "project: Downloads as a whole")
    eq(Rewind.project(for: home + "/Documents/a.pdf", home: home), home + "/Documents", "project: a file in a top folder")
    eq(Rewind.project(for: home + "/a.txt", home: home), home, "project: home")
    let icloud = home + "/Library/Mobile Documents/com~apple~CloudDocs"
    eq(Rewind.project(for: icloud + "/Taxes/2026/w2.pdf", home: home), icloud + "/Taxes/2026", "project: inside iCloud Drive")
    eq(Rewind.name(of: Rewind.project(for: icloud + "/a.pdf", home: home), home: home), "iCloud Drive", "project: iCloud Drive's name")
    eq(Rewind.project(for: "/Volumes/Card/DCIM/100/a.jpg", home: home), "/Volumes/Card/DCIM/100", "project: on another disk")

    check(Rewind.skip(home + "/Library/Application Support/x.json", home: home), "skip: app data")
    check(Rewind.skip(home + "/Claude/site/dist/a.js", home: home) && Rewind.skip(home + "/Claude/orbit/.build/x.o", home: home), "skip: build output")
    check(Rewind.skip(home + "/Pictures/Lightroom Library.lrlibrary/abc/x.jpg", home: home), "skip: inside a library package")
    check(Rewind.skip(home + "/Documents/.~lock.a.docx", home: home) && Rewind.skip(home + "/Downloads/a.crdownload", home: home), "skip: temporary files")
    check(!Rewind.skip(home + "/Documents/a.pdf", home: home) && !Rewind.skip(icloud + "/a.pdf", home: home), "skip: not real work")
    check(Rewind.skip(home + "/Applications/Chat.app", home: home) && Rewind.skip("/Volumes/X/Tool.app", home: home), "skip: launching apps")

    let evs = [WorkEvent(path: home + "/Claude/orbit/a.swift", date: d(2026, 12, 4, 10), action: .edited),
               WorkEvent(path: home + "/Claude/orbit/b.swift", date: d(2026, 12, 4, 10, 30), action: .edited),
               WorkEvent(path: home + "/Claude/orbit/a.swift", date: d(2026, 12, 4, 12), action: .edited),
               WorkEvent(path: home + "/Downloads/c.zip", date: d(2026, 12, 4, 10, 15), action: .downloaded)]
    let ss = Rewind.sessions(evs, home: home)
    eq(ss.map(\.name), ["orbit", "orbit", "Downloads"], "sessions: split after a long gap, newest first")
    check(ss[1].files.map(\.name) == ["b.swift", "a.swift"] && ss[1].counts.first?.1 == 2, "sessions: files once each, newest first")
    eq(Rewind.host(["https://dl.comcast.com/bill.pdf", "https://www.comcast.com/account"]), "comcast.com", "host: the page it came from")
    eq(WorkKind.of("/a/B.NEF"), .raw, "kind: raw photo")
}

// MARK: Mac Care plans
do {
    let home = "/Users/me"
    let list = MoleCleanList.parse("""
    # Mole Cleanup Preview
    #   /Users/*/Library/Caches/com.example.app

    === User essentials ===
    /Users/me/Library/Caches/Steam  # 44.6MB
    /Users/me/Library/Logs/mole
    ,  # 0B
    /Users/me/.Trash/Old Stuff  # 1.40GB
    === Browsers ===
    /Users/me/Library/Caches/BraveSoftware  # 1.70GB
    """)
    eq(list.sections.map(\.name), ["User essentials", "Browsers"], "clean list: sections")
    eq(list.sections[0].entries.map(\.path), ["/Users/me/Library/Caches/Steam", "/Users/me/Library/Logs/mole", "/Users/me/.Trash/Old Stuff"], "clean list: paths, the odd second line skipped")
    eq(list.sections[0].entries[0].bytes, 44_600_000, "clean list: sizes")
    check(list.sections[0].entries[1].bytes == nil, "clean list: unsized path")
    eq(list.sections[1].bytes, 1_700_000_000, "clean list: section total")
    check(CleanSafety.of(section: "Browsers") < CleanSafety.of(section: "Developer tools") && CleanSafety.of(section: "Trash") == .permanent, "clean: safest first")

    let base = """
    readonly FINDER_METADATA_SENTINEL="FINDER_METADATA"
    declare -a DEFAULT_WHITELIST_PATTERNS=(
        "$HOME/Library/Caches/ms-playwright*"
        "$HOME/.gradle/caches/*"
        "$FINDER_METADATA_SENTINEL"
    )
    """
    eq(MoleKeepList.defaults(fromBaseScript: base, home: home), [home + "/Library/Caches/ms-playwright*", home + "/.gradle/caches/*", "FINDER_METADATA"], "keep list: Mole's defaults")
    check(MoleKeepList.problem("~/Library/Caches/Foo", home: home) == nil, "keep list: ~ allowed")
    check(MoleKeepList.problem("Library/Caches", home: home) != nil && MoleKeepList.problem("/a/../b", home: home) != nil
          && MoleKeepList.problem("/System/Library", home: home) != nil && MoleKeepList.problem("/a//b", home: home) != nil, "keep list: Mole's rules")
    eq(MoleKeepList.lines(keeping: [home + "/.Trash/a", home + "/Library/Caches/X", home + "/Library/Caches/X"], keepWholeTrash: true, home: home),
       [home + "/.Trash", home + "/Library/Caches/X"], "keep list: whole Trash, no repeats")
    let fresh = MoleKeepList.merged(original: nil, defaults: ["/d1", "FINDER_METADATA"], adding: ["/k1"], note: "Orbit")
    eq(MoleKeepList.patterns(in: fresh), ["/d1", "FINDER_METADATA", "/k1"], "keep list: a new file keeps Mole's defaults")
    let mine = MoleKeepList.merged(original: "# mine\n/u1\n", defaults: ["/d1"], adding: ["/u1", "/k2"], note: "Orbit")
    eq(MoleKeepList.patterns(in: mine), ["/u1", "/k2"], "keep list: an existing file is only added to")
    eq(MoleKeepList.patterns(in: MoleKeepList.removing(["/k2"], from: mine)), ["/u1"], "keep list: removing")

    let un = MoleUninstallPreview.parse("""
    → DRY RUN MODE, No app files or settings will be modified
    ◎ Matched 1 app(s):
    1. Adobe DNG Converter  392.3MB  |  Last: 5m ago
    Proceed with uninstallation? [y/N]
    Files to be removed:
    ◎ Adobe DNG Converter , 392.3MB
      ✓ /Applications/Adobe DNG Converter.app , 392.3MB
      ✓ ~/Library/Preferences/com.adobe.DNGConverter.plist , 4KB
      ◎ Review only: /private/var/db/receipts/com.adobe.DNGConverter.bom , 86KB
    ➤ Remove 1 app, 392.3MB  Enter confirm, ESC cancel:
    """, home: home)
    eq(un.matched, ["Adobe DNG Converter"], "uninstall: matched apps")
    eq(un.apps.first?.files[1].path, home + "/Library/Preferences/com.adobe.DNGConverter.plist", "uninstall: ~ paths expanded")
    eq(un.apps.map(\.name), ["Adobe DNG Converter"], "uninstall: app header")
    eq(un.apps.first?.files.count, 3, "uninstall: files")
    check(un.apps[0].files[2].reviewOnly && !un.apps[0].files[0].reviewOnly, "uninstall: review-only files")
    eq(un.removedBytes, 392_304_000, "uninstall: bytes removed exclude review-only")

    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let old = now.addingTimeInterval(-200 * 86400), recent = now.addingTimeInterval(-3 * 86400)
    check(AppAdvice.isUnused(lastUsed: old, added: nil, running: false, now: now) && !AppAdvice.isUnused(lastUsed: recent, added: old, running: false, now: now), "apps: unused after 3 months")
    check(!AppAdvice.isUnused(lastUsed: old, added: nil, running: true, now: now), "apps: an open app isn't unused")
    check(AppAdvice.isUnused(lastUsed: nil, added: old, running: false, now: now), "apps: never opened since added long ago")
    eq(AppAdvice.usage(lastUsed: old, added: nil, running: false, now: now), "Not opened in 6 months", "apps: usage text")
    check(AppAdvice.score(lastUsed: old, added: nil, bytes: 2_000_000_000, running: false, intel: false, now: now)
          > AppAdvice.score(lastUsed: recent, added: nil, bytes: 9_000_000_000, running: false, intel: false, now: now), "apps: idle beats big")

    let purge = MolePurgeList.parse("""
    ◎ Could not inspect ~/Library/CloudStorage/X/venv; kept
    ✓ [DRY RUN] ~/Claude/mirror-lake/node_modules, 278.5MB
    ✓ [DRY RUN] ~/Claude/lr/.impeccable/build, 4KB
    """, home: home)
    eq(purge.entries.map(\.path), [home + "/Claude/mirror-lake/node_modules", home + "/Claude/lr/.impeccable/build"], "purge: paths")
    eq(purge.entries.map(\.project), [home + "/Claude/mirror-lake", home + "/Claude/lr"], "purge: project folder")
    eq(purge.entries[0].bytes, 278_500_000, "purge: size")
    eq(purge.notes.count, 1, "purge: notes")

    let opt = MoleOptimizeReport.parse("""
    Optimize
    PERFORMANCE DIAGNOSIS
      ◎ Memory pressure: swap 2.20GB of 3.22GB used (68%), 53% free
    ➤ DNS & Spotlight Check
      → DNS cache flushed
      → Spotlight index verified
    ➤ Prevent Finder .DS_Store
      → .DS_Store prevention already enabled on network & USB volumes
    ➤ Login Items
      ◎ Broken login item: Itsycal (app not found)
    ======================================================================
    Dry Run Complete, No Changes Made
    Would apply 4 optimizations
    ======================================================================
    """)
    eq(opt.tasks.map(\.name), ["DNS & Spotlight Check", "Prevent Finder .DS_Store", "Login Items"], "optimize: tasks")
    eq(opt.diagnosis.count, 1, "optimize: diagnosis")
    check(opt.tasks[0].acts && !opt.tasks[1].acts && opt.tasks[2].lines[0].attention, "optimize: what would change")
    eq(opt.wouldApply, 4, "optimize: summary")
    let cat = MoleOptimizeTask.catalog(fromScript: """
    _optimize_catalog_register system_maintenance opt_system_maintenance \\
        "DNS & Spotlight Check" "DNS & Spotlight Check" \\
        "Refresh DNS cache & verify Spotlight status" true
    _optimize_catalog_register launch_services_rebuild opt_launch_services_rebuild \\
        "LaunchServices Repair" "LaunchServices Repair" \\
        'Repair "Open with" menu & file associations' true
    """)
    eq(cat.map(\.id), ["system_maintenance", "launch_services_rebuild"], "optimize: catalog ids")
    eq(cat.last?.detail, #"Repair "Open with" menu & file associations"#, "optimize: single-quoted description")

    check(InstallerFinder.isInstallerZip(entries: ["Foo.app/", "Foo.app/Contents/Info.plist"]) && !InstallerFinder.isInstallerZip(entries: ["notes.txt"]), "installers: zip contents")
    eq(InstallerFinder.coreName("Prism_1.2.5_aarch64.dmg"), "prism", "installers: name without version")
    eq(InstallerFinder.coreName("XnViewMP-mac.dmg"), "xnviewmp", "installers: name without platform")
    eq(InstallerFinder.installedApp(for: "Google_Chrome-120.0-universal.dmg", appNames: ["Notes", "Google Chrome"]), "Google Chrome", "installers: matches an installed app")
    check(InstallerFinder.installedApp(for: "NotesExporter.dmg", appNames: ["Notes"]) == nil, "installers: no loose matches")
    eq(InstallerFinder.displayName("/c/" + String(repeating: "a", count: 64) + "--tool--1.2.dmg"), "tool--1.2.dmg", "installers: Homebrew names")
    eq(InstallerFinder.source(of: home + "/Downloads/Telegram Desktop/x.dmg", home: home), "Telegram", "installers: source")

    let agent = StartupItem.parse(["Label": "app.x", "ProgramArguments": ["/Applications/X.app/Contents/MacOS/X"], "RunAtLoad": true],
                                  plist: "/p.plist", domain: .user, exists: { _ in false })
    check(agent?.broken == true && agent?.appPath == "/Applications/X.app" && agent?.runAtLoad == true, "startup: broken item, its app")
    let sched = StartupItem.parse(["Label": "y", "Program": "tool", "StartCalendarInterval": ["Hour": 1], "KeepAlive": ["SuccessfulExit": false]],
                                  plist: "/q.plist", domain: .agent, exists: { _ in false })
    check(sched?.scheduled == true && sched?.keepAlive == true && sched?.broken == false, "startup: scheduled, kept alive, bare command not broken")
}

// MARK: Trash
do {
    let home = "/Users/me"
    check(TrashCan.isTrash(home + "/.Trash", home: home, uid: 501) && TrashCan.isTrash(home + "/.Trash/", home: home, uid: 501), "trash: your Trash")
    check(TrashCan.isTrash("/Volumes/Card/.Trashes/501", home: home, uid: 501), "trash: a drive's Trash")
    check(!TrashCan.isTrash("/Volumes/Card/.Trashes/502", home: home, uid: 501) && !TrashCan.isTrash(home + "/.Trash/old", home: home, uid: 501)
          && !TrashCan.isTrash("/Volumes/Card/x/.Trashes/501", home: home, uid: 501), "trash: not someone else's, not a folder inside")
    check(TrashCan.contains(home + "/.Trash/old/a.txt", home: home, uid: 501) && TrashCan.contains("/Volumes/Card/.Trashes/501/x", home: home, uid: 501), "trash: inside the Trash")
    check(!TrashCan.contains(home + "/.Trash", home: home, uid: 501) && !TrashCan.contains(home + "/Documents/a", home: home, uid: 501), "trash: the Trash itself isn't inside it")

    let fm = FileManager.default
    let t = fm.temporaryDirectory.appendingPathComponent("orbit-trash-\(UUID().uuidString)")
    try? fm.createDirectory(at: t.appendingPathComponent("folder/inner"), withIntermediateDirectories: true)
    fm.createFile(atPath: t.appendingPathComponent(".DS_Store").path, contents: Data())
    fm.createFile(atPath: t.appendingPathComponent("a.txt").path, contents: Data(repeating: 1, count: 5000))
    fm.createFile(atPath: t.appendingPathComponent("folder/inner/b.txt").path, contents: Data(repeating: 2, count: 5000))
    fm.createFile(atPath: t.appendingPathComponent("locked.txt").path, contents: Data("x".utf8))
    var lockedURL = t.appendingPathComponent("locked.txt")
    var lock = URLResourceValues(); lock.isUserImmutable = true
    try? lockedURL.setResourceValues(lock)
    try? fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: t.appendingPathComponent("folder/inner").path)
    let items = (try? TrashCan.items(in: [t])) ?? []
    eq(items.map(\.lastPathComponent), ["a.txt", "folder", "locked.txt"], "trash: items without .DS_Store")
    check(TrashCan.bytes(items) >= 10_000, "trash: measures folders too (\(TrashCan.bytes(items)))")
    var steps: [Int] = []
    let failed = TrashCan.erase(items) { steps.append($0) }
    check(failed.isEmpty, "trash: erases locked files and read-only folders: \(failed.map(\.1))")
    eq(steps, [1, 2, 3], "trash: progress per item")
    eq((try? fm.contentsOfDirectory(atPath: t.path)) ?? ["?"], [".DS_Store"], "trash: only Finder's file is left")

    // Denied by an access list: chmod +a "everyone deny delete".
    let denied = t.appendingPathComponent("denied.txt")
    fm.createFile(atPath: denied.path, contents: Data("x".utf8))
    let acl = Process(); acl.executableURL = URL(fileURLWithPath: "/bin/chmod"); acl.arguments = ["+a", "everyone deny delete", denied.path]
    try? acl.run(); acl.waitUntilExit()
    check(TrashCan.erase([denied]).isEmpty && !fm.fileExists(atPath: denied.path), "trash: erases what an access list protects")

    let script = TrashCan.adminEraseScript([URL(fileURLWithPath: home + "/.Trash/Power \"Point\".app"), URL(fileURLWithPath: home + "/Documents/keep.txt"),
                                            URL(fileURLWithPath: home + "/.Trash/a\nb")], home: home, uid: 501) ?? ""
    check(script.contains(#"{"/Users/me/.Trash/Power \"Point\".app"}"#) && script.contains("with administrator privileges"), "trash: admin script quotes the path")
    check(!script.contains("keep.txt") && !script.contains("a\nb"), "trash: admin script only takes paths inside the Trash")
    check(TrashCan.adminEraseScript([URL(fileURLWithPath: "/etc/hosts")], home: home, uid: 501) == nil, "trash: nothing outside the Trash runs as root")
    check(TrashCan.adminEraseScript([URL(fileURLWithPath: home + "/.Trash/../Documents")], home: home, uid: 501) == nil, "trash: “..” can't climb out of the Trash")

    // Moving to the Trash keeps going past one that can't go (missing files never reach the real Trash).
    let gone = FileOps.trash([t.appendingPathComponent("missing 1"), t.appendingPathComponent("missing 2")])
    check(gone.moved.isEmpty && gone.failed.count == 2, "trash: one that can't go doesn't stop the rest")
    try? fm.removeItem(at: t)
}

// MARK: Screenshots
do {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "America/New_York")!
    func d(_ y: Int, _ m: Int, _ day: Int, _ h: Int = 12, _ mi: Int = 0, _ s: Int = 0) -> Date { cal.date(from: DateComponents(year: y, month: m, day: day, hour: h, minute: mi, second: s))! }
    let mac = ScreenshotName.parse("Screenshot 2026-12-06 at 3.41.02\u{202F}PM.png", calendar: cal)
    check(mac?.origin == .mac && mac?.date == d(2026, 12, 6, 15, 41, 2), "screenshots: macOS name, narrow space before PM")
    eq(ScreenshotName.parse("Screen Shot 2021-03-01 at 12.05.09 AM.png", calendar: cal)?.date, d(2021, 3, 1, 0, 5, 9), "screenshots: older macOS name, 12 AM")
    eq(ScreenshotName.parse("Screenshot 2024-04-29 at 9.37.32 AM.jpeg.png", calendar: cal)?.date, d(2024, 4, 29, 9, 37, 32), "screenshots: doubled extension")
    eq(ScreenshotName.parse("Screenshot 2026-12-06 at 15.41.02.png", calendar: cal)?.date, d(2026, 12, 6, 15, 41, 2), "screenshots: 24-hour clock")
    eq(ScreenshotName.parse("Screen Recording 2026-11-02 at 10.00.00 AM.mov", calendar: cal)?.origin, .recording, "screenshots: screen recording")
    eq(ScreenshotName.parse("CleanShot 2026-01-02 at 08.09.10@2x.png", calendar: cal)?.origin, .cleanshot, "screenshots: CleanShot")
    let win = ScreenshotName.parse("Screenshot 2025-07-03 181523.png", calendar: cal)
    check(win?.origin == .windows && win?.date == d(2025, 7, 3, 18, 15, 23), "screenshots: Windows name")
    let ph = ScreenshotName.parse("Screenshot_20261130_095049_My Verizon.jpg", calendar: cal)
    check(ph?.origin == .phone && ph?.app == "My Verizon" && ph?.date == d(2026, 11, 30, 9, 50, 49), "screenshots: phone name with the app")
    let ph2 = ScreenshotName.parse("Screenshot_20210919-035359.png", calendar: cal)
    check(ph2?.origin == .phone && ph2?.app == nil && ph2?.date == d(2021, 9, 19, 3, 53, 59), "screenshots: phone name without an app")
    eq(ScreenshotName.parse("Screenshot_2021-09-19-03-53-59-123_com.whatsapp.png", calendar: cal)?.app, "Whatsapp", "screenshots: package id names the app")
    check(ScreenshotName.parse("screenshot-dark.png") == nil && ScreenshotName.parse("IMG_4210.png") == nil, "screenshots: other names aren't screenshots")

    let home = "/Users/me"
    check(Screenshots.place(of: home + "/Desktop/a.png", home: home) == ("Desktop", true), "screenshots: Desktop is loose")
    check(Screenshots.place(of: home + "/Library/Mobile Documents/com~apple~CloudDocs/Downloads/a.png", home: home) == ("iCloud Drive › Downloads", true), "screenshots: iCloud Downloads is loose")
    check(Screenshots.place(of: home + "/Library/CloudStorage/OneDrive-Personal/Pictures/Camera Roll/a.png", home: home) == ("OneDrive › Camera Roll", false), "screenshots: OneDrive camera roll is filed")
    eq(Screenshots.saveLocation(setting: nil, home: home), home + "/Desktop", "screenshots: macOS saves to the Desktop by default")
    eq(Screenshots.saveLocation(setting: "~/Pictures/Screenshots/", home: home), home + "/Pictures/Screenshots", "screenshots: custom save location")
    check(Screenshots.isMedia("a.PNG") && Screenshots.isMedia("b.mov") && !Screenshots.isMedia("c.txt") && Screenshots.isVideo("b.MOV"), "screenshots: media types")

    let now = d(2026, 12, 10, 15)   // a Thursday
    eq(Screenshots.section(for: d(2026, 12, 10, 9), now: now, calendar: cal).title, "Today", "sections: today")
    eq(Screenshots.section(for: d(2026, 12, 9, 23), now: now, calendar: cal).title, "Yesterday", "sections: yesterday")
    eq(Screenshots.section(for: d(2026, 12, 7), now: now, calendar: cal).title, "Earlier this week", "sections: this week")
    eq(Screenshots.section(for: d(2026, 12, 2), now: now, calendar: cal).title, "Earlier this month", "sections: this month")
    eq(Screenshots.section(for: d(2026, 11, 2), now: now, calendar: cal).title, "November", "sections: a month this year")
    let old = Screenshots.section(for: d(2025, 11, 2), now: now, calendar: cal)
    check(old.title == "November 2025" && old.order > Screenshots.section(for: d(2026, 11, 2), now: now, calendar: cal).order, "sections: older months come later, with the year")
    eq(Screenshots.monthFolder(d(2026, 3, 9), calendar: cal), "2026-03", "screenshots: month folder")

    check(ShotSearch.matches("invoice 4471", in: ["Screenshot.png", "Your Invoice\nTotal 4471 USD"]), "search: words across the text")
    check(!ShotSearch.matches("invoice paid", in: ["Your Invoice"]), "search: every word must appear")
    check(ShotSearch.matches("cafe", in: ["Café Menu"]), "search: ignores accents and case")
    eq(ShotSearch.snippet("total", text: "Your Invoice\nTotal 4471 USD"), "Total 4471 USD", "search: the line that matched")

    eq(ShotNaming.title(lines: [("9:41", 30), ("Mac Care Clean", 40), ("Caches, logs and leftovers in ten kinds", 14), ("https://example.com/a b", 50)]), "Mac Care Clean", "naming: the biggest real line")
    check(ShotNaming.title(lines: [("OK", 40), ("12:30 4G", 20)]) == nil, "naming: no title from noise")
    eq(ShotNaming.fileName(title: "Invoice: Dec/2026", date: d(2026, 12, 6), ext: "png", calendar: cal), "2026-12-06 Invoice - Dec-2026.png", "naming: safe file name with the date first")
}

print(failures == 0 ? "OrbitChecks: all \(count) checks passed" : "OrbitChecks: \(failures) of \(count) checks failed")
exit(failures == 0 ? 0 : 1)
