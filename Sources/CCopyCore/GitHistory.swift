import Darwin
import Foundation

/// Gathers the loose objects of a Git history into one file, so a backup has a few files instead of thousands.
///
/// This is the only code that changes the original folder, and only inside Git's own `objects` folder:
/// - `git repack` (without -a, -A or --cruft) writes a new pack and leaves the old ones alone;
/// - `git verify-pack` reads the new pack back;
/// - `git prune-packed` removes only loose objects that are also in a pack. What no branch reaches is never packed, so it stays.
public enum GitHistory {
    /// Below this many loose objects nothing is done.
    public static let threshold = 300

    struct Outcome { var changed = false; var notices: [String] = [] }

    // MARK: Finding

    /// Git folders in the tree, as relative paths ("" is the root). Found by what is inside them, so submodules
    /// (".git/modules/x"), nested and bare repositories count too. A ".git" file only points to one of these:
    /// when that is outside the backed up folder it is not copied, so it is not touched either.
    static func repositories(_ tree: Backup.Tree) -> [String] {
        tree.order.compactMap { rel in
            guard (rel as NSString).lastPathComponent == "objects", tree.entries[rel]?.kind == .folder else { return nil }
            let dir = (rel as NSString).deletingLastPathComponent
            func kind(_ name: String) -> Backup.Kind? { tree.entries[dir.isEmpty ? name : dir + "/" + name]?.kind }
            return kind("HEAD") == .file && kind("refs") == .folder ? dir : nil
        }
    }

    /// The repository folder (with a final "/") when the path is a loose object: objects/ab/cdef…
    static func looseOwner(_ rel: String) -> String? {
        let p = rel.split(separator: "/", omittingEmptySubsequences: false)
        guard p.count >= 3, p[p.count - 3] == "objects", p[p.count - 2].count == 2, p[p.count - 1].count >= 38,
              (p[p.count - 2] + p[p.count - 1]).allSatisfy({ $0.isHexDigit }) else { return nil }
        return p.dropLast(3).map { $0 + "/" }.joined()
    }

    static func looseCounts(_ tree: Backup.Tree) -> [String: Int] {
        var counts: [String: Int] = [:]
        for (rel, e) in tree.entries where e.kind == .file { if let owner = looseOwner(rel) { counts[owner, default: 0] += 1 } }
        return counts
    }

    /// File counts that can be compared after a compaction: loose objects are left out where the history has a pack today.
    /// Without any pack they count, so a history that vanished is still noticed.
    static func comparableFiles(now: Backup.Tree, before: Backup.Tree) -> (now: Int, before: Int) {
        var packed: Set<String> = []
        for (rel, e) in now.entries where e.kind == .file && rel.hasSuffix(".pack") {
            let dir = (rel as NSString).deletingLastPathComponent
            if dir == "objects/pack" { packed.insert("") } else if dir.hasSuffix("/objects/pack") { packed.insert(String(dir.dropLast("objects/pack".count))) }
        }
        func count(_ t: Backup.Tree) -> Int { t.files - looseCounts(t).reduce(0) { $0 + (packed.contains($1.key) ? $1.value : 0) } }
        return (count(now), count(before))
    }

    // MARK: When to leave it alone

    /// Git is working here, or stopped halfway through something.
    static func isBusy(_ gitDir: String) -> Bool {
        let marks: Set<String> = ["gc.pid", "rebase-merge", "rebase-apply", "sequencer", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG"]
        func names(_ dir: String) -> [String] { (try? Backup.children(dir)) ?? [] }
        func marked(_ dir: String) -> Bool { names(dir).contains { marks.contains($0) || $0.hasSuffix(".lock") } }
        func locked(_ dir: String) -> Bool {
            names(dir).contains { $0.hasSuffix(".lock") || (Backup.entry(dir + "/" + $0)?.kind == .folder && locked(dir + "/" + $0)) }
        }
        return marked(gitDir) || locked(gitDir + "/refs") || names(gitDir + "/objects").contains { $0.hasSuffix(".lock") }
            || names(gitDir + "/worktrees").contains { marked(gitDir + "/worktrees/" + $0) }
    }

    /// Histories that share objects with another one, or ask that nothing is ever removed.
    static func isSpecial(_ gitDir: String) -> Bool {
        if Backup.entry(gitDir + "/objects/info/alternates") != nil { return true }
        guard let config = try? Data(contentsOf: URL(fileURLWithPath: gitDir + "/config")) else { return false }
        return String(decoding: config, as: UTF8.self).lowercased().contains("preciousobjects")
    }

    // MARK: Compacting

    static func compact(_ root: String, tree: Backup.Tree, excluded: Set<String>, git: String?, cancelled: () -> Bool,
                        started: () -> Void = {}) throws -> Outcome {
        var out = Outcome()
        let loose = looseCounts(tree)
        for rel in repositories(tree) {
            let prefix = rel.isEmpty ? "" : rel + "/"
            guard (loose[prefix] ?? 0) >= threshold, !excluded.contains(where: { $0.hasPrefix(prefix) }) else { continue }
            if cancelled() { throw BackupError.cancelled }
            let dir = rel.isEmpty ? root : root + "/" + rel
            let owner = rel == ".git" || rel.isEmpty ? (root as NSString).lastPathComponent : rel.hasSuffix("/.git") ? String(rel.dropLast(5)) : rel
            if isSpecial(dir) { continue }
            if isBusy(dir) { out.notices.append("\(owner): Git ha un'operazione in corso"); continue }
            guard let git else { out.notices.append("\(owner): Git non è installato su questo Mac"); continue }
            started()
            func packs() -> Set<String> { Set(((try? Backup.children(dir + "/objects/pack")) ?? []).filter { $0.hasSuffix(".idx") }) }
            let old = packs()
            do {
                try run(git, dir, ["repack", "-n", "-q"], cancelled)
                var check = packs().subtracting(old)
                if check.isEmpty {
                    // Nothing new to pack. Copies can be left from a time that stopped before removing them.
                    if try run(git, dir, ["prune-packed", "-n"], cancelled).isEmpty { continue }
                    check = old
                }
                out.changed = true
                try run(git, dir, ["verify-pack"] + check.sorted().map { dir + "/objects/pack/" + $0 }, cancelled)
                try run(git, dir, ["prune-packed", "-q"], cancelled)
            } catch BackupError.cancelled { throw BackupError.cancelled } catch {
                out.changed = true
                out.notices.append("\(owner): \(error.localizedDescription)")
            }
        }
        return out
    }

    /// Never /usr/bin/git: without the developer tools it only opens an installation window.
    public static func find() -> String? {
        ["/Library/Developer/CommandLineTools/usr/bin/git", "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
         "/opt/homebrew/bin/git", "/usr/local/bin/git", "/opt/local/bin/git"].first { access($0, X_OK) == 0 }
    }

    @discardableResult
    static func run(_ git: String, _ gitDir: String, _ arguments: [String], _ cancelled: () -> Bool, timeout: TimeInterval = 900) throws -> String {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: git)
        // No network, no personal settings, little memory.
        p.arguments = ["--git-dir=" + gitDir, "-c", "protocol.allow=never", "-c", "pack.windowMemory=100m"] + arguments
        p.currentDirectoryURL = URL(fileURLWithPath: gitDir)
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "LC_ALL": "C", "GIT_TERMINAL_PROMPT": "0",
                         "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = pipe
        p.standardError = pipe
        let ended = DispatchSemaphore(value: 0), read = DispatchSemaphore(value: 0), text = Output()
        p.terminationHandler = { _ in ended.signal() }
        do { try p.run() } catch { throw BackupError.failed("Git non si avvia (\(Backup.reason(error)))") }
        DispatchQueue.global().async {
            text.data = pipe.fileHandleForReading.readDataToEndOfFile()
            read.signal()
        }
        let limit = ProcessInfo.processInfo.systemUptime + timeout
        while ended.wait(timeout: .now() + 0.1) == .timedOut {
            let stop = cancelled()
            guard stop || ProcessInfo.processInfo.systemUptime > limit else { continue }
            // The process and the helpers it started, when they have a group of their own.
            let pid = p.processIdentifier
            if getpgid(pid) == pid { kill(-pid, SIGTERM) } else { p.terminate() }
            if ended.wait(timeout: .now() + 5) == .timedOut { kill(pid, SIGKILL); ended.wait() }
            throw stop ? BackupError.cancelled : BackupError.failed("Git non ha finito in tempo")
        }
        guard read.wait(timeout: .now() + 10) == .success else { throw BackupError.failed("Git non risponde") }
        let said = String(decoding: text.data, as: UTF8.self)
        guard p.terminationStatus != 0 || p.terminationReason != .exit else { return said }
        let why = said.split(separator: "\n").first.map { String($0.prefix(160)) }
        throw BackupError.failed("Git ha dato un errore" + (why.map { " (\($0))" } ?? ""))
    }

    private final class Output: @unchecked Sendable { var data = Data() }
}
