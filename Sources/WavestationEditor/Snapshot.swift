import AppKit
import SwiftUI
import WavestationKit

/// Draws pages of the patch editor into PNG files without showing a window,
/// for looking at a change to the interface. Nothing is sent to the synth and
/// the library is only read.
///
///     WS_SNAPSHOT=/some/folder WS_SNAPSHOT_PATCH=0:5 "Wavestation Editor.app/Contents/MacOS/WavestationEditor"
///
/// WS_SNAPSHOT_PATCH is a wire bank and a slot; without it the first patch in
/// the library is used. WS_SNAPSHOT_SEQUENCE (also bank:slot) draws the wave
/// sequence editor instead, WS_SNAPSHOT_PERFORMANCE (bank:slot) the
/// performance screen, and WS_SNAPSHOT_PLAY (seconds) shows it that far
/// into playing. WS_SNAPSHOT_SIZE (say 1100x700) sets the page size.
@MainActor
enum Snapshot {
    static func run(into folder: String) {
        let environment = ProcessInfo.processInfo.environment
        NSApplication.shared.setActivationPolicy(.prohibited)
        let model = AppModel()

        var size = CGSize(width: 1360, height: 760)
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
            for dark in [false, true] {
                draw(WaveSequenceView(bank: bank, slot: slot, previewPlayAt: environment["WS_SNAPSHOT_PLAY"].flatMap(Double.init))
                    .environmentObject(model), size: size, dark: dark,
                     to: "\(folder)/sequence-\(dark ? "dark" : "light").png")
            }
            exit(0)
        }

        if let parts = environment["WS_SNAPSHOT_PERFORMANCE"]?.split(separator: ":"), parts.count == 2,
           let bank = UInt8(parts[0]), let slot = Int(parts[1]) {
            guard let all = model.library.banks[bank]?.performances, all.indices.contains(slot) else {
                FileHandle.standardError.write(Data("No performance at bank \(bank) slot \(slot) in the library.\n".utf8))
                exit(1)
            }
            for dark in [false, true] {
                draw(PerformanceView(bank: bank, slot: slot).environmentObject(model), size: size, dark: dark,
                     to: "\(folder)/performance-\(dark ? "dark" : "light").png")
            }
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
        for page in pages {
            for dark in [false, true] {
                draw(PatchEditorView(bank: bank, slot: slot, tab: page.tab).environmentObject(model), size: size, dark: dark,
                     to: "\(folder)/\(page.name)-\(dark ? "dark" : "light").png")
            }
        }
        exit(0)
    }

    private static func draw(_ page: some View, size: CGSize, dark: Bool, to file: String) {
        let view = page
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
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
