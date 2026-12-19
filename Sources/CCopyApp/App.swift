import AppKit
import SwiftUI

struct CCopyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("CCopy", id: "main") { ContentView() }
            .defaultSize(width: 560, height: 380)
            .windowStyle(.hiddenTitleBar)
            .commands {
                CommandGroup(replacing: .newItem) {
                    Button("Aggiungi una cartella…") { Model.shared.chooseFolders() }.keyboardShortcut("n")
                    Button("Cambia la destinazione…") { Model.shared.chooseDestination() }.disabled(Model.shared.isBusy)
                    Divider()
                    Button("Copia tutte") { Model.shared.backUp(Model.shared.items) }
                        .keyboardShortcut("b")
                        .disabled(Model.shared.items.isEmpty || Model.shared.isBusy)
                }
            }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) { MainActor.assumeIsolated { Snapshots.start() } }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            guard Model.shared.isBusy else { return .terminateNow }
            let a = NSAlert()
            a.messageText = "C'è un backup in corso."
            a.informativeText = "Se esci si ferma e la copia a metà viene eliminata. I tuoi file e il backup precedente restano intatti."
            a.addButton(withTitle: "Continua il backup")
            a.addButton(withTitle: "Ferma ed esci")
            guard a.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
            Model.shared.stopAll { NSApp.reply(toApplicationShouldTerminate: true) }
            return .terminateLater
        }
    }
}

/// Development aid: CCOPY_SNAPSHOT=<folder> writes the window as a PNG every half second.
/// CCOPY_RUN=1 also starts every backup; CCOPY_CHOOSE=1 opens the choice of files; CCOPY_CHECK=1 compares the first folder; CCOPY_DARK=1 forces dark. Use it with CCOPY_SUPPORT=<folder>.
@MainActor
enum Snapshots {
    static func start() {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["CCOPY_SNAPSHOT"] else { return }
        if env["CCOPY_DARK"] != nil { NSApp.appearance = NSAppearance(named: .darkAqua) }
        var n = 0
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated {
                n += 1
                if n == 2, env["CCOPY_RUN"] != nil { Model.shared.backUp(Model.shared.items) }
                if n == 2, env["CCOPY_CHECK"] != nil, let i = Model.shared.items.first { Model.shared.check(i) }
                if n == 2, env["CCOPY_CHOOSE"] != nil { Model.shared.choosing = Model.shared.items.first }
                guard let w = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }), let v = (w.attachedSheet ?? w).contentView?.superview,
                      let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(n).png"))
            }
        }
    }
}
