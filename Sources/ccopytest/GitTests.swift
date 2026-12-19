// Compaction of Git histories, on repositories made here.
import Darwin
import Foundation
@testable import CCopyCore

func gitTests() throws {
    print("# Cronologie Git")
    guard let git = GitHistory.find() else { return ok("Git installato", false) }
    let root = base.appendingPathComponent("git"), n = GitHistory.threshold
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let g = "export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=p GIT_AUTHOR_EMAIL=p@p GIT_COMMITTER_NAME=p GIT_COMMITTER_EMAIL=p@p; git() { '\(git)' -c init.defaultBranch=main -c gc.auto=0 -c protocol.file.allow=always \"$@\"; }; set -e; "
    @discardableResult func at(_ u: URL, _ c: String) -> String {
        let r = sh(g + "cd '\(u.path)'; " + c)
        if r.0 != 0 { ok("preparazione: \(c.prefix(60))", false, r.1) }
        return r.1
    }
    /// Many loose objects: one blob per file, in one commit.
    func fill(_ u: URL, _ tag: String, _ count: Int = GitHistory.threshold + 20) {
        at(u, "mkdir -p note; for i in $(seq \(count)); do echo \(tag) $i > note/\(tag)$i.md; done; git add -A; git commit -qm \(tag)")
    }
    func make(_ name: String) throws -> URL {
        let u = root.appendingPathComponent(name)
        try fm.createDirectory(at: u, withIntermediateDirectories: true)
        at(u, "git init -q")
        fill(u, "a")
        return u
    }
    func tree(_ u: URL) -> Backup.Tree { try! Backup.scan(u.path) }
    func loose(_ u: URL, _ dir: String = ".git/") -> Int { GitHistory.looseCounts(tree(u))[dir] ?? 0 }
    func objects(_ u: URL) -> String { at(u, "git cat-file --batch-all-objects --batch-check | sort") }
    func state(_ u: URL) -> String { at(u, "git for-each-ref; git stash list; git reflog --all; git status --porcelain; git log --all --format=%H%B") }
    func clean(_ u: URL) -> Bool { sh(g + "cd '\(u.path)'; git fsck --full --strict").0 == 0 }
    /// Everything but Git's objects.
    func rest(_ u: URL) -> String { sh("cd '\(u.path)' && find . -type f ! -path '*/objects/*' -exec shasum {} + | sort").1 }
    func back(_ u: URL, _ folder: String, _ t: TimeInterval = 0, excluded: Set<String> = [], git: String? = GitHistory.find(), force: Bool = false, inPlace: Bool = false,
              cancelled: @escaping @Sendable () -> Bool = { false }) throws -> BackupReport {
        try Backup.run(source: u, destination: dst, folder: folder, excluded: excluded, force: force, date: Date(timeIntervalSince1970: 1_790_000_000 + t), inPlace: inPlace,
                       compactGit: true, git: git, cancelled: cancelled, progress: { _ in }, afterPass: { _ in })
    }

    // Everything a history can hold, part of it already in a pack.
    let v = try make("Vault è mio")
    at(v, """
        git branch ramo; git tag leggero; git tag -a pesante -m t
        git checkout -q --orphan perso; git commit -qm 'non raggiungibile in un pacchetto'; LOST=$(git rev-parse HEAD); git checkout -qf main; git branch -D perso
        git repack -adq; git reflog expire --expire=now --all
        echo sciolto | git hash-object -w --stdin; echo $LOST > .git/perso-prova
        """)
    fill(v, "b")
    at(v, "git commit -q --allow-empty -m buttato; git reset -q --hard HEAD~1; echo m >> note/a1.md; git stash -q; echo pronto > in-indice; git add in-indice; echo fuori > non-tracciato")
    let all = objects(v), was = state(v), others = rest(v), files = tree(v).files, oldPacks = Set(try Backup.children(v.path + "/.git/objects/pack"))
    let lost = text(v, ".git/perso-prova")!.trimmingCharacters(in: .whitespacesAndNewlines)
    let plain = try go(v, folder: "G0")
    ok("se disattivata l'originale non cambia", plain.complete && tree(v).files == files && loose(v) >= n)
    let first = try back(v, "G0", 10)
    ok("i file calano", first.complete && first.notices.isEmpty && tree(v).files < files - n && first.files == tree(v).files, "\(files) -> \(tree(v).files) \(first.notices)")
    ok("restano tutti gli oggetti, anche non raggiungibili", objects(v) == all && all.contains(lost))
    ok("restano commit, rami, tag, stash, reflog e indice", state(v) == was)
    ok("fuori da objects non cambia nulla", rest(v) == others)
    ok("i vecchi pacchetti restano", oldPacks.isSubset(of: Set(try Backup.children(v.path + "/.git/objects/pack"))))
    ok("git fsck pulito, originale e copia", clean(v) && clean(first.url))
    ok("la copia ha tutti gli oggetti ed è identica", try objects(first.url) == all && Backup.compare(source: v, backup: first.url).differences.isEmpty)
    let again = tree(v)
    let second = try back(v, "G0", 20)
    ok("la seconda volta non cambia nulla", second.complete && tree(v).entries == again.entries)
    ok("compattare non sembra una cartella svuotata", error { try go(v, folder: "G0", at: 30) } == nil)
    fill(v, "c")
    let all3 = objects(v)
    ok("nuove note: si compatta di nuovo senza perdere nulla", try back(v, "G0", 40).complete && loose(v) < n && objects(v) == all3 && clean(v))

    // The first compaction went through but that backup did not: the old copy still has the loose files.
    let w = try make("Interrotto")
    _ = try go(w, folder: "G1")
    at(w, "git repack -dq")
    ok("compattata dopo l'ultimo backup: nessun falso allarme", error { try go(w, folder: "G1", at: 10) } == nil)
    sh("rm -rf '\(w.path)/note'")
    if case .shrunk? = error({ try back(w, "G1", 20) }) { ok("note sparite: avvisa ancora", true) } else { ok("note sparite: avvisa ancora", false) }
    let x = try make("Svuotato")
    _ = try go(x, folder: "G2")
    sh("rm -rf '\(x.path)'/.git/objects/??; rm -rf '\(x.path)'/note/a1*")
    if case .shrunk? = error({ try back(x, "G2", 10) }) { ok("cronologia sparita: avvisa ancora", true) } else { ok("cronologia sparita: avvisa ancora", false) }
    _ = try back(try make("Drive"), "G3", inPlace: false)
    let cloud = root.appendingPathComponent("Drive")
    fill(cloud, "z")
    ok("aggiornamento sul posto dopo la compattazione", try { let r = try back(cloud, "G3", 10, inPlace: true); return try r.complete && clean(r.url) && Backup.compare(source: cloud, backup: r.url).differences.isEmpty }())

    // As in the real vault: an old copy full of loose objects already in the cloud, the repository one level down.
    let vault = root.appendingPathComponent("Vault"); _ = try make("Vault/Sotto")
    let old = try go(vault, folder: "G17", inPlace: true), oldFiles = tree(old.url).files
    let new = try back(vault, "G17", 10, inPlace: true)
    ok("vecchia copia nel cloud: si aggiorna con molti file in meno", try new.complete && new.notices.isEmpty && tree(new.url).files < oldFiles - n
       && clean(new.url.appendingPathComponent("Sotto")) && Backup.compare(source: vault, backup: new.url).differences.isEmpty, "\(oldFiles) -> \(tree(new.url).files)")

    // Left alone.
    let b = try make("Occupato")
    for mark in ["index.lock", "HEAD.lock", "refs/heads/main.lock", "gc.pid", "MERGE_HEAD", "CHERRY_PICK_HEAD", "rebase-merge/", "rebase-apply/", "worktrees/x/index.lock"] {
        let path = b.path + "/.git/" + mark
        sh("mkdir -p \"$(dirname '\(path)')\"; " + (mark.hasSuffix("/") ? "mkdir '\(path)'" : "touch '\(path)'"))
        let print = fingerprint(b), r = try back(b, "G4", force: true)
        ok("occupato (\(mark)): saltato e copiato", r.complete && r.notices.count == 1 && fingerprint(b) == print, "\(r.notices) \(r.problems)")
        sh("rm -rf '\(path)' '\(b.path)/.git/worktrees'")
    }
    let quiet = fingerprint(b)
    ok(".git escluso: intatto", try { let r = try back(b, "G5", excluded: [".git"]); return r.complete && r.notices.isEmpty && fingerprint(b) == quiet }())
    ok(".git escluso in parte: intatto", try back(b, "G6", excluded: [".git/logs"]).complete && fingerprint(b) == quiet)
    ok("Git mancante: avviso e backup completo", try { let r = try back(b, "G7", git: nil); return r.complete && r.notices.count == 1 && fingerprint(b) == quiet }())
    ok("Git che dà errore: avviso e backup completo", try { let r = try back(b, "G8", git: "/usr/bin/false"); return r.complete && r.notices.count == 1 && fingerprint(b) == quiet }())
    ok("Git che non parte: avviso e backup completo", try { let r = try back(b, "G9", git: "/non/esiste"); return r.complete && r.notices.count == 1 && fingerprint(b) == quiet }())
    // A new pack that does not pass the check: the loose objects must stay.
    let fake = root.appendingPathComponent("finto-git")
    try Data("#!/bin/sh\nfor a in \"$@\"; do [ \"$a\" = verify-pack ] && { echo rovinato >&2; exit 1; }; done\nexec '\(git)' \"$@\"\n".utf8).write(to: fake); chmod(fake.path, 0o755)
    let many = loose(b)
    ok("pacchetto non valido: gli oggetti sciolti restano", try { let r = try back(b, "G10", git: fake.path); return r.complete && r.notices.first?.contains("rovinato") == true && loose(b) == many && clean(b) }())
    let bAll = objects(b)
    ok("doppioni rimasti da una volta interrotta: tolti dopo", try { let r = try back(b, "G10", 10); return r.complete && r.notices.isEmpty && loose(b) < n && objects(b) == bAll && clean(b) }())
    let damaged = try make("Rovinato")
    sh("f=$(ls '\(damaged.path)'/.git/objects/??/* | head -1); chmod 644 \"$f\"; echo guasto > \"$f\"")
    let hurt = loose(damaged)
    ok("cronologia già rovinata: avviso, nulla tolto, backup completo", try { let r = try back(damaged, "G11"); return r.complete && r.notices.count == 1 && loose(damaged) == hurt }())
    let few = root.appendingPathComponent("Pochi"); try fm.createDirectory(at: few, withIntermediateDirectories: true)
    at(few, "git init -q"); fill(few, "a", 20)
    let fewPrint = fingerprint(few)
    ok("pochi oggetti: intatto", try back(few, "G12").notices.isEmpty && fingerprint(few) == fewPrint)
    let shared = root.appendingPathComponent("Condiviso")
    at(root, "git clone -q --shared Occupato Condiviso"); fill(shared, "s")
    let sharedLoose = loose(shared)
    ok("oggetti condivisi con un altro repository: intatto", try back(shared, "G13").complete && loose(shared) == sharedLoose)

    // Submodules, nested repositories, worktrees.
    let outer = root.appendingPathComponent("Esterno"); try fm.createDirectory(at: outer, withIntermediateDirectories: true)
    at(outer, "git init -q; git submodule --quiet add ../Interrotto sotto; git commit -qm s; git init -q dentro/nido")
    fill(outer.appendingPathComponent("sotto"), "m"); fill(outer.appendingPathComponent("dentro/nido"), "n")
    at(outer, "git worktree add -q ../Ramo -b ramo"); fill(root.appendingPathComponent("Ramo"), "w")
    let sub = objects(outer.appendingPathComponent("sotto")), nest = objects(outer.appendingPathComponent("dentro/nido")), out = objects(outer)
    let ramo = try back(root.appendingPathComponent("Ramo"), "G14")
    ok(".git che è un file verso l'esterno: intatto", ramo.complete && ramo.notices.isEmpty && loose(outer) >= n)
    let r = try back(outer, "G15")
    ok("sottomodulo, repository annidato e principale compattati", r.complete && r.notices.isEmpty && loose(outer) < n && loose(outer, ".git/modules/sotto/") < n && loose(outer, "dentro/nido/.git/") < n, "\(GitHistory.looseCounts(tree(outer))) \(r.notices)")
    ok("nessun oggetto perso", objects(outer.appendingPathComponent("sotto")) == sub && objects(outer.appendingPathComponent("dentro/nido")) == nest && objects(outer) == out
       && clean(outer) && clean(outer.appendingPathComponent("sotto")) && clean(outer.appendingPathComponent("dentro/nido")) && clean(root.appendingPathComponent("Ramo")))

    // Stop while Git is working.
    let s = try make("Fermato"), slow = root.appendingPathComponent("git-lento")
    try Data("#!/bin/sh\necho $$ > '\(root.path)/pid'\nsleep 30 &\necho $! > '\(root.path)/figlio'\nwait\n".utf8).write(to: slow); chmod(slow.path, 0o755)
    let sPrint = fingerprint(s), begun = Date(), mark = root.path + "/figlio"
    ok("fermare durante la compattazione", error { try back(s, "G16", git: slow.path, cancelled: { access(mark, F_OK) == 0 }) } == .cancelled && Date().timeIntervalSince(begun) < 10 && fingerprint(s) == sPrint)
    usleep(300_000)
    let child = Int32(text(root, "figlio")!.trimmingCharacters(in: .whitespacesAndNewlines))!, parent = Int32(text(root, "pid")!.trimmingCharacters(in: .whitespacesAndNewlines))!
    ok("nessun processo Git resta attivo", kill(child, 0) != 0 && kill(parent, 0) != 0)
}
