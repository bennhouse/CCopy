// Engine tests on throwaway folders: swift run -c release ccopytest [destination]
// With a destination (for example a FAT32 disk image) the copies are written there.
import Darwin
import Foundation
@testable import CCopyCore

let fm = FileManager.default
let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ccopy-test-\(UUID().uuidString)")
try fm.createDirectory(at: base, withIntermediateDirectories: true)
let src = base.appendingPathComponent("Vault è mio")
let dst = CommandLine.arguments.count > 1
    ? URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("prova-\(UUID().uuidString.prefix(6))")
    : base.appendingPathComponent("dest")
let native = CommandLine.arguments.count <= 1
try fm.createDirectory(at: dst, withIntermediateDirectories: true)

var failed = 0, passed = 0
func ok(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
    if condition { passed += 1; print("ok   \(name)") } else { failed += 1; print("FALLITO \(name) \(detail())") }
}
func write(_ rel: String, _ text: String) {
    let u = src.appendingPathComponent(rel)
    try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! Data(text.utf8).write(to: u)
}
@discardableResult func sh(_ c: String) -> (Int32, String) {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", c]
    p.standardOutput = pipe; p.standardError = pipe
    try! p.run()
    let d = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: d, as: UTF8.self))
}
/// Every path with type, mode, size, change times, checksum and extended attributes.
func fingerprint(_ u: URL) -> String {
    sh("cd '\(u.path)' && find . -exec stat -f '%N %p %z %Fm %Fc %i %Sf' {} + | sort && find . -type f -perm -400 -exec shasum -a 256 {} + | sort && find . ! -type p ! -type l -exec xattr -l {} + | sort").1
}
func go(_ s: URL = src, _ d: URL = dst, folder: String = "V", excluded: Set<String> = [], force: Bool = false, inPlace: Bool = false, at t: TimeInterval = 0, cancelled: @escaping @Sendable () -> Bool = { false },
        afterPass: (Int) -> Void = { _ in }) throws -> BackupReport {
    try Backup.run(source: s, destination: d, folder: folder, excluded: excluded, force: force, date: Date(timeIntervalSince1970: 1_790_000_000 + t), inPlace: inPlace,
                   cancelled: cancelled, progress: { _ in }, afterPass: afterPass)
}
func error(_ f: () throws -> Any) -> BackupError? { do { _ = try f(); return nil } catch { return error as? BackupError } }
func leftovers() -> [String] {
    ((try? fm.contentsOfDirectory(atPath: Backup.itemFolder(destination: dst, folder: "V").path)) ?? []).filter { $0.hasPrefix(".in-corso-") }
}

write("Nota.md", "ciao"); write("Cartella/Nota è lunga 🎸.md", "uno"); write(".obsidian/app.json", "{}")
write("vuoto.txt", ""); write(".git/HEAD", "ref")
try fm.createDirectory(at: src.appendingPathComponent("Cartella vuota"), withIntermediateDirectories: true)
var big = Data(count: 30_000_000); big.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
try big.write(to: src.appendingPathComponent("grande.bin"))
symlink("Nota.md", src.appendingPathComponent("link").path)
symlink("/non/esiste", src.appendingPathComponent("link rotto").path)
sh("cd '\(src.path)' && xattr -w prova valore Nota.md && chmod 755 Nota.md && touch -t 202001020304 'Cartella/Nota è lunga 🎸.md' && touch -t 201901020304 Cartella && mkfifo tubo && mkdir protetta && echo x > protetta/f && chmod 555 protetta && echo y > bloccato && chflags uchg bloccato")

write(".DS_Store", "finder"); write("Cartella/.DS_Store", "finder"); write("._mia nota", "scritta a mano"); write("font", "dati")
try Data([0, 5, 22, 7, 0, 2, 0, 0]).write(to: src.appendingPathComponent("Cartella/._Nota è lunga 🎸.md"))
sh("cd '\(src.path)' && yes risorse | head -c 3000 > font/..namedfork/rsrc")

print("# Copia")
let before = fingerprint(src)
let r1 = try go()
ok("copia completa", r1.complete, r1.problems.joined(separator: "; "))
ok("originale identico: contenuto, date, permessi, inode", fingerprint(src) == before)
let diff = sh("diff -r --no-dereference '\(src.path)' '\(r1.url.path)' 2>&1 | grep -v tubo | grep -vE ': (\\._|\\.DS_Store)'; true").1
let diffOK = diff.isEmpty || diff.contains("unrecognized option")
ok("stesso contenuto secondo diff", diffOK && sh("cd '\(src.path)' && find . -type f ! -name '._*' ! -name .DS_Store -exec shasum {} + | sort").1 == sh("cd '\(r1.url.path)' && find . -type f ! -name '._*' -exec shasum {} + | sort").1, diff)
ok("cartella vuota copiata", fm.fileExists(atPath: r1.url.appendingPathComponent("Cartella vuota").path))
ok("link copiati come link", (try? fm.destinationOfSymbolicLink(atPath: r1.url.appendingPathComponent("link rotto").path)) == "/non/esiste")
ok("elementi speciali saltati e segnalati", r1.skipped == ["tubo"], "\(r1.skipped)")
ok("file di macOS non copiati", sh("find '\(dst.path)' -name .DS_Store -o -name '._*' ! -name '._mia nota' ! -name '._font'; ls -a '\(dst.deletingLastPathComponent().path)' | grep '^\\._Backup'").1.isEmpty,
   sh("find '\(dst.path)' -name .DS_Store -o -name '._*'").1)
ok("file dell'utente che inizia con ._ conservato", (try? String(contentsOf: r1.url.appendingPathComponent("._mia nota"), encoding: .utf8)) == "scritta a mano")
ok("dati di vecchi font conservati", sh("cmp '\(src.path)/font/..namedfork/rsrc' '\(r1.url.path)/font/..namedfork/rsrc'").0 == 0)
if native { ok("attributi estesi", sh("xattr -p prova '\(r1.url.path)/Nota.md'").1 == "valore\n") }
if native {
    func st(_ u: URL, _ rel: String) -> String { sh("stat -f '%p %m %Sf' '\(u.path)/\(rel)'").1 }
    ok("date e permessi", ["Nota.md", "Cartella", "Cartella/Nota è lunga 🎸.md", "protetta", "bloccato"].allSatisfy { st(src, $0) == st(r1.url, $0) })
}
ok("nessun residuo", leftovers().isEmpty)

print("# Sostituzione")
let itemDir = Backup.itemFolder(destination: dst, folder: "V")
func listed(_ folder: String = "V") -> [String] { Backup.list(destination: dst, folder: folder).map(\.lastPathComponent) }
func hidden() -> [String] { ((try? Backup.children(itemDir.path)) ?? []).filter { $0.hasPrefix(".") && $0 != ".origine" } }
func text(_ u: URL, _ rel: String) -> String? { try? String(contentsOf: u.appendingPathComponent(rel), encoding: .utf8) }
write("Nota.md", "cambiata")
let r2 = try go(at: 60)
ok("il nuovo sostituisce il vecchio", listed() == [r2.url.lastPathComponent] && r2.url != r1.url && text(r2.url, "Nota.md") == "cambiata" && hidden().isEmpty, "\(listed()) \(hidden())")
let r3 = try go(at: 60)
ok("due backup nello stesso secondo", listed().count == 1 && r3.complete && hidden().isEmpty, "\(listed())")
ok("fermare conserva il vecchio", error { try go(at: 70, cancelled: { true }) } == .cancelled && listed() == [r3.url.lastPathComponent])
do {    // same size, same modification date
    let u = src.appendingPathComponent("Nota.md"), d = try fm.attributesOfItem(atPath: u.path)[.modificationDate]!
    write("Nota.md", "CAMBIATA"); try fm.setAttributes([.modificationDate: d], ofItemAtPath: u.path)
    ok("il confronto trova una modifica nascosta", try Backup.compare(source: src, backup: r3.url).differences == ["Nota.md: contenuto diverso"])
    let r = try go(at: 80)
    ok("modifica nascosta copiata (stessa data, stessa misura)", text(r.url, "Nota.md") == "CAMBIATA")
    ok("il confronto conferma che è identico", try Backup.compare(source: src, backup: r.url).differences.isEmpty)
    let r1 = try go(at: 81, afterPass: { if $0 == 1 { write("Nota.md", "cambiatA"); try? fm.setAttributes([.modificationDate: d], ofItemAtPath: u.path) } })
    ok("modifica nascosta durante la copia", r1.complete && text(r1.url, "Nota.md") == "cambiatA")
}
// crash between the two renames
let only = listed()[0]
rename(itemDir.path + "/" + only, itemDir.path + "/.vecchio-" + only)
ok("blocco a metà della sostituzione: il vecchio torna", error { try go(at: 90, cancelled: { Backup.list(destination: dst, folder: "V").isEmpty == false }) } == .cancelled && listed() == [only] && hidden().isEmpty, "\(listed()) \(hidden())")
do {
    write("segreto", "x"); chmod(src.appendingPathComponent("segreto").path, 0)
    let r = try go(at: 100)
    ok("un backup incompleto non sostituisce quello buono", !r.complete && listed().count == 2 && listed().contains(only), "\(listed())")
    let again = try go(at: 101)
    ok("gli incompleti non si accumulano", listed() == [again.url.lastPathComponent, only], "\(listed())")
    chmod(src.appendingPathComponent("segreto").path, 0o600); try fm.removeItem(at: src.appendingPathComponent("segreto"))
    let good = try go(at: 102)
    ok("il primo completo li sostituisce tutti", listed() == [good.url.lastPathComponent] && hidden().isEmpty, "\(listed())")
}

print("# Scelta dei file")
do {
    let r = try go(excluded: ["Cartella", ".git/HEAD", "grande.bin"], at: 110)
    ok("esclusi fuori, il resto dentro", r.complete && !fm.fileExists(atPath: r.url.appendingPathComponent("Cartella").path) && fm.fileExists(atPath: r.url.appendingPathComponent(".git").path)
       && !fm.fileExists(atPath: r.url.appendingPathComponent(".git/HEAD").path) && !fm.fileExists(atPath: r.url.appendingPathComponent("grande.bin").path) && text(r.url, "Nota.md") != nil)
    ok("il confronto tiene conto degli esclusi", try Backup.compare(source: src, backup: r.url, excluded: ["Cartella", ".git/HEAD", "grande.bin"]).differences.isEmpty)
    _ = try go(at: 111)
}

do {
    let r = base.appendingPathComponent("scelta")
    for f in ["A/uno", "A/B/due", "A/B/tre", "A/AB", "C"] {
        let u = r.appendingPathComponent(f); try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try Data().write(to: u)
    }
    ok("togliere una cartella", Selection.toggled("A", ["A/uno"], r) == [] && Selection.toggled("A", [], r) == ["A"])
    ok("rimettere un file di una cartella esclusa tiene fuori il resto", Selection.toggled("A/B/due", ["A", "C"], r) == ["C", "A/uno", "A/AB", "A/B/tre"])
    ok("nomi simili non si confondono", Selection.excluder(of: "A/AB", ["A/A"]) == nil && Selection.excluder(of: "A/B/due", ["A/B"]) == "A/B")
}

print("# Cartella svuotata e cartelle altrui")
do {
    let s = base.appendingPathComponent("S"); try fm.createDirectory(at: s, withIntermediateDirectories: true)
    for i in 0..<10 { try Data("\(i)".utf8).write(to: s.appendingPathComponent("\(i)")) }
    let r = try go(s, folder: "S")
    for i in 0..<6 { try fm.removeItem(at: s.appendingPathComponent("\(i)")) }
    ok("molti file spariti: si ferma e tiene il vecchio", error { try go(s, folder: "S", at: 10) } == .shrunk(before: 10, now: 4) && listed("S") == [r.url.lastPathComponent])
    ok("con il permesso sostituisce", try go(s, folder: "S", force: true, at: 20).files == 4 && listed("S").count == 1)
    let x = base.appendingPathComponent("X"); try fm.createDirectory(at: x, withIntermediateDirectories: true)
    for i in 0..<10 { try Data("\(i)".utf8).write(to: x.appendingPathComponent("\(i)")) }
    _ = try go(x, folder: "X")
    ok("escludere quasi tutto non è una cartella svuotata", try go(x, folder: "X", excluded: Set((0..<8).map(String.init)), at: 10).files == 2 && listed("X").count == 1)
    let mine = Backup.itemFolder(destination: dst, folder: "Mia"); try fm.createDirectory(at: mine.appendingPathComponent("2020-01-01 10.00.00"), withIntermediateDirectories: true)
    try Data("mio".utf8).write(to: mine.appendingPathComponent("2020-01-01 10.00.00/prezioso"))
    ok("cartella non creata da CCopy: intatta", error { try go(s, folder: "Mia") } == .notOurs("Mia") && text(mine, "2020-01-01 10.00.00/prezioso") == "mio")
    ok("backup di un'altra cartella: intatto", error { try go(src, folder: "S") } == .notOurs("S") && listed("S").count == 1)
    let loose = dst.appendingPathComponent("miei file.txt"); try Data("mio".utf8).write(to: loose)
    _ = try go(s, folder: "S", at: 30)
    ok("file già presenti nella destinazione: intatti", text(dst, "miei file.txt") == "mio")
}

if native {
    print("# Aggiornamento sul posto (cloud)")
    func up(_ t: TimeInterval, _ ex: Set<String> = [], _ after: (Int) -> Void = { _ in }) throws -> BackupReport { try go(folder: "C", excluded: ex, force: true, inPlace: true, at: t, afterPass: after) }
    func inode(_ u: URL, _ rel: String) -> UInt64 { Backup.entry(u.path + "/" + rel)!.inode }
    let original = fingerprint(src)
    let a = try up(0)
    ok("prima copia identica", try a.complete && (Backup.compare(source: src, backup: a.url).differences.isEmpty))
    let big = inode(a.url, "grande.bin")
    let u = src.appendingPathComponent("Nota.md"), d = try fm.attributesOfItem(atPath: u.path)[.modificationDate]!
    ok("originale intatto", fingerprint(src) == original)
    write("Nota.md", "CAMBIATa"); try fm.setAttributes([.modificationDate: d], ofItemAtPath: u.path)
    write("nuovi/uno", "1")
    let b = try up(10)
    ok("modifica nascosta aggiornata, il resto non riscritto", text(b.url, "Nota.md") == "CAMBIATa" && inode(b.url, "grande.bin") == big && listed("C") == [b.url.lastPathComponent])
    try fm.removeItem(at: src.appendingPathComponent("nuovi")); write("nuovi", "file"); rename(src.path + "/Nota.md", src.path + "/nota.md")
    let c = try up(20)
    ok("eliminati, cambi di tipo e di maiuscole", try c.complete && text(c.url, "nuovi") == "file" && Backup.children(c.url.path).contains("nota.md") && (Backup.compare(source: src, backup: c.url).differences.isEmpty))
    let e = try up(30, ["Cartella"])
    ok("un escluso esce dalla copia", !fm.fileExists(atPath: e.url.appendingPathComponent("Cartella").path))
    write("segreto", "prima"); _ = try up(40)
    write("segreto", "dopo"); chmod(src.appendingPathComponent("segreto").path, 0)
    let f = try up(50)
    ok("file illeggibile: resta l'ultima copia buona, segnalato", !f.complete && text(f.url, "segreto") == "prima" && f.url.lastPathComponent.hasSuffix("(incompleto)") && listed("C").count == 1)
    chmod(src.appendingPathComponent("segreto").path, 0o600)
    let g = try up(60)
    ok("poi torna completo", g.complete && text(g.url, "segreto") == "dopo" && listed("C") == [g.url.lastPathComponent])
    ok("fermare non tocca la copia", error { try go(folder: "C", force: true, inPlace: true, at: 70, cancelled: { true }) } == .cancelled && listed("C") == [g.url.lastPathComponent])
    ok("modificare la copia non tocca l'originale", { try? Data("x".utf8).write(to: g.url.appendingPathComponent("grande.bin")); return Backup.entry(src.path + "/grande.bin")!.size == 30_000_000 }())
    try fm.removeItem(at: src.appendingPathComponent("segreto")); try fm.removeItem(at: src.appendingPathComponent("nuovi")); rename(src.path + "/nota.md", src.path + "/Nota.md")
    ok("nessun residuo temporaneo", ((try? Backup.children(NSTemporaryDirectory() + "CCopy")) ?? []).isEmpty)
}

if native { try gitTests() }

if native {
    print("# Confronto dopo il backup")
    let s = base.appendingPathComponent("Confronto")
    func put(_ rel: String, _ t: String) throws {
        let u = s.appendingPathComponent(rel)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try Data(t.utf8).write(to: u)
    }
    for f in ["a", "b", "via", "x/uno", "x/due", "sposta/dentro", "fermo/f", "tipo"] { try put(f, f) }
    let r = try go(s, folder: "K", at: 0, afterPass: { if $0 == 1 { try? put("durante", "d") } })
    func cmp() throws -> Backup.Comparison { try Backup.compare(source: s, backup: r.url, since: r.asOf) }
    ok("subito dopo: identico", try cmp().differences.isEmpty && cmp().later.isEmpty)
    usleep(20_000)
    let d = try fm.attributesOfItem(atPath: s.path + "/a")[.modificationDate]!
    try put("a", "A"); try fm.setAttributes([.modificationDate: d], ofItemAtPath: s.path + "/a")
    try put("nuova/n", "n"); try fm.removeItem(at: s.appendingPathComponent("via"))
    rename(s.path + "/sposta", s.path + "/spostata"); try fm.removeItem(at: s.appendingPathComponent("tipo")); try put("tipo/t", "t")
    let c = try cmp()
    ok("modifiche, aggiunte, spostamenti ed eliminazioni successive: nessun allarme", c.differences.isEmpty && c.later.count == 10, "\(c)")
    try Data("guasto".utf8).write(to: r.url.appendingPathComponent("b")); try Data("guasto".utf8).write(to: r.url.appendingPathComponent("durante"))
    try fm.removeItem(at: r.url.appendingPathComponent("x/due")); try fm.removeItem(at: r.url.appendingPathComponent("fermo")); try Data("z".utf8).write(to: r.url.appendingPathComponent("x/intruso"))
    try put("fermo/nuovo", "n")
    let g = try cmp()
    ok("copia rovinata: segnalata anche tra modifiche successive", Set(g.differences) == ["b: contenuto diverso", "durante: contenuto diverso", "x/due: manca nel backup", "fermo: manca nel backup", "fermo/f: manca nel backup", "x/intruso: è solo nel backup"]
       && g.later.count == 11, "\(g)")
}

print("# Backup fatti quando l'app si chiamava Spare")
do {
    let d = dst.appendingPathComponent("vecchia"), s = base.appendingPathComponent("Nome")
    for u in [d, s] { try fm.createDirectory(at: u, withIntermediateDirectories: true) }
    try Data("1".utf8).write(to: s.appendingPathComponent("f"))
    let a = try go(s, d, folder: "N")
    let new = d.path + "/Backup CCopy", old = d.path + "/Backup Spare"
    rename(new, old)
    ok("il vecchio backup si trova", Backup.list(destination: d, folder: "N").map(\.path) == [old + "/N/" + a.url.lastPathComponent] && Backup.folderName(for: s, destination: d, taken: []) == "Nome")
    for cloud in [false, true] where native || !cloud {
        if cloud { rename(new, old) }
        let r = try go(s, d, folder: "N", inPlace: cloud, at: cloud ? 20 : 10)
        ok("il nuovo lo sostituisce nella cartella rinominata" + (cloud ? " (cloud)" : ""), r.complete && Backup.entry(old) == nil && Backup.list(destination: d, folder: "N").map(\.path) == [new + "/N/" + r.url.lastPathComponent])
    }
    try fm.createDirectory(atPath: old + "/cose mie", withIntermediateDirectories: true); try Data("mio".utf8).write(to: URL(fileURLWithPath: old + "/cose mie/f"))
    _ = try go(s, d, folder: "N", at: 30)
    let e = dst.appendingPathComponent("altrui"); try fm.createDirectory(atPath: e.path + "/Backup Spare/cose mie", withIntermediateDirectories: true)
    _ = try go(s, e, folder: "N", at: 30)
    ok("una cartella \"Backup Spare\" di altri non si tocca", fm.fileExists(atPath: old + "/cose mie/f") && fm.fileExists(atPath: e.path + "/Backup Spare/cose mie") && Backup.list(destination: e, folder: "N").count == 1)
}

print("# Cambi durante la copia")
let r4 = try go(at: 120, afterPass: { if $0 == 1 { write("Nota.md", "salvata durante"); write("nuova/n.md", "n"); try? fm.removeItem(at: src.appendingPathComponent("vuoto.txt")) } })
ok("riprende file cambiati, nuovi ed eliminati", r4.complete && (try! String(contentsOf: r4.url.appendingPathComponent("Nota.md"), encoding: .utf8)) == "salvata durante"
   && fm.fileExists(atPath: r4.url.appendingPathComponent("nuova/n.md").path) && !fm.fileExists(atPath: r4.url.appendingPathComponent("vuoto.txt").path), r4.problems.joined())
let r5 = try go(at: 180, afterPass: { write("Nota.md", "giro \($0)") })
ok("file sempre in modifica: segnalato incompleto", !r5.complete && r5.url.lastPathComponent.hasSuffix("(incompleto)"))
let r6 = try go(at: 240, afterPass: { if $0 == 1 { try? fm.removeItem(at: src.appendingPathComponent("nuova")); write("nuova", "ora è un file") } })
ok("cartella diventata file", r6.complete && (try? String(contentsOf: r6.url.appendingPathComponent("nuova"), encoding: .utf8)) == "ora è un file", r6.problems.joined())

print("# Errori")
write("segreto", "x"); chmod(src.appendingPathComponent("segreto").path, 0)
let r7 = try go(at: 300)
ok("file illeggibile segnalato, il resto copiato", r7.problems.count == 1 && r7.problems[0].hasPrefix("segreto") && fm.fileExists(atPath: r7.url.appendingPathComponent("grande.bin").path), "\(r7.problems)")
chmod(src.appendingPathComponent("segreto").path, 0o600)
let count = Backup.list(destination: dst, folder: "V").count
final class Count: @unchecked Sendable { var n = 0 }
for limit in [1, 12, 25, 40] {
    let c = Count()
    ok("fermato dopo \(limit) controlli: nessun residuo", error { try go(at: 360, cancelled: { c.n += 1; return c.n > limit }) } == .cancelled && leftovers().isEmpty)
}
ok("fermare non aggiunge né toglie backup", Backup.list(destination: dst, folder: "V").count == count)
let stale = Backup.itemFolder(destination: dst, folder: "V").appendingPathComponent(".in-corso-vecchio")
try fm.createDirectory(at: stale, withIntermediateDirectories: true)
let r8 = try go(at: 420)
ok("residuo di un blocco ripulito", r8.complete && leftovers().isEmpty)
ok("originale mancante", error { try go(base.appendingPathComponent("nulla")) } == .sourceMissing)
ok("originale che è un file", error { try go(src.appendingPathComponent("Nota.md")) } == .sourceNotFolder)
ok("destinazione mancante, e non viene creata", error { try go(src, URL(fileURLWithPath: "/Volumes/Disco che non c'è")) } == .destinationMissing && !fm.fileExists(atPath: "/Volumes/Disco che non c'è"))
ok("destinazione dentro l'originale", error { try go(src, src.appendingPathComponent("Cartella")) } == .overlap && error { try go(src, src) } == .overlap)
let alias = base.appendingPathComponent("alias"); symlink(src.path, alias.path)
ok("destinazione dentro l'originale tramite link", error { try go(src, alias) } == .overlap)
ok("copiare la cartella dei backup in sé stessa", error { try go(Backup.itemFolder(destination: dst, folder: "V"), dst) } == .overlap)
let inner = base.appendingPathComponent("contenitore/figlio")
try fm.createDirectory(at: inner, withIntermediateDirectories: true); try Data("f".utf8).write(to: inner.appendingPathComponent("f"))
ok("destinazione che contiene l'originale: ammessa", (try? go(inner, inner.deletingLastPathComponent(), folder: "figlio").complete) == true && (try? fm.contentsOfDirectory(atPath: inner.path)) == ["f"])
if native {
    let ro = base.appendingPathComponent("sola lettura"); try fm.createDirectory(at: ro, withIntermediateDirectories: true); chmod(ro.path, 0o555)
    if case .destinationNotWritable? = error({ try go(src, ro) }) { ok("destinazione in sola lettura", true) } else { ok("destinazione in sola lettura", false) }
    let held = open(Backup.itemFolder(destination: dst, folder: "V").appendingPathComponent(".origine").path, O_RDWR); flock(held, LOCK_EX)
    ok("due backup insieme: il secondo si ferma", error { try go(at: 480) } == .busy); close(held)
}
let twin = base.appendingPathComponent("altro/V"); try fm.createDirectory(at: twin, withIntermediateDirectories: true)
ok("due cartelle con lo stesso nome restano separate", Backup.folderName(for: twin, destination: dst, taken: []) == "V 2" && Backup.folderName(for: src, destination: dst, taken: ["vault è mio"]) == "Vault è mio 2")

sh("chflags -R nouchg '\(base.path)' '\(dst.path)'; chmod -R u+rwX '\(base.path)' '\(dst.path)'; rm -rf '\(base.path)' '\(dst.path)'")
print("\n\(passed) riusciti, \(failed) falliti")
exit(failed == 0 ? 0 : 1)
