import AppKit
import SwiftUI
import WavestationKit

/// Draws the window with a page of the editor into PNG files without showing
/// it, for looking at a change to the interface. Nothing is sent to the synth
/// and the library is only read.
///
///     WS_SNAPSHOT=/some/folder WS_SNAPSHOT_PATCH=0:5 "Wavestation Editor.app/Contents/MacOS/WavestationEditor"
///
/// WS_SNAPSHOT_PATCH is a wire bank and a slot; without it the first patch in
/// the library is used. WS_SNAPSHOT_SEQUENCE (also bank:slot) draws the wave
/// sequence editor instead, WS_SNAPSHOT_PERFORMANCE (bank:slot) the
/// performance screen, WS_SNAPSHOT_BROWSER (a wire bank) the browser on that
/// bank's performances, and WS_SNAPSHOT_PLAY (seconds) shows a wave sequence
/// that far into playing. WS_SNAPSHOT_SIZE (say 1100x700) sets the window size.
@MainActor
enum Snapshot {
    static func run(into folder: String) {
        let environment = ProcessInfo.processInfo.environment
        NSApplication.shared.setActivationPolicy(.prohibited)
        let model = AppModel()

        var size = CGSize(width: 1360, height: 860)
        if let parts = environment["WS_SNAPSHOT_SIZE"]?.split(separator: "x"), parts.count == 2,
           let width = Double(parts[0]), let height = Double(parts[1]) {
            size = CGSize(width: width, height: height)
        }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

        if let parts = environment["WS_SNAPSHOT_SEQUENCE"]?.split(separator: ":"), parts.count == 2,
           let bank = UInt8(parts[0]), let slot = Int(parts[1]) {
            guard model.waveSequence(bank: bank, slot: slot) != nil else {
                FileHandle.standardError.write(Data("No wave sequence at bank \(bank) slot \(slot) in the library.\n".utf8))
                exit(1)
            }
            model.show(SlotList(bank: bank, kind: .waveSequence), slot: slot, page: .edit)
            draw(WaveSequenceView(bank: bank, slot: slot, previewPlayAt: environment["WS_SNAPSHOT_PLAY"].flatMap(Double.init)),
                 model, size: size, to: "\(folder)/sequence.png")
            exit(0)
        }

        if let parts = environment["WS_SNAPSHOT_PERFORMANCE"]?.split(separator: ":"), parts.count == 2,
           let bank = UInt8(parts[0]), let slot = Int(parts[1]) {
            guard let all = model.library.banks[bank]?.performances, all.indices.contains(slot) else {
                FileHandle.standardError.write(Data("No performance at bank \(bank) slot \(slot) in the library.\n".utf8))
                exit(1)
            }
            model.show(SlotList(bank: bank, kind: .performance), slot: slot, page: .edit)
            draw(PerformanceView(bank: bank, slot: slot), model, size: size, to: "\(folder)/performance.png")
            exit(0)
        }

        if let bank = environment["WS_SNAPSHOT_BROWSER"].flatMap({ UInt8($0) }) {
            model.show(SlotList(bank: bank, kind: .performance), slot: 0, page: .browser)
            draw(BrowserView(), model, size: size, to: "\(folder)/browser.png")
            exit(0)
        }

        var bank = model.banks.first { model.patch(bank: $0.wire, slot: 0) != nil }?.wire ?? 0
        var slot = 0
        if let parts = environment["WS_SNAPSHOT_PATCH"]?.split(separator: ":"), parts.count == 2,
           let wantedBank = UInt8(parts[0]), let wantedSlot = Int(parts[1]) {
            bank = wantedBank
            slot = wantedSlot
        }
        guard let patch = model.patch(bank: bank, slot: slot) else {
            FileHandle.standardError.write(Data("No patch at bank \(bank) slot \(slot) in the library.\n".utf8))
            exit(1)
        }
        var pages: [(name: String, tab: PatchEditorView.Tab)] = patch.activeWaves.map {
            ("wave-\(WSPatchParams.waveLetters[$0])", .wave($0))
        }
        pages.append(("mix", .mix))
        model.show(SlotList(bank: bank, kind: .patch), slot: slot, page: .edit)
        for page in pages {
            draw(PatchEditorView(bank: bank, slot: slot, tab: page.tab), model, size: size, to: "\(folder)/\(page.name).png")
        }
        exit(0)
    }

    private static func draw(_ page: some View, _ model: AppModel, size: CGSize, to file: String) {
        let view = WindowFrame { page }
            .environmentObject(model)
            .frame(width: size.width, height: size.height)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // Let onAppear, geometry readers and scroll views settle.
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
        print(file)
    }
}
