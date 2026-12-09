import SwiftUI
import WavestationKit

@main
struct WavestationEditorApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("Wavestation Editor") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 1080, minHeight: 620)
        }
        .defaultSize(width: 1360, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .importExport) {
                Button("Import SysEx File…") { model.importSyx() }
                    .keyboardShortcut("o")
                Button("Export Bank…") { model.exportSyx(wholeLibrary: false) }
                    .keyboardShortcut("e")
                    .disabled(!model.canExportBank)
                Button("Export Whole Library…") { model.exportSyx(wholeLibrary: true) }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(model.library.banks.isEmpty)
            }
            CommandGroup(before: .toolbar) {
                Button("Browser") { model.page = .browser }
                    .keyboardShortcut("1")
                Button("Edit Selected Slot") { model.page = .edit }
                    .keyboardShortcut("2")
                Divider()
            }
            CommandMenu("Slots") {
                Button("Copy Slots") { model.copySlots() }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .disabled(!model.canCopy)
                Button("Paste Slots") { model.pasteSlots() }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
                    .disabled(!model.canPaste)
            }
            CommandMenu("Synth") {
                Button("Receive This List") { model.receiveSelection() }
                    .keyboardShortcut("r")
                    .disabled(model.selection == nil || model.busy)
                Button("Receive Entire Bank") { model.receiveBank() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(model.selection == nil || model.busy)
                Divider()
                Button("Send This List to Synth…") { model.pendingSend = model.selection }
                    .disabled(!model.canSend)
                Divider()
                Button("Find Wavestation") { model.detect() }
                    .disabled(model.busy)
            }
        }
    }
}
