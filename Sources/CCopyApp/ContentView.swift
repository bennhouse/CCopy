import CCopyCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable private var model = Model.shared
    @State private var fullScreen = false
    @State private var dropping = false
    private let clock = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            topBar
            page
            statusBar
        }
        .frame(minWidth: 460, minHeight: 300)
        .background(Color.window)
        .ignoresSafeArea(.container, edges: .top)
        .background(WindowHook(onWindow: { WindowChrome.configure($0) }, onFullScreen: { fullScreen = $0 }))
        .tint(.primary)
        .focusEffectDisabled()
        .dropDestination(for: URL.self) { urls, _ in model.add(urls); return true } isTargeted: { dropping = $0 }
        .onReceive(clock) { _ in model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refresh() }
        .modifier(Alerts())
    }

    private var topBar: some View {
        HStack(spacing: 4) {
            IconButton(symbol: "plus", size: 32, symbolSize: 15, weight: .medium, label: "Aggiungi una cartella") { model.chooseFolders() }
            DragArea()
            if model.items.count > 1 {
                QuietButton(title: "Copia tutte") { model.backUp(model.items) }
                    .disabled(model.isBusy)
                    .opacity(model.isBusy ? 0.4 : 1)
            }
        }
        .padding(.leading, fullScreen ? WindowChrome.fullScreenInset : WindowChrome.lightsWidth)
        .padding(.trailing, 14)
        .frame(height: WindowChrome.barHeight)
    }

    private var page: some View {
        ZStack {
            Color.page
            if model.items.isEmpty {
                Text("Trascina qui una cartella, o premi +. CCopy la copia e non tocca mai i tuoi file.")
                    .font(.system(size: TypeScale.body))
                    .foregroundStyle(Color.quiet)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.035))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.05), lineWidth: 1)))
                    .padding(28)
                    .frame(maxHeight: .infinity, alignment: .top)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(model.items) { item in
                            Row(item: item)
                            if item.id != model.items.last?.id { Hairline().padding(.horizontal, 28) }
                        }
                    }
                    .padding(.vertical, 8)
                    .overlayScroller()
                }
            }
            if dropping { Color.primary.opacity(0.05).allowsHitTesting(false) }
        }
        .overlay(alignment: .top) { Hairline() }
        .overlay(alignment: .bottom) { Hairline() }
    }

    private var statusBar: some View {
        HStack(spacing: 4) {
            Text(destinationText)
                .font(.system(size: TypeScale.small))
                .foregroundStyle(Color.quiet)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(model.destination?.path ?? "")
            Spacer(minLength: 8)
            QuietButton(title: model.destination == nil ? "Scegli la destinazione…" : "Cambia…", size: TypeScale.small) { model.chooseDestination() }
                .disabled(model.isBusy)
                .opacity(model.isBusy ? 0.4 : 1)
        }
        .padding(.leading, 28)
        .padding(.trailing, 20)
        .frame(height: 37)
    }

    private var destinationText: String {
        guard let d = model.destination else { return "Nessuna destinazione" }
        if !model.destinationReady { return "\(placeName(d)) non è collegato" }
        let same = !Backup.isCloud(d) && model.items.contains { $0.ownDestination == nil && Backup.sameVolume($0.url, d) }
        return "Copie in \(placeName(d))" + (same ? ", sullo stesso disco: non protegge da un guasto" : "")
    }
}

func placeName(_ url: URL) -> String {
    let name = FileManager.default.displayName(atPath: url.path)
    return url.path.contains("/CloudStorage/GoogleDrive-") && name != "Google Drive" ? "\(name) su Google Drive" : name
}

struct Alerts: ViewModifier {
    @Bindable private var model = Model.shared

    func body(content: Content) -> some View {
        content
            .alert("CCopy", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
                Button("OK") {}
            } message: { Text(model.alert ?? "") }
            .alert("Sostituire il backup?", isPresented: Binding(get: { !model.shrunk.isEmpty }, set: { if !$0, !model.shrunk.isEmpty { model.shrunk.removeFirst() } }),
                   presenting: model.shrunk.first) { s in
                Button("Tieni il vecchio", role: .cancel) {}
                Button("Sostituisci") { model.replaceAnyway(s) }
            } message: { s in
                Text("\"\(s.name)\" ora ha \(s.now) file, nell'ultimo backup erano \(s.before). Se non li hai tolti tu, tieni il vecchio e controlla la cartella.")
            }
            .sheet(item: $model.choosing) { ChooseView(item: $0) }
            .alert("Backup incompleto", isPresented: Binding(get: { model.details != nil }, set: { if !$0 { model.details = nil } }),
                   presenting: model.details) { _ in
                Button("OK") {}
            } message: { item in
                let all = item.lastProblems ?? []
                Text("Il resto della cartella è stato copiato. Da controllare:\n\n" + all.prefix(8).joined(separator: "\n")
                     + (all.count > 8 ? "\n…e altri \(all.count - 8)" : ""))
            }
    }
}

struct Row: View {
    let item: Item
    @State private var hover = false
    private var model: Model { Model.shared }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "folder")
                .font(.system(size: 17))
                .foregroundStyle(Color.soft)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                    .font(.system(size: TypeScale.body, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                detail
                    .font(.system(size: TypeScale.small))
                    .monospacedDigit()
                    .foregroundStyle(Color.quiet)
                    .frame(minHeight: 14)
            }
            .help(item.path + (item.lastNotices.map { "\n\nCronologia Git copiata senza compattarla.\n" + $0.joined(separator: "\n") } ?? ""))
            Spacer(minLength: 12)
            controls
        }
        .padding(.horizontal, 28)
        .frame(minHeight: 60)
        .background(Color.primary.opacity(hover ? 0.05 : 0))
        .contentShape(Rectangle())
        .onHover { h in withAnimation(Motion.animated(Motion.hover)) { hover = h } }
        .contextMenu { menu }
    }

    @ViewBuilder private var detail: some View {
        switch model.states[item.id] {
        case .waiting: Text("In attesa")
        case .compacting: bar(0, "Compatto la cronologia Git")
        case .running(let fraction, let files, let total):
            bar(fraction, total == 0 ? "Preparazione" : "\(files) di \(total) file")
        case .checking(let fraction): bar(fraction, "Confronto con l'originale")
        case .failed(let why): Text(why).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
        case nil:
            if item.lastProblems != nil {
                HStack(spacing: 2) {
                    Text("Ultimo backup incompleto").foregroundStyle(Color.soft)
                    QuietButton(title: "Dettagli", size: TypeScale.small) { model.details = item }
                        .padding(.vertical, -4)
                }
            } else if let up = model.uploads[item.id] {
                if model.driveClosed {
                    Text("Google Drive non è aperto: caricamento in attesa").foregroundStyle(Color.soft)
                } else if let first = up.errors.first {
                    Text("Drive segnala un errore: \(first)").foregroundStyle(Color.soft).lineLimit(2)
                } else {
                    bar(up.fraction,
                        up.total == 0 ? "Copiato, controllo il caricamento" : "Caricati \(up.done) di \(up.total)" + (up.totalBytes > 10_000_000 ? " - \(size(up.bytes)) di \(size(up.totalBytes))" : ""))
                }
            } else {
                Text(summary).lineLimit(1).truncationMode(.middle)
            }
        }
    }

    private func bar(_ fraction: Double, _ label: String) -> some View {
        HStack(spacing: 8) {
            Capsule().fill(Color.primary.opacity(0.1))
                .overlay(alignment: .leading) {
                    GeometryReader { g in Capsule().fill(Color.soft).frame(width: max(4, g.size.width * min(1, fraction))) }
                }
                .frame(width: 100, height: 4)
            Text(label).lineLimit(1)
        }
    }

    private func size(_ n: Int64) -> String {
        let f = ByteCountFormatter()
        f.allowsNonnumericFormatting = false
        return f.string(fromByteCount: n)
    }

    private var summary: String {
        var parts: [String] = []
        if model.ready[item.id] == false, let own = item.ownDestination {
            return "\(placeName(URL(fileURLWithPath: own))) non è collegato"
        }
        if let d = item.lastDate {
            let f = DateFormatter()
            f.locale = Locale(identifier: "it_IT")
            f.dateStyle = .medium
            f.timeStyle = .short
            f.doesRelativeDateFormatting = true
            if model.found[item.id] == false { return "Backup non trovato nella destinazione" }
            parts.append(f.string(from: d).prefix(1).uppercased() + f.string(from: d).dropFirst())
            parts.append(item.uploaded != nil ? (model.destination(of: item)?.path.contains("/GoogleDrive-") == true ? "caricato su Drive" : "caricato nel cloud") : "verificato")
        } else {
            parts.append("Nessun backup")
        }
        if let n = item.excluded?.count { parts.append(n == 1 ? "1 escluso" : "\(n) esclusi") }
        if item.lastNotices != nil { parts.append("Git non compattato") }
        if let own = item.ownDestination { parts.append("in " + placeName(URL(fileURLWithPath: own))) }
        return parts.joined(separator: " - ")
    }

    @ViewBuilder private var controls: some View {
        switch model.states[item.id] {
        case .waiting, .compacting, .running, .checking:
            IconButton(symbol: "stop.fill", size: 28, symbolSize: 10, label: "Ferma") { model.stop(item) }
        default:
            HStack(spacing: 4) {
                Button { model.backUp([item]) } label: {
                    Text("Copia ora")
                        .font(.system(size: TypeScale.body, weight: .medium))
                        .foregroundStyle(Color.strong)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .raised(RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copia ora \(item.name)")
                IconMenu(symbol: "ellipsis", size: 28, symbolSize: 13, label: "Altro") { menu }
            }
        }
    }

    @ViewBuilder private var menu: some View {
        Button("Scegli cosa copiare…") { model.choosing = item }
        Button("Confronta con l'originale") { model.check(item) }
            .disabled(model.isBusy || model.found[item.id] != true)
        Divider()
        Button(item.ownDestination == nil ? "Usa una destinazione diversa…" : "Cambia la sua destinazione…") { model.chooseOwnDestination(item) }
            .disabled(model.isBusy)
        if item.ownDestination != nil {
            Button("Torna alla destinazione comune") { model.useCommonDestination(item) }.disabled(model.isBusy)
        }
        Divider()
        Button("Mostra il backup nel Finder") { model.showBackup(item) }
            .disabled(model.found[item.id] != true)
        Button("Mostra l'originale nel Finder") { model.showOriginal(item) }
        Divider()
        Button("Togli dall'elenco") { model.remove(item) }
            .help("La cartella e il suo backup restano dove sono")
    }
}
