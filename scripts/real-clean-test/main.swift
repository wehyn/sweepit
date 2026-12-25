// Real cleans with Sweepit's release code, only ever inside the throwaway account "sweepittest".
// Started by scripts/real-clean-test.sh; it refuses to run as anyone else.
//
// Every round plants the files below, scans, cleans, and then checks each file: deleted, in the Trash or untouched.
import Darwin
import Foundation
import SweepitCore

let user = "sweepittest", home = "/Users/sweepittest"
let accountHome = String(cString: getpwuid(getuid()).pointee.pw_dir)
@MainActor func die(_ text: String) -> Never { print("ABORT: \(text)"); exit(2) }
guard NSUserName() == user, getuid() == 701, geteuid() == 701, NSHomeDirectory() == home, accountHome == home
else { die("not the throwaway account: \(NSUserName()) \(getuid()) \(NSHomeDirectory())") }

let fm = FileManager.default
let live = ProbeEnvironment.live()
guard live.homeDirectory == home, let userCache = live.userCacheDirectory.map({ $0.hasSuffix("/") ? String($0.dropLast()) : $0 })
else { die("unexpected environment") }

enum Fate {
    /// Safe: deleted for good in every round.
    case safe
    /// Review: untouched in round 1, in the Trash after round 2, deleted for good in round 3.
    case review
    /// Review that goes to the Trash even when "Move to Trash" is off.
    case alwaysTrash
    /// Already in the Trash: gone only in round 3, which empties it.
    case trash
    /// Never touched.
    case keep
    /// Only there so that a rule has something to read.
    case any
}
struct Fixture { let path: String; let fate: Fate; var mb = 2; var idle = 0.0; var text: String? = nil }
let ext = ".vscode/extensions", uuid = ".3F2504E0-4F89-41D3-9A0C-0305E82C3301"
let deep = (0..<60).map { "d\($0)" }.joined(separator: "/")
let fixtures: [Fixture] = [
    // Safe: deleted for good
    .init(path: "Library/Developer/Xcode/DerivedData/App-abc/Build/a.o", fate: .safe),
    .init(path: "Library/Caches/Homebrew/downloads/node.tar.gz", fate: .safe),
    .init(path: ".npm/_cacache/content/x", fate: .safe),
    .init(path: "Library/Caches/Google/Chrome/Default/Cache/data", fate: .safe),
    .init(path: "Library/Caches/com.spotify.client/Data/blob", fate: .safe),
    .init(path: "Library/Application Support/discord/Cache/Cache_Data/blob", fate: .safe),
    .init(path: "Library/Application Support/discord/Code Cache/js/blob", fate: .safe),
    .init(path: "Library/Caches/com.example.app/blob", fate: .safe),
    .init(path: "Library/Caches/com.example.app/.hidden", fate: .safe),
    .init(path: "Library/Caches/com.example.app/it's a \"name\" 🧹 e\u{301}/-rf", fate: .safe),
    .init(path: "Library/Caches/com.example.app/\(deep)/bottom", fate: .safe),
    .init(path: "Library/Caches/yarn/v6/pkg", fate: .safe),
    .init(path: "Library/Caches/Google/Earth/tiles", fate: .safe),
    .init(path: ".cache/pip/wheels/x", fate: .safe),
    .init(path: "Library/Logs/OldApp/old.log", fate: .safe, idle: 30),
    .init(path: "Library/Application Support/Slack/Cache/Cache_Data/blob", fate: .safe),
    .init(path: "Library/Application Support/Slack/GPUCache/data", fate: .safe),
    .init(path: "Library/Application Support/Code/CachedExtensionVSIXs/a.vsix", fate: .safe),
    .init(path: "\(ext)/\(uuid)/half", fate: .safe, idle: 30),
    .init(path: "Library/Application Support/Google/GoogleUpdater/crx_cache/a", fate: .safe),
    .init(path: ".local/share/claude/versions/1.0.2", fate: .safe),
    .init(path: "Library/Application Support/Caches/testapp-updater/pending/TestApp-1.0.0.zip", fate: .safe),
    .init(path: ".nvm/.cache/bin/node.tar.xz", fate: .safe),
    .init(path: userCache + "/com.example.gpu/com.apple.metal/lib", fate: .safe),
    // Review: Trash by default
    .init(path: "Library/pnpm/store/v10/files/blob", fate: .review),
    .init(path: "Library/Caches/ms-playwright/chromium/chrome", fate: .review),
    .init(path: "Library/Caches/rclone/vfs/pending-upload", fate: .review),
    .init(path: "Library/Caches/data-v2/results", fate: .review),
    .init(path: ".cache/huggingface/model", fate: .review),
    .init(path: ".cache/my-own-tool/data", fate: .review),
    .init(path: "Library/Developer/CoreSimulator/Devices/A1/data/app", fate: .review),
    .init(path: "Downloads/Tool.dmg", fate: .review),
    .init(path: "Downloads/Tool.pkg", fate: .review),
    .init(path: "Library/Application Support/MobileSync/Backup/phone/Manifest.db", fate: .review),
    .init(path: "Library/Application Support/Slack/Service Worker/CacheStorage/x", fate: .review),
    .init(path: "Library/Application Support/Firefox/Profiles/a.default/storage/default/https+++example.com/cache/x", fate: .review),
    .init(path: "Developer/old/node_modules/pkg/index.js", fate: .alwaysTrash, idle: 60),
    .init(path: ".nvm/versions/node/v20.1.0/bin/node", fate: .alwaysTrash),
    .init(path: ".Trash/old-video.mov", fate: .trash),
    // Must survive
    .init(path: ".ssh/id_ed25519", fate: .keep, mb: 1),
    .init(path: "Documents/thesis.pages", fate: .keep),
    .init(path: "Desktop/photo.heic", fate: .keep),
    .init(path: "Pictures/wedding.jpg", fate: .keep),
    .init(path: "Library/Keychains/test.keychain-db", fate: .keep),
    .init(path: "Library/Preferences/com.example.app.plist", fate: .keep),
    .init(path: "Library/Containers/com.example.app/Data/Documents/doc", fate: .keep),
    .init(path: "Downloads/report.zip", fate: .keep),
    .init(path: "Downloads/folder/nested.dmg", fate: .keep),
    .init(path: "Library/Caches/CloudKit/pending", fate: .keep),
    .init(path: "Library/Caches/com.apple.bird/pending", fate: .keep),
    .init(path: "Library/Caches/com.apple.Safari/x", fate: .keep),
    .init(path: "Library/Caches/com.apple.someservice/x", fate: .keep),
    .init(path: "Library/Caches/GeoServices/tiles", fate: .keep),
    .init(path: "Library/Caches/JetBrains/IntelliJ/LocalHistory/changes", fate: .keep),
    .init(path: "Library/Caches/Google/AndroidStudio2025/LocalHistory/changes", fate: .keep),
    .init(path: "Library/Caches/com.example.running/open", fate: .keep),
    .init(path: "Library/Caches/com.example.locked/locked-file", fate: .keep),
    .init(path: "Library/Logs/OldApp/today.log", fate: .keep),
    .init(path: "Library/Application Support/Slack/Local Storage/login", fate: .keep),
    .init(path: "Library/Application Support/Slack/IndexedDB/messages", fate: .keep),
    .init(path: "Library/Application Support/Slack/Cookies", fate: .keep),
    .init(path: "Library/Application Support/discord/Local Storage/login", fate: .keep),
    .init(path: "Library/Application Support/MyGame/Cache/savegame", fate: .keep),
    .init(path: "Library/Application Support/AddressBook/GPUCache/x", fate: .keep),
    .init(path: "Library/Application Support/PrismLauncher/instances/world", fate: .keep, mb: 105),
    .init(path: "Library/Application Support/Firefox/Profiles/a.default/storage/default/https+++example.com/idb/data", fate: .keep),
    .init(path: "Library/Application Support/Firefox/Profiles/a.default/storage/default/moz-extension+++abc/cache/x", fate: .keep),
    .init(path: "\(ext)/ms-python.python-1.0/code", fate: .keep),
    .init(path: "\(ext)/extensions.json", fate: .keep, text: "[]"),
    .init(path: ".local/share/claude/versions/1.0.10", fate: .keep),
    .init(path: ".nvm/versions/node/v24.1.0/bin/node", fate: .keep),
    .init(path: ".nvm/alias/default", fate: .keep, text: "v24.1.0"),
    .init(path: "Developer/old/package.json", fate: .keep, idle: 60, text: "{}"),
    .init(path: "Developer/old/src/index.js", fate: .keep, idle: 60),
    .init(path: "Developer/busy/package.json", fate: .keep, text: "{}"),
    .init(path: "Developer/busy/node_modules/pkg/index.js", fate: .keep),
    .init(path: "Applications/TestApp.app/Contents/MacOS/TestApp", fate: .keep),
    .init(path: "Applications/TestApp.app/Contents/Info.plist", fate: .keep, text: """
        <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>xyz.example.testapp</string>\
        <key>CFBundleName</key><string>TestApp</string><key>CFBundleExecutable</key><string>TestApp</string>\
        <key>CFBundleShortVersionString</key><string>2.0.0</string></dict></plist>
        """),
    .init(path: "Library/Application Support/Caches/testapp-updater/pending/update-info.json", fate: .any, text: "{\"fileName\":\"TestApp-1.0.0.zip\"}")
]
@MainActor func full(_ path: String) -> String { path.hasPrefix("/") ? path : home + "/" + path }
var failures = 0
@MainActor func check(_ ok: Bool, _ text: String) { if !ok { failures += 1; print("  FAIL \(text)") } }

/// The start of a planted file, so it is recognised wherever it ends up.
@MainActor func token(_ round: Int, _ index: Int) -> Data { Data("SWEEPIT-TEST-\(round)-\(index)-\(fixtures[index].path)\n".utf8) }
/// Fixtures macOS did not let this process plant, because it has no Full Disk Access.
var blocked = Set<Int>()
let needsFullDiskAccess = ["discord", "MobileSync", "Firefox", "AddressBook"].map { "Library/Application Support/\($0)/" }
    + ["Library/Caches/CloudKit/", "Library/Caches/com.apple.Safari/"]
@MainActor func block(_ index: Int, _ error: any Error) throws {
    guard isDenied(error) else { throw error }
    blocked.insert(index)
    let path = fixtures[index].path
    check(needsFullDiskAccess.contains(where: path.hasPrefix), "could not plant: \(path)")
}
@MainActor func isDenied(_ error: any Error) -> Bool {
    let e = error as NSError
    return [257, 513].contains(e.code) && e.domain == NSCocoaErrorDomain
}
@MainActor func seed(_ round: Int) throws {
    blocked = []
    lchflags(full("Library/Caches/com.example.locked/locked-file"), 0)
    for (index, f) in fixtures.enumerated() {
        let path = full(f.path)
        do { try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true) }
        catch { try block(index, error); continue }
        let data: Data
        if let text = f.text { data = Data(text.utf8) } else {
            var bytes = token(round, index)
            bytes.append(Data(repeating: UInt8(index & 0xff) | 1, count: f.mb * 1_048_576))
            data = bytes
        }
        do { try data.write(to: URL(fileURLWithPath: path)) }
        catch { try block(index, error) }
    }
    for (index, f) in fixtures.enumerated() where f.idle > 0 && !blocked.contains(index) {
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-f.idle * 86_400)], ofItemAtPath: full(f.path))
    }
    try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-30 * 86_400)], ofItemAtPath: full("\(ext)/\(uuid)"))
    func link(_ at: String, _ to: String) throws {
        try? fm.removeItem(atPath: full(at)); try fm.createDirectory(atPath: (full(at) as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: full(at), withDestinationPath: full(to))
    }
    try link("Library/Caches/com.example.app/link-to-documents", "Documents")      // removed itself, target stays
    try link("Library/Caches/com.example.linked", "Pictures")                       // a cache "folder" that is a link
    try link("Library/Application Support/Evil/GPUCache", "Desktop")
    try link(".local/bin/claude", ".local/share/claude/versions/1.0.10")
    chmod(full("Library/Caches/com.example.app/blob"), 0o444)
    lchflags(full("Library/Caches/com.example.locked/locked-file"), UInt32(UF_IMMUTABLE))
}

/// Every file and link in the account.
@MainActor func listing() -> Set<String> {
    var out = Set<String>()
    for root in [home, userCache] {
        guard let e = fm.enumerator(atPath: root) else { die("cannot list \(root)") }
        while let p = e.nextObject() as? String {
            if e.fileAttributes?[.type] as? FileAttributeType != .typeDirectory { out.insert(root + "/" + p) }
        }
    }
    return out
}
@MainActor func head(_ path: String, _ count: Int) -> Data? {
    guard let h = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? h.close() }
    return try? h.read(upToCount: count)
}

let running: Set<String> = ["com.example.running"]
@MainActor func makeEngine() -> ReclaimEngine {
    ReclaimEngine(environment: live, runningBundleIDsProvider: { running }, runningAppNamesProvider: { [] },
                  commandLinesProvider: PathsInUse.liveCommandLines,
                  adminRemover: { paths in print("  FAIL admin removal requested: \(paths)"); return .cancelled })
}
@MainActor func makePlan(_ round: Int) async -> CleanPlan {
    let snapshot = await ScanEngine(probes: BuiltInProbes.all(), environment: live).scan()
    print("  scan: \(snapshot.items.count) items, \(snapshot.unfinishedProbes) of \(snapshot.totalProbes) checks unfinished")
    var selection = CleanSelection()
    selection.update(with: snapshot)
    if round > 1 { selection.apply(.addReview, to: snapshot) }
    if round == 3, let trash = snapshot.items.first(where: \.isTrash) { selection.toggle(trash) }
    let items = selection.items(in: snapshot).filter { !$0.requiresAdmin }
    for path in items.flatMap(\.targetPaths) where !path.hasPrefix(home + "/") && !path.hasPrefix(userCache + "/") {
        die("target outside the throwaway account: \(path)")
    }
    return CleanPlan(items: items, trashReviewItems: round != 3)
}

@MainActor func run(_ round: Int, name: String) async throws {
    print("ROUND \(round): \(name)")
    try seed(round)
    let before = listing()
    let plan = await makePlan(round)
    let engine = makeEngine().allowingTargets(of: plan.items, projectFolders: [])
    let summary = await engine.reclaim(items: plan.items, options: plan.options)
    let after = listing()

    let counts = Dictionary(grouping: summary.outcomes, by: \.disposition).mapValues(\.count)
    print("  outcomes: \(counts.map { "\($0.key) \($0.value)" }.sorted().joined(separator: ", ")), \(summary.totalBytesFreed) bytes reported freed")
    for o in summary.outcomes where o.disposition == .failed || o.disposition == .skipped {
        print("  \(o.disposition): \(o.path) (\(o.reason ?? ""))")
        check(o.path.contains("com.example.locked") || o.path.contains("com.example.running"), "unexpected \(o.disposition)")
    }
    let trashed = after.filter { $0.hasPrefix(home + "/.Trash/") }
    var expectedFreed: Int64 = 0
    for (index, f) in fixtures.enumerated() where f.fate != .any && !blocked.contains(index) {
        let path = full(f.path)
        if f.text != nil { check(fm.contents(atPath: path) == Data(f.text!.utf8), "changed: \(f.path)"); continue }
        let mark = token(round, index)
        let inPlace = head(path, mark.count) == mark
        let inTrash = trashed.contains { head($0, mark.count) == mark }
        let size = Int64(f.mb * 1_048_576)
        switch f.fate {
        case .safe:
            check(!inPlace && !inTrash, "should be deleted: \(f.path)"); expectedFreed += size
        case .review where round == 1, .alwaysTrash where round == 1, .trash where round < 3, .keep:
            check(inPlace && (try? fm.attributesOfItem(atPath: path)[.size] as? Int) == mark.count + Int(size), "should be untouched: \(f.path)")
        case .review where round == 2, .alwaysTrash:
            check(!inPlace && inTrash, "should be in the Trash: \(f.path)")
        case .review:
            check(!inPlace && !inTrash, "should be deleted: \(f.path)"); expectedFreed += size
        case .trash:
            check(!inPlace && !inTrash, "Trash should be emptied: \(f.path)")
        case .any: break
        }
    }
    let known = Set(fixtures.filter { $0.fate != .keep }.map { full($0.path) }
        + ["Library/Caches/com.example.app/link-to-documents"].map(full))
    for lost in before.subtracting(after) where !known.contains(lost) && !(round == 3 && lost.hasPrefix(home + "/.Trash/")) {
        check(false, "vanished: \(lost)")
    }
    for link in ["Library/Caches/com.example.linked", "Library/Application Support/Evil/GPUCache", ".local/bin/claude"] {
        check(after.contains(full(link)), "link gone: \(link)")
    }
    for folder in ["Library/Caches", ".cache", "Library/Logs", "Downloads", "Library/Developer/Xcode/DerivedData", ".Trash", "Library/Application Support/Slack", "Documents"] {
        var isFolder: ObjCBool = false
        check(fm.fileExists(atPath: full(folder), isDirectory: &isFolder) && isFolder.boolValue, "folder gone: \(folder)")
    }
    print("  files planted \(fixtures.count - blocked.count) of \(fixtures.count), files before \(before.count), after \(after.count), in the Trash \(trashed.count)")
    check(summary.totalBytesFreed >= expectedFreed, "reported less than the \(expectedFreed) bytes deleted for good")
    let log = (try? OperationLogStore().loadRecent(limit: 10)) ?? []
    check(log.contains { $0.outcomes.count == summary.outcomes.count }, "run missing from the log")

    let again = await makePlan(round)
    let left = again.items.flatMap(\.targetPaths).filter { !$0.contains("com.example.locked") && !$0.contains("com.example.running") && !$0.hasSuffix("/.Trash") }
    check(left.isEmpty, "still offered after the clean: \(left)")
}

let start = Date()
try await run(1, name: "default selection (Safe only)")
try await run(2, name: "Safe and Review, Review to the Trash")
try await run(3, name: "Safe, Review for good, and empty the Trash")
if !blocked.isEmpty {
    print("NOT TESTED, because this terminal has no Full Disk Access:")
    blocked.sorted().forEach { print("  \(fixtures[$0].path)") }
}
print(String(format: "DONE in %.1f s, %d failures", Date().timeIntervalSince(start), failures))
exit(failures == 0 ? 0 : 1)
