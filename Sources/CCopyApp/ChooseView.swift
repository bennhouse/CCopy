import CCopyCore
import SwiftUI

/// Which files and subfolders go in the backup. Only what is left out is remembered, so new files are always copied.
struct ChooseView: View {
    let item: Item
    @State private var excluded: Set<String>
    @State private var compactGit: Bool
    @State private var open: Set<String> = []
    @State private var inside: [String: [Node]] = [:]
    @Environment(\.dismiss) private var dismiss

    struct Node: Identifiable { let id: String; let name: String; let isFolder: Bool; let depth: Int }
    enum Mark { case on, off, mixed }

    init(item: Item) {
        self.item = item
        _excluded = State(initialValue: item.skip)
        _compactGit = State(initialValue: item.compactsGit)
        _inside = State(initialValue: ["": Self.load(item.url, "", 0)])
    }

    private static func load(_ root: URL, _ rel: String, _ depth: Int) -> [Node] {
        Backup.browse(root, rel).map { Node(id: rel.isEmpty ? $0.name : rel + "/" + $0.name, name: $0.name, isFolder: $0.isFolder, depth: depth) }
    }

    private var rows: [Node] {
        var out: [Node] = []
        func add(_ rel: String) {
            for n in inside[rel] ?? [] {
                out.append(n)
                if open.contains(n.id) { add(n.id) }
            }
        }
        add("")
        return out
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Cosa copiare di \"\(item.name)\"")
                    .font(.system(size: TypeScale.large, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if !excluded.isEmpty { QuietButton(title: "Seleziona tutto") { excluded = [] } }
            }
            .padding(.horizontal, 20)
            .frame(height: 52)
            Hairline()
            ScrollView {
                LazyVStack(spacing: 0) { ForEach(rows) { row($0) } }
                    .padding(.vertical, 8)
                    .overlayScroller()
            }
            .background(Color.page)
            Hairline()
            gitChoice
            Hairline()
            HStack {
                Text("I file nuovi vengono copiati, se non sono in una cartella esclusa.")
                    .font(.system(size: TypeScale.small))
                    .foregroundStyle(Color.quiet)
                Spacer()
                QuietButton(title: "Annulla") { dismiss() }
                QuietButton(title: "Salva") { Model.shared.setChoice(item, excluded: excluded, compactGit: compactGit); dismiss() }
            }
            .padding(.leading, 20)
            .padding(.trailing, 12)
            .frame(height: 44)
        }
        .frame(width: 500, height: 480)
        .background(Color.window)
        .tint(.primary)
        .focusEffectDisabled()
        .onExitCommand { dismiss() }
    }

    private var gitChoice: some View {
        Button { compactGit.toggle() } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: compactGit ? "checkmark.square.fill" : "square")
                    .font(.system(size: 14))
                    .foregroundStyle(compactGit ? Color.soft : Color.quiet)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Compatta la cronologia Git prima di copiare")
                        .font(.system(size: TypeScale.body))
                        .foregroundStyle(Color.strong)
                    Text("Modifica l'originale, ma solo i file interni di Git: ne unisce centinaia in pochi, senza perdere versioni. I tuoi file non cambiano.")
                        .font(.system(size: TypeScale.small))
                        .foregroundStyle(Color.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Compatta la cronologia Git prima di copiare")
        .accessibilityValue(compactGit ? "attivo" : "non attivo")
    }

    private func row(_ n: Node) -> some View {
        let m = mark(n.id)
        return HStack(spacing: 8) {
            Button { withoutAnimation { toggleOpen(n) } } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.quiet)
                    .rotationEffect(.degrees(open.contains(n.id) ? 90 : 0))
                    .frame(width: 16, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(n.isFolder ? 1 : 0)
            .disabled(!n.isFolder)
            .accessibilityLabel(open.contains(n.id) ? "Chiudi \(n.name)" : "Apri \(n.name)")
            Button { excluded = Selection.toggled(n.id, excluded, item.url) } label: {
                HStack(spacing: 8) {
                    Image(systemName: m == .on ? "checkmark.square.fill" : m == .mixed ? "minus.square.fill" : "square")
                        .font(.system(size: 14))
                        .foregroundStyle(m == .off ? Color.quiet : Color.soft)
                    Image(systemName: n.isFolder ? "folder" : "doc")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.quiet)
                        .frame(width: 16)
                    Text(n.name)
                        .font(.system(size: TypeScale.body))
                        .foregroundStyle(m == .off ? Color.quiet : Color.strong)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .frame(height: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(n.name)
            .accessibilityValue(m == .on ? "incluso" : m == .mixed ? "in parte" : "escluso")
        }
        .padding(.leading, 12 + CGFloat(n.depth) * 18)
        .padding(.trailing, 16)
    }

    private func withoutAnimation(_ change: () -> Void) { withTransaction(Transaction(animation: nil), change) }

    private func toggleOpen(_ n: Node) {
        if open.remove(n.id) != nil { return }
        if inside[n.id] == nil { inside[n.id] = Self.load(item.url, n.id, n.depth + 1) }
        open.insert(n.id)
    }

    private func mark(_ rel: String) -> Mark {
        if Selection.excluder(of: rel, excluded) != nil { return .off }
        return excluded.contains { $0.hasPrefix(rel + "/") } ? .mixed : .on
    }
}
