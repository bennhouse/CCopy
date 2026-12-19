import Darwin
import Foundation

public enum BackupError: LocalizedError, Equatable {
    case sourceMissing, sourceNotFolder, sourceUnreadable(String)
    case destinationMissing, destinationNotWritable(String)
    case overlap, busy, cancelled
    case noSpace(needed: Int64, free: Int64)
    case diskFull
    /// The folder lost most of its files since the last backup: replacing that backup needs a yes.
    case shrunk(before: Int, now: Int)
    case notOurs(String)
    case failed(String)

    public var errorDescription: String? {
        func size(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
        switch self {
        case .sourceMissing: return "La cartella originale non si trova."
        case .sourceNotFolder: return "Non è una cartella."
        case .sourceUnreadable(let why): return "La cartella originale non si può leggere: \(why)"
        case .destinationMissing: return "La destinazione non si trova. Il disco è collegato?"
        case .destinationNotWritable(let why): return "Non si può scrivere nella destinazione: \(why)"
        case .overlap: return "La destinazione è dentro la cartella da copiare. Scegline un'altra."
        case .busy: return "Un altro backup di questa cartella è già in corso."
        case .cancelled: return "Backup fermato."
        case .noSpace(let needed, let free): return "Spazio insufficiente: servono \(size(needed)), liberi \(size(free))."
        case .diskFull: return "Il disco di destinazione si è riempito."
        case .shrunk(let before, let now): return "La cartella ora ha \(now) file, nell'ultimo backup erano \(before)."
        case .notOurs(let name): return "Nella destinazione c'è già \"\(name)\", che non è un backup di questa cartella."
        case .failed(let why): return why
        }
    }
}

public struct BackupReport: Sendable {
    public var url: URL
    public var files = 0
    public var bytes: Int64 = 0
    /// Things that should be in the copy and are not, or could not be confirmed.
    public var problems: [String] = []
    /// Sockets and pipes: they hold no data.
    public var skipped: [String] = []
    /// Git histories left as they were, and why. The copy is good all the same.
    public var notices: [String] = []
    /// Just before the last look at the original: what changes after this is not in the copy.
    public var asOf = Date()
    public var complete: Bool { problems.isEmpty }
}

public struct BackupProgress: Sendable {
    public var fraction: Double
    public var files: Int
    public var totalFiles: Int
    /// Before the copy: Git is gathering a history.
    public var compacting = false
}

/// Copies a folder into a new dated folder and checks every byte of it.
///
/// Rules the code keeps:
/// - the source is only listed and opened for reading, except for Git's own files when asked (see GitHistory);
/// - the copy grows in a hidden ".in-corso-" folder and gets its dated name only when it is done,
///   so a dated folder is never half a backup;
/// - older backups are never changed or deleted. The only folders removed are ".in-corso-" ones.
public enum Backup {
    public static let container = "Backup CCopy"
    /// The app was called Spare: backups made then are found here, and the next backup renames the folder.
    static let oldContainer = "Backup Spare"
    static let stagingPrefix = ".in-corso-"
    static let markerName = ".origine"
    static let asidePrefix = ".vecchio-"
    static let incompleteSuffix = " (incompleto)"
    static let maxPasses = 3

    // MARK: Where things go

    public static func itemFolder(destination: URL, folder: String) -> URL {
        destination.appendingPathComponent(containerName(destination), isDirectory: true).appendingPathComponent(folder, isDirectory: true)
    }

    static func containerName(_ destination: URL) -> String {
        entry(destination.path + "/" + container) == nil && isOldContainer(destination) ? oldContainer : container
    }

    /// Only a folder the app made: at least one folder inside carries its marker.
    private static func isOldContainer(_ destination: URL) -> Bool {
        let old = destination.path + "/" + oldContainer
        return entry(old)?.kind == .folder && ((try? children(old)) ?? []).contains { entry(old + "/" + $0 + "/" + markerName)?.kind == .file }
    }

    /// A rename only: nothing is copied, deleted or uploaded again. If it fails the old name goes on working.
    static func adoptOldContainer(_ destination: URL) {
        guard containerName(destination) == oldContainer else { return }
        rename(destination.path + "/" + oldContainer, destination.path + "/" + container)
    }

    /// The folder name for a source: its own name, or "name 2" when another source already took it.
    public static func folderName(for source: URL, destination: URL, taken: Set<String>) -> String {
        let base = source.lastPathComponent.replacingOccurrences(of: ":", with: "-")
        let used = Set(taken.map { $0.lowercased() })
        var name = base, n = 2
        while true {
            let dir = itemFolder(destination: destination, folder: name)
            let exists = FileManager.default.fileExists(atPath: dir.path)
            let owner = try? String(contentsOf: dir.appendingPathComponent(markerName), encoding: .utf8)
            if !used.contains(name.lowercased()), !exists || owner == source.path { return name }
            name = "\(base) \(n)"
            n += 1
        }
    }

    /// Finished backups, newest first.
    public static func list(destination: URL, folder: String) -> [URL] {
        let dir = itemFolder(destination: destination, folder: folder)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { !$0.hasPrefix(".") && date(fromName: $0) != nil }.sorted(by: >)
            .map { dir.appendingPathComponent($0, isDirectory: true) }
    }

    static func formatter() -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return f
    }

    public static func date(fromName name: String) -> Date? { formatter().date(from: String(name.prefix(19))) }

    static func real(_ url: URL) -> String? {
        guard let p = realpath(url.path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }

    /// True when the copy would land inside the folder being copied (or the other way round).
    public static func overlaps(source: URL, destination: URL, folder: String) -> Bool {
        guard let s = real(source), let d = real(destination) else { return false }
        func inside(_ a: String, _ b: String) -> Bool {
            let a = a.lowercased(), b = b.lowercased()
            return a == b || a.hasPrefix(b == "/" ? b : b + "/")
        }
        let target = (d as NSString).appendingPathComponent(containerName(destination)) + "/" + folder
        return inside(target, s) || inside(s, target)
    }

    public static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        var x = stat(), y = stat()
        return stat(a.path, &x) == 0 && stat(b.path, &y) == 0 && x.st_dev == y.st_dev
    }

    /// The mount point holding a path: tells a disk from the empty folder it can leave in /Volumes.
    public static func mountPoint(_ url: URL) -> String? {
        var s = statfs()
        guard statfs(url.path, &s) == 0 else { return nil }
        return withUnsafePointer(to: &s.f_mntonname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
    }

    // MARK: Scan

    enum Kind: Equatable { case folder, file, link, special }

    struct Entry: Equatable {
        var kind: Kind
        var size: Int64 = 0
        var seconds = 0
        var nanos = 0
        /// Moves at every write, even when a program puts the old modification date back.
        var changed = 0
        var changedNanos = 0
        var inode: UInt64 = 0
        var dataless = false
    }

    static func entry(_ path: String) -> Entry? {
        var s = stat()
        guard lstat(path, &s) == 0 else { return nil }
        switch s.st_mode & S_IFMT {
        case S_IFDIR: return Entry(kind: .folder)
        case S_IFREG:
            return Entry(kind: .file, size: s.st_size, seconds: s.st_mtimespec.tv_sec, nanos: s.st_mtimespec.tv_nsec,
                         changed: s.st_ctimespec.tv_sec, changedNanos: s.st_ctimespec.tv_nsec, inode: s.st_ino, dataless: s.st_flags & 0x4000_0000 != 0)
        case S_IFLNK:
            return Entry(kind: .link, seconds: s.st_mtimespec.tv_sec, nanos: s.st_mtimespec.tv_nsec,
                         changed: s.st_ctimespec.tv_sec, changedNanos: s.st_ctimespec.tv_nsec, inode: s.st_ino)
        default: return Entry(kind: .special)
        }
    }

    struct Tree {
        var entries: [String: Entry] = [:]
        var order: [String] = []        // parents before children
        var problems: [String: String] = [:]
        var bytes: Int64 { entries.values.reduce(0) { $0 + $1.size } }
        var files: Int { entries.values.reduce(0) { $0 + ($1.kind == .folder || $1.kind == .special ? 0 : 1) } }
    }

    static func scan(_ root: String, excluded: Set<String> = [], cancelled: () -> Bool = { false }) throws -> Tree {
        var tree = Tree()
        var rootStat = stat()
        guard lstat(root, &rootStat) == 0 else { throw BackupError.sourceMissing }
        func walk(_ rel: String) throws {
            if cancelled() { throw BackupError.cancelled }
            let dir = rel.isEmpty ? root : root + "/" + rel
            let names: [String]
            do { names = try children(dir) } catch {
                if rel.isEmpty { throw BackupError.sourceUnreadable(reason(error)) }
                if entry(dir) != nil { tree.problems[rel] = "cartella non leggibile: \(reason(error))" }
                return
            }
            for name in names.sorted() where !isClutter(dir, name, top: rel.isEmpty) {
                let r = rel.isEmpty ? name : rel + "/" + name
                if excluded.contains(r) { continue }
                guard let e = entry(root + "/" + r) else { continue }
                tree.entries[r] = e
                tree.order.append(r)
                guard e.kind == .folder else { continue }
                var s = stat()
                if lstat(root + "/" + r, &s) == 0, s.st_dev != rootStat.st_dev {
                    tree.problems[r] = "è un altro disco, non copiato"
                } else {
                    try walk(r)
                }
            }
        }
        try walk("")
        return tree
    }

    /// Names inside a folder. FileManager silently hides every "._" file, also the ones a person made.
    static func children(_ dir: String) throws -> [String] {
        func fail() -> Error { NSError(domain: NSCocoaErrorDomain, code: 0, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(errno))]) }
        guard let d = opendir(dir) else { throw fail() }
        defer { closedir(d) }
        var names: [String] = []
        while true {
            errno = 0
            guard let e = readdir(d) else { if errno != 0 { throw fail() }; return names }
            let name = withUnsafePointer(to: &e.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name != ".", name != ".." { names.append(name) }
        }
    }

    // MARK: macOS clutter

    /// Finder window settings, "._" companions and the service folders at the top of a disk.
    static func isClutter(_ dir: String, _ name: String, top: Bool) -> Bool {
        if name == ".DS_Store" { return entry(dir + "/" + name)?.kind == .file }
        if top, [".Spotlight-V100", ".fseventsd", ".Trashes", ".TemporaryItems", ".DocumentRevisions-V100"].contains(name) { return true }
        return isCompanion(dir, name)
    }

    /// A "._name" file written by macOS next to "name": checked by its signature, since a person can use that name too.
    static func isCompanion(_ dir: String, _ name: String) -> Bool {
        guard name.hasPrefix("._"), name.count > 2, entry(dir + "/" + name)?.kind == .file,
              entry(dir + "/" + name.dropFirst(2)) != nil else { return false }
        let f = open(dir + "/" + name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard f >= 0 else { return false }
        defer { close(f) }
        var magic = [UInt8](repeating: 0, count: 4)
        return read(f, &magic, 4) == 4 && magic == [0x00, 0x05, 0x16, 0x07]
    }

    /// Removes the companion macOS wrote next to something we just copied. Old fonts and aliases keep real data there: those stay.
    static func dropCompanion(of path: String) {
        let dir = (path as NSString).deletingLastPathComponent, name = "._" + (path as NSString).lastPathComponent
        guard getxattr(path, "com.apple.ResourceFork", nil, 0, 0, XATTR_NOFOLLOW) <= 0, isCompanion(dir, name) else { return }
        unlink(dir + "/" + name)
    }

    static func reason(_ error: Error) -> String {
        let e = error as NSError
        if let u = e.userInfo[NSUnderlyingErrorKey] as? NSError, u.domain == NSPOSIXErrorDomain { return reason(Int32(u.code)) }
        return e.localizedDescription
    }

    static func reason(_ code: Int32) -> String {
        switch code {
        case EACCES, EPERM: return "permesso negato"
        case EFBIG: return "file troppo grande per questo disco"
        case EIO: return "errore di lettura o scrittura del disco"
        case ENOENT: return "non si trova"
        default: return String(cString: strerror(code))
        }
    }

    // MARK: Run

    public static func run(source: URL, destination: URL, folder: String, excluded: Set<String> = [], force: Bool = false,
                           compactGit: Bool = false, date: Date = Date(),
                           cancelled: @escaping @Sendable () -> Bool = { false },
                           progress: @escaping @Sendable (BackupProgress) -> Void = { _ in }) throws -> BackupReport {
        try run(source: source, destination: destination, folder: folder, excluded: excluded, force: force, date: date, inPlace: nil, compactGit: compactGit,
                cancelled: cancelled, progress: progress, afterPass: { _ in })
    }

    /// `afterPass` lets the tests change the source while it is being copied.
    /// `inPlace`: nil decides by itself (cloud folders are updated file by file, so only what changed is uploaded).
    public static func run(source: URL, destination: URL, folder: String, excluded: Set<String>, force: Bool, date: Date, inPlace: Bool?,
                           compactGit: Bool = false, git: String? = GitHistory.find(),
                           cancelled: @escaping @Sendable () -> Bool,
                           progress: @escaping @Sendable (BackupProgress) -> Void,
                           afterPass: (Int) -> Void) throws -> BackupReport {
        let fm = FileManager.default
        guard let src = real(source) else { throw BackupError.sourceMissing }
        guard entry(src)?.kind == .folder else { throw BackupError.sourceNotFolder }
        guard let dst = real(destination), entry(dst)?.kind == .folder else { throw BackupError.destinationMissing }
        guard !folder.isEmpty, !folder.hasPrefix("."), !folder.contains("/") else { throw BackupError.failed("Nome non valido.") }
        guard !overlaps(source: source, destination: destination, folder: folder) else { throw BackupError.overlap }

        var tree = try scan(src, excluded: excluded, cancelled: cancelled)

        // Space. Copies on the same APFS volume are clones and take no room.
        var fs = statfs()
        guard statfs(dst, &fs) == 0 else { throw BackupError.destinationMissing }
        let type = withUnsafePointer(to: &fs.f_fstypename) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { String(cString: $0) }
        }
        let clones = type == "apfs" && sameVolume(URL(fileURLWithPath: src), URL(fileURLWithPath: dst))
        if !clones {
            let free = Int64(fs.f_bavail) * Int64(fs.f_bsize)
            let needed = tree.bytes + Int64(tree.order.count) * 4096 + 10_000_000
            if needed > free { throw BackupError.noSpace(needed: needed, free: free) }
        }

        adoptOldContainer(URL(fileURLWithPath: dst))
        let item = itemFolder(destination: URL(fileURLWithPath: dst), folder: folder)
        do { try fm.createDirectory(at: item, withIntermediateDirectories: true) } catch {
            throw BackupError.destinationNotWritable(reason(error))
        }
        let marker = item.appendingPathComponent(markerName).path
        // Old backups get replaced here, so the folder must be one CCopy made for this very source.
        let owner = try? String(contentsOfFile: marker, encoding: .utf8)
        if let owner, !owner.isEmpty, owner != source.path { throw BackupError.notOurs(folder) }
        if owner == nil, try !children(item.path).filter({ $0 != ".DS_Store" }).isEmpty { throw BackupError.notOurs(folder) }
        // One backup at a time per folder, also across two copies of the app.
        let lock = open(marker, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard lock >= 0 else { throw BackupError.destinationNotWritable(reason(errno)) }
        defer { close(lock) }
        if flock(lock, LOCK_EX | LOCK_NB) != 0, errno == EWOULDBLOCK { throw BackupError.busy }
        try? Data(source.path.utf8).write(to: URL(fileURLWithPath: marker), options: [])

        // Left by a crash or a pulled cable: never a finished backup.
        for name in (try? fm.contentsOfDirectory(atPath: item.path)) ?? [] where name.hasPrefix(stagingPrefix) {
            removeStaging(item.path + "/" + name)
        }
        recover(item)
        // Disks without extended attributes (FAT32, exFAT) get "._" files.
        let companions = type != "apfs" && type != "hfs"
        defer {
            if companions { for path in [marker, item.path, item.deletingLastPathComponent().path] { dropCompanion(of: path) } }
        }

        let previous = list(destination: URL(fileURLWithPath: dst), folder: folder)
        if !force, let last = previous.first(where: { !isIncomplete($0) }) {
            let before = try scan(last.path, excluded: excluded, cancelled: cancelled)
            let files = GitHistory.comparableFiles(now: tree, before: before)
            if files.now * 2 < files.before { throw BackupError.shrunk(before: before.files, now: tree.files) }
        }

        // Only now that the backup can really start. A failure here never stops it.
        var notices: [String] = []
        if compactGit {
            let outcome = try GitHistory.compact(src, tree: tree, excluded: excluded, git: git, cancelled: cancelled,
                                                 started: { progress(BackupProgress(fraction: 0, files: 0, totalFiles: 0, compacting: true)) })
            notices = outcome.notices
            if outcome.changed { tree = try scan(src, excluded: excluded, cancelled: cancelled) }
        }

        // In the cloud nothing half-made may be uploaded: there the copy is prepared on this Mac.
        let cloud = inPlace ?? isCloud(URL(fileURLWithPath: dst))
        let temporary = NSTemporaryDirectory() + "CCopy"
        if cloud { try? fm.createDirectory(atPath: temporary, withIntermediateDirectories: true) }
        let staging = (cloud ? temporary : item.path) + "/" + stagingPrefix + UUID().uuidString
        guard mkdir(staging, 0o700) == 0 else { throw BackupError.destinationNotWritable(reason(errno)) }
        var finished = false
        defer { if !finished { removeStaging(staging) } }

        let meter = Meter(total: max(1, tree.bytes * 2), files: tree.files, cancelled: cancelled, report: progress)
        var done: [String: Entry] = [:]
        var problems: [String: String] = [:]
        var skipped: Set<String> = []
        var asOf = Date()

        // Copy, then look at the source again: what changed meanwhile is copied again.
        for pass in 1...maxPasses {
            problems = tree.problems
            skipped = []
            for gone in done.keys.sorted(by: >) where tree.entries[gone]?.kind != done[gone]?.kind {
                removeInside(staging, gone)
                done[gone] = nil
            }
            for rel in tree.order {
                if cancelled() { throw BackupError.cancelled }
                let e = tree.entries[rel]!
                if done[rel] == e { continue }
                let from = src + "/" + rel, to = staging + "/" + rel
                switch e.kind {
                case .special:
                    skipped.insert(rel)
                case .folder:
                    if mkdir(to, 0o700) == 0 { done[rel] = e } else {
                        try stopIfFatal(errno, dst)
                        problems[rel] = reason(errno)
                    }
                case .file, .link:
                    if done[rel] != nil { removeInside(staging, rel); done[rel] = nil }
                    if let code = copy(from, to, e, clone: clones, meter) {
                        if cancelled() { throw BackupError.cancelled }
                        try stopIfFatal(code, dst)
                        removeInside(staging, rel)
                        if entry(from) != nil { problems[rel] = reason(code) }
                        continue
                    }
                    meter.files += 1
                    if try same(from, to, e.kind, meter) {
                        done[rel] = e
                    } else {
                        removeInside(staging, rel)
                        if entry(from) != nil { problems[rel] = "la copia non corrisponde all'originale" }
                    }
                }
            }
            afterPass(pass)
            asOf = Date()
            let now = try scan(src, excluded: excluded, cancelled: cancelled)
            let settled = now.entries == tree.entries
            if settled { break }
            if pass == maxPasses {
                for (rel, e) in now.entries where tree.entries[rel] != e { problems[rel] = "cambiava durante il backup" }
                for rel in tree.entries.keys where now.entries[rel] == nil { problems[rel] = "eliminato durante il backup" }
            } else {
                tree = now
            }
        }

        // Dates, permissions and tags of the folders, children first so nothing touches them again.
        // "._" files: dropped before each parent's dates are set.
        func tidy(_ rel: String) {
            let name = (rel as NSString).lastPathComponent, parent = (rel as NSString).deletingLastPathComponent
            if companions, done[parent.isEmpty ? "._" + name : parent + "/._" + name] == nil { dropCompanion(of: staging + "/" + rel) }
        }
        for (rel, e) in done where e.kind != .folder { tidy(rel) }
        for rel in tree.order.reversed() where done[rel]?.kind == .folder {
            folderDetails(src + "/" + rel, staging + "/" + rel)
            tidy(rel)
        }
        folderDetails(src, staging)

        // Last look at the copy itself.
        for (rel, e) in done {
            let c = entry(staging + "/" + rel)
            if c?.kind != e.kind || c?.size != e.size { problems[rel] = "manca nella copia" }
        }
        if cancelled() { throw BackupError.cancelled }
        _ = sync_volume_np(staging, SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT)

        let stamp = formatter().string(from: date)
        let final: String
        if cloud {
            final = try update(item, from: staging, source: src, tree: tree, done: done, problems: &problems, stamp: stamp)
        } else {
            final = try replace(item, with: staging, complete: problems.isEmpty, stamp: stamp)
            finished = true
            if companions {
                dropCompanion(of: final)
                unlink(item.path + "/._" + (staging as NSString).lastPathComponent)
            }
        }
        _ = sync_volume_np(item.path, SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT)

        var report = BackupReport(url: URL(fileURLWithPath: final, isDirectory: true))
        for e in done.values where e.kind != .folder { report.files += 1; report.bytes += e.size }
        report.problems = problems.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
        report.skipped = skipped.sorted()
        report.notices = notices
        report.asOf = asOf
        progress(BackupProgress(fraction: 1, files: report.files, totalFiles: report.files))
        return report
    }

    // MARK: Taking the place of the old backup

    static func isIncomplete(_ url: URL) -> Bool { url.lastPathComponent.contains(incompleteSuffix) }

    static func freeName(_ item: URL, _ name: String) -> String {
        var path = item.path + "/" + name, n = 2
        while entry(path) != nil { path = item.path + "/" + name + " \(n)"; n += 1 }
        return path
    }

    /// The old backup goes only once the new one, copied and checked, has its final name.
    /// An incomplete one never replaces a complete one.
    static func replace(_ item: URL, with staging: String, complete: Bool, stamp: String) throws -> String {
        var aside: [(from: String, to: String)] = []
        func putBack() { for a in aside { rename(a.to, a.from) } }
        for old in children(of: item) where complete || isIncomplete(old) {
            let to = item.path + "/" + asidePrefix + old.lastPathComponent
            guard rename(old.path, to) == 0 else {
                let code = errno
                putBack()
                throw BackupError.failed("Il vecchio backup non si può sostituire: \(reason(code))")
            }
            aside.append((old.path, to))
        }
        let final = freeName(item, stamp + (complete ? "" : incompleteSuffix))
        guard rename(staging, final) == 0 else {
            let code = errno
            putBack()
            throw BackupError.failed("Il backup non si è potuto completare: \(reason(code))")
        }
        _ = sync_volume_np(item.path, SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT)
        for a in aside { removeAside(a.to) }
        return final
    }

    static func children(of item: URL) -> [URL] {
        ((try? children(item.path)) ?? []).filter { !$0.hasPrefix(".") && date(fromName: $0) != nil && entry(item.path + "/" + $0)?.kind == .folder }
            .sorted(by: >).map { item.appendingPathComponent($0, isDirectory: true) }
    }

    /// A stop between the two renames: if the new backup did not get its name, the old one gets it back.
    static func recover(_ item: URL) {
        for name in (try? children(item.path)) ?? [] where name.hasPrefix(asidePrefix) {
            if children(of: item).contains(where: { !isIncomplete($0) }) {
                removeAside(item.path + "/" + name)
            } else {
                rename(item.path + "/" + name, freeName(item, String(name.dropFirst(asidePrefix.count))))
            }
        }
    }

    /// Cloud folders: changes only the files whose content differs. Until the end the folder is called "(incompleto)".
    static func update(_ item: URL, from staging: String, source: String, tree: Tree, done: [String: Entry],
                       problems: inout [String: String], stamp: String) throws -> String {
        let olds = children(of: item)
        let target = freeName(item, stamp + incompleteSuffix)
        func check(_ result: Int32) throws { if result != 0 { throw BackupError.failed("Il backup non si è potuto aggiornare: \(reason(errno))") } }
        if let base = olds.first(where: { !isIncomplete($0) }) ?? olds.first { try check(rename(base.path, target)) } else { try check(mkdir(target, 0o700)) }
        chmod(target, 0o700)

        func troubled(_ rel: String) -> Bool {
            var r = rel
            while !r.isEmpty { if problems[r] != nil { return true }; r = (r as NSString).deletingLastPathComponent }
            return false
        }
        let quiet = Meter(total: 1, files: 0, cancelled: { false }, report: { _ in })
        var old = try scan(target)
        for rel in old.order where old.entries[rel]?.kind == .folder { lchflags(target + "/" + rel, 0); chmod(target + "/" + rel, 0o700) }
        old = try scan(target)
        // What the original no longer has. What could not be read today keeps its last good copy.
        for rel in old.order.reversed() where done[rel]?.kind != old.entries[rel]?.kind && (done[rel] != nil || !troubled(rel)) {
            removeBackedUp(target, rel)
            old.entries[rel] = nil
        }
        for rel in tree.order {
            guard let e = done[rel] else { continue }
            let new = staging + "/" + rel, to = target + "/" + rel
            if e.kind == .folder {
                chmod(new, 0o700)
                if old.entries[rel] == nil { try check(mkdir(to, 0o700)) }
                continue
            }
            if let o = old.entries[rel], !o.dataless, e.kind == .link || o.size == e.size, try same(new, to, e.kind, quiet) { continue }
            lchflags(new, 0)
            lchflags(to, 0)
            try check(rename(new, to))
        }
        for rel in tree.order.reversed() where done[rel]?.kind == .folder { folderDetails(source + "/" + rel, target + "/" + rel) }
        folderDetails(source, target)
        for (rel, e) in done {
            let c = entry(target + "/" + rel)
            if c?.kind != e.kind || (e.kind == .file && c?.size != e.size) { problems[rel] = "manca nella copia" }
        }
        if problems.isEmpty {
            let final = freeName(item, stamp)
            try check(rename(target, final))
            for extra in olds where entry(extra.path) != nil && extra.path != final {
                let to = item.path + "/" + asidePrefix + extra.lastPathComponent
                if rename(extra.path, to) == 0 { removeAside(to) }
            }
            return final
        }
        return target
    }

    public static func isCloud(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true
    }

    /// What a person can choose from inside a folder: folders first, without macOS clutter.
    public static func browse(_ root: URL, _ rel: String) -> [(name: String, isFolder: Bool)] {
        let dir = rel.isEmpty ? root.path : root.path + "/" + rel
        return ((try? children(dir)) ?? []).filter { !isClutter(dir, $0, top: rel.isEmpty) }
            .map { ($0, entry(dir + "/" + $0)?.kind == .folder) }
            .sorted { $0.1 != $1.1 ? $0.1 : $0.0.localizedStandardCompare($1.0) == .orderedAscending }
    }

    // MARK: Checking

    public struct Comparison: Sendable {
        public var files = 0
        /// Not explained by a later change of the original.
        public var differences: [String] = []
        /// The original changed after the backup: expected.
        public var later: [String] = []
    }

    /// When the thing itself last changed, or for a folder when it was put where it is
    /// (a folder's other dates also move when something inside it changes).
    static func changedSince(_ path: String, _ date: Date) -> Bool {
        var s = stat()
        guard lstat(path, &s) == 0 else { return false }
        if s.st_mode & S_IFMT == S_IFDIR {
            let added = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate
            return added.map { $0 >= date } ?? false
        }
        return seconds(s.st_ctimespec) >= date.timeIntervalSince1970
    }

    private static func seconds(_ t: timespec) -> Double { Double(t.tv_sec) + Double(t.tv_nsec) / 1e9 }

    /// Something was added to or taken out of the folder that holds, or held, this path.
    static func removedSince(_ root: String, _ rel: String, _ date: Date) -> Bool {
        var dir = (rel as NSString).deletingLastPathComponent, s = stat()
        while lstat(dir.isEmpty ? root : root + "/" + dir, &s) != 0 || s.st_mode & S_IFMT != S_IFDIR {
            if dir.isEmpty { return false }
            dir = (dir as NSString).deletingLastPathComponent
        }
        return seconds(s.st_mtimespec) >= date.timeIntervalSince1970
    }

    /// Reads original and backup from start to end. Dates and sizes are never taken as proof that two files are equal;
    /// `since` (the backup's `asOf`) only tells a later change of the original from a difference that should not be there.
    public static func compare(source: URL, backup: URL, excluded: Set<String> = [], since: Date? = nil,
                               cancelled: @escaping @Sendable () -> Bool = { false },
                               progress: @escaping @Sendable (BackupProgress) -> Void = { _ in }) throws -> Comparison {
        guard let src = real(source) else { throw BackupError.sourceMissing }
        guard let copy = real(backup) else { throw BackupError.destinationMissing }
        let a = try scan(src, excluded: excluded, cancelled: cancelled), b = try scan(copy, cancelled: cancelled)
        let meter = Meter(total: max(1, a.bytes), files: a.files, cancelled: cancelled, report: progress)
        var result = Comparison()
        var arrived: Set<String> = []       // folders created or moved here after the backup, with all they hold
        func differs(_ rel: String, _ why: String, _ isLater: Bool) {
            if isLater { result.later.append("\(rel): \(why)") } else { result.differences.append("\(rel): \(why)") }
        }
        func changed(_ rel: String) -> Bool { since.map { changedSince(src + "/" + rel, $0) } ?? false }
        // A folder renamed in place keeps its date of arrival. Its old name is left only in the backup, next to it,
        // and must hold everything the folder has today, apart from what came later.
        let goneFolders = Dictionary(grouping: b.order.filter { b.entries[$0]?.kind == .folder && a.entries[$0] == nil }) { ($0 as NSString).deletingLastPathComponent }
        func renamed(_ rel: String) -> Bool {
            var s = stat()
            guard let since, let olds = goneFolders[(rel as NSString).deletingLastPathComponent],
                  lstat(src + "/" + rel, &s) == 0, seconds(s.st_ctimespec) >= since.timeIntervalSince1970 else { return false }
            let names = ((try? children(src + "/" + rel)) ?? []).filter { a.entries[rel + "/" + $0] != nil && !changed(rel + "/" + $0) }
            return olds.contains { old in names.allSatisfy { b.entries[old + "/" + $0] != nil } }
        }
        for rel in a.order {
            let e = a.entries[rel]!
            if e.kind == .special { continue }
            guard let c = b.entries[rel] else {
                let isLater = arrived.contains((rel as NSString).deletingLastPathComponent) || changed(rel) || (e.kind == .folder && renamed(rel))
                if isLater, e.kind == .folder { arrived.insert(rel) }
                differs(rel, "manca nel backup", isLater)
                continue
            }
            if c.kind != e.kind {
                let isLater = changed(rel)
                if isLater, e.kind == .folder { arrived.insert(rel) }
                differs(rel, "è di un altro tipo", isLater)
                continue
            }
            if e.kind == .folder { continue }
            result.files += 1
            meter.files += 1
            if try !same(src + "/" + rel, copy + "/" + rel, e.kind, meter) { differs(rel, "contenuto diverso", changed(rel)) }
        }
        for rel in b.order where a.entries[rel] == nil { differs(rel, "è solo nel backup", since.map { removedSince(src, rel, $0) } ?? false) }
        for (rel, why) in a.problems { result.differences.append("\(rel): \(why)") }
        return result
    }

    public struct Upload: Sendable, Equatable {
        public var done = 0
        public var total = 0
        public var bytes: Int64 = 0
        public var totalBytes: Int64 = 0
        public var errors: [String] = []
        /// Half by number, half by size: neither many small files nor a single big one look stuck for long.
        public var fraction: Double {
            guard total > 0 else { return 0 }
            let count = Double(done) / Double(total)
            return totalBytes == 0 ? count : (count + Double(bytes) / Double(totalBytes)) / 2
        }
        public init() {}
        public var finished: Bool { total > 0 && done == total }
    }

    /// What macOS knows about the upload of every single item: a folder can be "uploaded" while its files are not.
    public static func upload(of backup: URL) throws -> Upload {
        let keys: Set<URLResourceKey> = [.ubiquitousItemIsUploadedKey, .ubiquitousItemIsUploadingKey, .ubiquitousItemUploadingErrorKey]
        var up = Upload()
        func look(_ path: String, _ name: String, _ size: Int64) throws {
            let v = try URL(fileURLWithPath: path).resourceValues(forKeys: keys)
            up.total += 1
            up.totalBytes += size
            if let e = v.ubiquitousItemUploadingError { up.errors.append("\(name): \(e.localizedDescription)") }
            else if v.ubiquitousItemIsUploaded == true, v.ubiquitousItemIsUploading != true { up.done += 1; up.bytes += size }
        }
        guard entry(backup.path)?.kind == .folder else { throw BackupError.destinationMissing }
        let tree = try scan(backup.path)
        try look(backup.path, backup.lastPathComponent, 0)
        for rel in tree.order { try look(backup.path + "/" + rel, rel, tree.entries[rel]!.size) }
        return up
    }

    /// Errors that would repeat for every other file.
    static func stopIfFatal(_ code: Int32, _ dst: String) throws {
        if code == ENOSPC || code == EDQUOT { throw BackupError.diskFull }
        if code == EROFS || code == ENXIO || code == ENODEV || entry(dst) == nil { throw BackupError.destinationMissing }
    }

    // MARK: One file

    final class Meter {
        let total: Int64, totalFiles: Int
        let cancelled: () -> Bool
        let report: (BackupProgress) -> Void
        var files = 0
        private var bytes: Int64 = 0
        private var last = 0.0

        init(total: Int64, files: Int, cancelled: @escaping () -> Bool, report: @escaping (BackupProgress) -> Void) {
            self.total = total; totalFiles = files; self.cancelled = cancelled; self.report = report
        }

        func add(_ n: Int64) {
            bytes += n
            let now = ProcessInfo.processInfo.systemUptime
            guard now - last > 0.08 else { return }
            last = now
            report(BackupProgress(fraction: min(0.99, Double(bytes) / Double(total)), files: min(files, totalFiles), totalFiles: totalFiles))
        }
    }

    final class CopyContext {
        let meter: Meter
        var seen: Int64 = 0
        init(_ m: Meter) { meter = m }
    }

    /// nil when it worked, otherwise the errno.
    static func copy(_ from: String, _ to: String, _ e: Entry, clone: Bool, _ meter: Meter) -> Int32? {
        // A file still in the cloud must be read for real: cloning it would copy the placeholder.
        if clone, !e.dataless, clonefile(from, to, UInt32(CLONE_NOFOLLOW)) == 0 {
            meter.add(e.size)
            return nil
        }
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        let context = CopyContext(meter)
        let callback: copyfile_callback_t = { what, stage, state, _, _, ctx in
            guard let ctx else { return COPYFILE_CONTINUE }
            let c = Unmanaged<CopyContext>.fromOpaque(ctx).takeUnretainedValue()
            if c.meter.cancelled() { return COPYFILE_QUIT }
            if what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS {
                var n: off_t = 0
                if copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &n) == 0 {
                    c.meter.add(n - c.seen)
                    c.seen = n
                }
            }
            return stage == COPYFILE_ERR ? COPYFILE_QUIT : COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(context).toOpaque())
        let flags = COPYFILE_DATA | COPYFILE_STAT | COPYFILE_XATTR | COPYFILE_NOFOLLOW | COPYFILE_EXCL
        let result = copyfile(from, to, state, copyfile_flags_t(flags))
        let code = errno
        withExtendedLifetime(context) {}
        if result != 0 { return code == 0 ? EIO : code }
        meter.add(e.size - context.seen)
        return nil
    }

    static func same(_ a: String, _ b: String, _ kind: Kind, _ meter: Meter) throws -> Bool {
        if kind == .link {
            let x = try? FileManager.default.destinationOfSymbolicLink(atPath: a)
            return x != nil && x == (try? FileManager.default.destinationOfSymbolicLink(atPath: b))
        }
        let f = open(a, O_RDONLY | O_NOFOLLOW | O_CLOEXEC), g = open(b, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        defer { if f >= 0 { close(f) }; if g >= 0 { close(g) } }
        guard f >= 0, g >= 0 else { return false }
        _ = fcntl(g, F_NOCACHE, 1)      // read the copy from the disk, not from memory
        let size = 1 << 20
        let x = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16384)
        let y = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16384)
        defer { x.deallocate(); y.deallocate() }
        func fill(_ fd: Int32, _ p: UnsafeMutableRawPointer) -> Int {
            var got = 0
            while got < size {
                let n = read(fd, p + got, size - got)
                if n < 0 { if errno == EINTR { continue }; return -1 }
                if n == 0 { break }
                got += n
            }
            return got
        }
        while true {
            if meter.cancelled() { throw BackupError.cancelled }
            let n = fill(f, x), m = fill(g, y)
            guard n >= 0, n == m, memcmp(x, y, n) == 0 else { return false }
            meter.add(Int64(n))
            if n < size { return true }
        }
    }

    static func folderDetails(_ from: String, _ to: String) {
        _ = copyfile(from, to, nil, copyfile_flags_t(COPYFILE_STAT | COPYFILE_XATTR | COPYFILE_NOFOLLOW))
        // A locked folder could not be renamed, and would be a nuisance to throw away later.
        var s = stat()
        let locked = UInt32(UF_IMMUTABLE | UF_APPEND)
        if lstat(to, &s) == 0, s.st_flags & locked != 0 { lchflags(to, s.st_flags & ~locked) }
    }

    // MARK: Removing our own unfinished copy

    static func removeInside(_ staging: String, _ rel: String) {
        precondition((staging as NSString).lastPathComponent.hasPrefix(stagingPrefix) && !rel.isEmpty)
        removeTree(staging + "/" + rel)
    }

    static func removeStaging(_ path: String) {
        precondition((path as NSString).lastPathComponent.hasPrefix(stagingPrefix))
        removeTree(path)
    }

    static func removeAside(_ path: String) {
        precondition((path as NSString).lastPathComponent.hasPrefix(asidePrefix))
        removeTree(path)
    }

    static func removeBackedUp(_ backup: String, _ rel: String) {
        precondition(isIncomplete(URL(fileURLWithPath: backup)) && !rel.isEmpty)
        removeTree(backup + "/" + rel)
    }

    /// Never follows links. Unlocks what it meets, since the copy keeps the original's locks.
    private static func removeTree(_ path: String) {
        var s = stat()
        guard lstat(path, &s) == 0 else { return }
        if s.st_flags != 0 { lchflags(path, 0) }
        if s.st_mode & S_IFMT == S_IFDIR {
            chmod(path, 0o700)
            for name in (try? children(path)) ?? [] { removeTree(path + "/" + name) }
            if rmdir(path) != 0 { try? FileManager.default.removeItem(atPath: path) }
        } else {
            unlink(path)
        }
    }
}
