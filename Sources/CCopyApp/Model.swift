import AppKit
import Observation
import CCopyCore
import SwiftUI

struct Item: Codable, Identifiable, Equatable {
    var id = UUID()
    var path: String
    /// Its folder inside the destination; chosen at the first backup there.
    var folder: String?
    var lastDate: Date?
    /// The moment of the original that the last backup holds.
    var lastAsOf: Date?
    var lastProblems: [String]?
    /// Relative paths left out. New files are copied unless they are inside one of these.
    var excluded: [String]?
    /// Only when this folder does not use the common destination.
    var ownDestination: String?
    var ownMount: String?
    /// The last backup while its upload is not confirmed yet.
    var uploading: String?
    var uploaded: Date?
    /// Gather the Git histories of the original before copying. nil: the default.
    var compactGit: Bool?
    var lastNotices: [String]?
    static let compactGitDefault = true
    var compactsGit: Bool { compactGit ?? Self.compactGitDefault }
    var skip: Set<String> { Set(excluded ?? []) }
    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
    var name: String { url.lastPathComponent }
}

struct Saved: Codable {
    var items: [Item] = []
    var destination: String?
    /// Mount point of the destination: an empty folder left in /Volumes is not the disk.
    var mount: String?
}

enum RunState: Equatable {
    case waiting
    case compacting
    case running(fraction: Double, files: Int, total: Int)
    case checking(Double)
    case failed(String)
}

struct Shrunk: Identifiable { let id: UUID; let name: String; let before: Int; let now: Int }

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

@MainActor @Observable
final class Model {
    static let shared = Model()

    private(set) var items: [Item] = []
    private(set) var destination: URL?
    private var mount: String?
    private(set) var states: [UUID: RunState] = [:]
    private(set) var uploads: [UUID: Backup.Upload] = [:]
    private(set) var driveClosed = false
    private(set) var found: [UUID: Bool] = [:]
    private(set) var ready: [UUID: Bool] = [:]
    private(set) var destinationReady = false
    var choosing: Item?
    var shrunk: [Shrunk] = []
    var alert: String?
    var details: Item?

    private var queue: [UUID] = []
    private var current: (id: UUID, flag: Flag)?
    @ObservationIgnored private var onIdle: (() -> Void)?
    @ObservationIgnored private var canSave = true
    @ObservationIgnored private var watches: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var forced: Set<UUID> = []

    var isBusy: Bool { current != nil || !queue.isEmpty }

    // MARK: Saved list

    private static var file: URL {
        let own = ProcessInfo.processInfo.environment["CCOPY_SUPPORT"].map { URL(fileURLWithPath: $0) }
        let dir = own ?? URL.applicationSupportDirectory.appendingPathComponent("CCopy")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("elenco.json")
        // The list made when the app was called Spare. It stays where it is.
        if own == nil, !FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.copyItem(at: URL.applicationSupportDirectory.appendingPathComponent("Spare/elenco.json"), to: file)
        }
        return file
    }

    private init() {
        if let data = try? Data(contentsOf: Self.file) {
            if let saved = try? JSONDecoder().decode(Saved.self, from: data) {
                items = saved.items
                destination = saved.destination.map { URL(fileURLWithPath: $0, isDirectory: true) }
                mount = saved.mount
            } else {
                // Never write over a list that could not be read.
                let aside = Self.file.deletingPathExtension().appendingPathExtension("illeggibile-\(Int(Date().timeIntervalSince1970)).json")
                canSave = (try? FileManager.default.copyItem(at: Self.file, to: aside)) != nil
                alert = "L'elenco salvato non si può leggere: aggiungi di nuovo le cartelle. I backup già fatti non sono stati toccati."
            }
        }
        refresh()
        for i in items { if let path = i.uploading { watch(i.id, URL(fileURLWithPath: path, isDirectory: true)) } }
    }

    private func save() {
        guard canSave else { return }
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        do { try e.encode(Saved(items: items, destination: destination?.path, mount: mount)).write(to: Self.file, options: .atomic) } catch {
            alert = "L'elenco non si può salvare: \(error.localizedDescription)"
        }
    }

    func destination(of item: Item) -> URL? { item.ownDestination.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? destination }

    private static func present(_ url: URL?, _ mount: String?) -> Bool {
        guard let url else { return false }
        return FileManager.default.fileExists(atPath: url.path) && (mount == nil || Backup.mountPoint(url) == mount)
    }

    /// Looks at the destinations again: disks come and go, backups can be thrown away in the Finder.
    func refresh() {
        let common = Self.present(destination, mount)
        if common != destinationReady { destinationReady = common }
        var f: [UUID: Bool] = [:], r: [UUID: Bool] = [:]
        for i in items {
            r[i.id] = i.ownDestination == nil ? common : Self.present(destination(of: i), i.ownMount)
            if r[i.id] == true, let d = destination(of: i), let folder = i.folder { f[i.id] = !Backup.list(destination: d, folder: folder).isEmpty }
        }
        if r != ready { ready = r }
        if f != found { found = f }
    }

    func lastBackup(_ item: Item) -> URL? {
        guard let d = destination(of: item), let f = item.folder else { return nil }
        return Backup.list(destination: d, folder: f).first
    }

    // MARK: Folders

    func add(_ urls: [URL]) {
        var refused = 0
        for u in urls {
            let url = u.resolvingSymlinksInPath().standardizedFileURL
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue, url.path != "/" else { refused += 1; continue }
            if items.contains(where: { $0.path == url.path }) { continue }
            withAnimation(Motion.animated(Motion.enter)) { items.append(Item(path: url.path)) }
        }
        save()
        if refused > 0 { alert = "Si possono aggiungere solo cartelle." }
    }

    func chooseFolders() {
        let p = NSOpenPanel()
        p.canChooseFiles = false
        p.canChooseDirectories = true
        p.allowsMultipleSelection = true
        p.prompt = "Aggiungi"
        p.message = "Scegli le cartelle di cui fare il backup."
        if p.runModal() == .OK { add(p.urls) }
    }

    /// Only the list forgets it: folder and backups stay where they are.
    func remove(_ item: Item) {
        stop(item)
        withAnimation(Motion.animated(Motion.standard)) { items.removeAll { $0.id == item.id } }
        if current?.id != item.id { states[item.id] = nil }
        stopWatching(item.id)
        save()
    }

    private func pickDestination(_ message: String, for list: [Item]) -> URL? {
        let p = NSOpenPanel()
        p.canChooseFiles = false
        p.canChooseDirectories = true
        p.canCreateDirectories = true
        p.prompt = "Usa questa"
        p.message = message
        guard p.runModal() == .OK, let url = p.url?.resolvingSymlinksInPath() else { return nil }
        if let inside = list.first(where: { Backup.overlaps(source: $0.url, destination: url, folder: $0.folder ?? $0.name) }) {
            alert = "Questa destinazione è dentro \"\(inside.name)\", che è una cartella da copiare. Scegline un'altra."
            return nil
        }
        return url
    }

    /// The backups already made stay in the old place.
    private func forget(_ i: Int) {
        stopWatching(items[i].id)
        items[i].folder = nil
        items[i].lastDate = nil
        items[i].lastAsOf = nil
        items[i].lastProblems = nil
        items[i].lastNotices = nil
        items[i].uploading = nil
        items[i].uploaded = nil
        states[items[i].id] = nil
    }

    @discardableResult
    func chooseDestination() -> Bool {
        guard !isBusy else { return false }
        let users = items.filter { $0.ownDestination == nil }
        guard let url = pickDestination("Scegli dove tenere i backup: un altro disco, o una cartella di Google Drive.", for: users) else { return false }
        if url.path != destination?.path { for i in items.indices where items[i].ownDestination == nil { forget(i) } }
        destination = url
        mount = Backup.mountPoint(url)
        save()
        refresh()
        return true
    }

    func chooseOwnDestination(_ item: Item) {
        guard !isBusy, let url = pickDestination("Scegli dove tenere i backup di \"\(item.name)\".", for: [item]),
              let i = items.firstIndex(where: { $0.id == item.id }), url.path != items[i].ownDestination else { return }
        forget(i)
        items[i].ownDestination = url.path
        items[i].ownMount = Backup.mountPoint(url)
        save()
        refresh()
    }

    func useCommonDestination(_ item: Item) {
        guard !isBusy, let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        forget(i)
        items[i].ownDestination = nil
        items[i].ownMount = nil
        save()
        refresh()
    }

    func setChoice(_ item: Item, excluded paths: Set<String>, compactGit: Bool) {
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[i].excluded = paths.isEmpty ? nil : paths.sorted()
        if compactGit != items[i].compactsGit { items[i].compactGit = compactGit }
        save()
    }

    // MARK: Backup

    func backUp(_ list: [Item]) {
        guard !list.isEmpty else { return }
        if destination == nil, list.contains(where: { $0.ownDestination == nil }), !chooseDestination() { return }
        refresh()
        for i in list where current?.id != i.id && !queue.contains(i.id) {
            queue.append(i.id)
            states[i.id] = .waiting
        }
        next()
    }

    func replaceAnyway(_ s: Shrunk) {
        forced.insert(s.id)
        backUp(items.filter { $0.id == s.id })
    }

    func stop(_ item: Item) {
        if current?.id == item.id { current?.flag.set() }
        if queue.contains(item.id) {
            queue.removeAll { $0 == item.id }
            states[item.id] = nil
        }
    }

    func stopAll(then done: @escaping () -> Void) {
        for id in queue { states[id] = nil }
        queue = []
        guard let current else { return done() }
        onIdle = done
        current.flag.set()
    }

    private func next() {
        guard current == nil else { return }
        guard !queue.isEmpty else {
            let done = onIdle
            onIdle = nil
            done?()
            return
        }
        let id = queue.removeFirst()
        guard let index = items.firstIndex(where: { $0.id == id }), let destination = destination(of: items[index]) else { states[id] = nil; return next() }
        refresh()
        guard ready[id] == true else {
            states[id] = .failed(BackupError.destinationMissing.localizedDescription)
            return next()
        }
        let taken = Set(items.filter { $0.id != id && self.destination(of: $0)?.path == destination.path }.compactMap(\.folder))
        let folder = items[index].folder ?? Backup.folderName(for: items[index].url, destination: destination, taken: taken)
        items[index].folder = folder
        save()
        let source = items[index].url, excluded = items[index].skip, force = forced.remove(id) != nil, compactGit = items[index].compactsGit, flag = Flag()
        stopWatching(id)
        current = (id, flag)
        states[id] = .running(fraction: 0, files: 0, total: 0)

        Task.detached(priority: .userInitiated) {
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Backup")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            let result = Result {
                try Backup.run(source: source, destination: destination, folder: folder, excluded: excluded, force: force, compactGit: compactGit, cancelled: { flag.isSet }, progress: { p in
                    Task { @MainActor in
                        let m = Model.shared
                        guard m.current?.id == id else { return }
                        if p.compacting { m.states[id] = .compacting; return }
                        if case .running(let old, _, _) = m.states[id], p.fraction < old { return }
                        m.states[id] = .running(fraction: p.fraction, files: p.files, total: p.totalFiles)
                    }
                })
            }
            await Model.shared.finished(id, result)
        }
    }

    private func finished(_ id: UUID, _ result: Result<BackupReport, Error>) {
        current = nil
        withAnimation(Motion.animated(Motion.standard)) {
            switch result {
            case .success(let report):
                states[id] = nil
                if let i = items.firstIndex(where: { $0.id == id }) {
                    items[i].lastDate = Date()
                    items[i].lastAsOf = report.asOf
                    items[i].lastProblems = report.complete ? nil : report.problems
                    items[i].lastNotices = report.notices.isEmpty ? nil : report.notices
                    items[i].uploaded = nil
                    items[i].uploading = Backup.isCloud(report.url) ? report.url.path : nil
                    save()
                    if items[i].uploading != nil { watch(id, report.url) }
                }
            case .failure(BackupError.cancelled): states[id] = nil
            case .failure(BackupError.shrunk(let before, let now)):
                states[id] = nil
                if let i = items.first(where: { $0.id == id }) { shrunk.append(Shrunk(id: id, name: i.name, before: before, now: now)) }
            case .failure(let e): states[id] = items.contains { $0.id == id } ? .failed(e.localizedDescription) : nil
            }
            refresh()
        }
        next()
    }

    // MARK: Upload

    private func stopWatching(_ id: UUID) {
        watches.removeValue(forKey: id)?.cancel()
        uploads[id] = nil
    }

    /// Right after a change macOS can still say "uploaded" about the previous version, so the first look waits
    /// and the answer must be the same twice.
    private func watch(_ id: UUID, _ url: URL) {
        stopWatching(id)
        watches[id] = Task { [weak self] in
            var clean = 0
            self?.uploads[id] = Backup.Upload()
            while true {
                try? await Task.sleep(for: .seconds(4))
                if Task.isCancelled { return }
                let up = await Task.detached(priority: .utility) { try? Backup.upload(of: url) }.value
                guard let self, !Task.isCancelled else { return }
                driveClosed = url.path.contains("/GoogleDrive-") && NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.drivefs").isEmpty
                guard let up else {     // moved or thrown away
                    if FileManager.default.fileExists(atPath: url.path) { continue }
                    uploads[id] = nil
                    if let i = items.firstIndex(where: { $0.id == id }) { items[i].uploading = nil; save() }
                    return
                }
                clean = up.finished && !driveClosed ? clean + 1 : 0
                if uploads[id] != up { uploads[id] = up }
                if clean == 2 {
                    uploads[id] = nil
                    if let i = items.firstIndex(where: { $0.id == id }) {
                        items[i].uploading = nil
                        items[i].uploaded = Date()
                        save()
                    }
                    return
                }
            }
        }
    }

    // MARK: Check

    func check(_ item: Item) {
        guard !isBusy, let backup = lastBackup(item) else { return }
        let flag = Flag(), id = item.id, source = item.url, excluded = item.skip, since = item.lastAsOf ?? item.lastDate
        current = (id, flag)
        states[id] = .checking(0)
        Task.detached(priority: .userInitiated) {
            let result = Result {
                try Backup.compare(source: source, backup: backup, excluded: excluded, since: since, cancelled: { flag.isSet }, progress: { p in
                    Task { @MainActor in
                        let m = Model.shared
                        if m.current?.id == id, case .checking = m.states[id] { m.states[id] = .checking(p.fraction) }
                    }
                })
            }
            await Model.shared.checked(id, item.name, result)
        }
    }

    private func checked(_ id: UUID, _ name: String, _ result: Result<Backup.Comparison, Error>) {
        current = nil
        states[id] = nil
        switch result {
        case .success(let c) where c.differences.isEmpty && c.later.isEmpty:
            alert = "Il backup di \"\(name)\" è identico all'originale. File letti e confrontati per intero: \(c.files)."
        case .success(let c):
            alert = Self.outcome(name, c)
        case .failure(BackupError.cancelled): break
        case .failure(let e): alert = e.localizedDescription
        }
        next()
    }

    private static func outcome(_ name: String, _ c: Backup.Comparison) -> String {
        /// The person's own files first, Git's internal ones after.
        func some(_ all: [String]) -> String {
            let git = { (s: String) in s.hasPrefix(".git/") || s.contains("/.git/") }
            return (all.filter { !git($0) } + all.filter(git)).prefix(8).joined(separator: "\n") + (all.count > 8 ? "\n…e altre \(all.count - 8)" : "")
        }
        let update = "\n\nPremi \"Copia ora\" per aggiornarlo."
        if c.differences.isEmpty {
            return "Il backup di \"\(name)\" è a posto. L'originale è cambiato dopo il backup:\n\n" + some(c.later) + "\n\nTutto il resto è identico." + update
        }
        return "Attenzione: il backup di \"\(name)\" ha differenze che non risultano da modifiche successive:\n\n" + some(c.differences)
            + (c.later.isEmpty ? "" : "\n\nAltre differenze dovute a modifiche fatte dopo il backup: \(c.later.count).") + update
    }

    // MARK: Finder

    func showBackup(_ item: Item) { if let last = lastBackup(item) { NSWorkspace.shared.activateFileViewerSelecting([last]) } }

    func showOriginal(_ item: Item) { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
}
