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
/// the library is used. WS_SNAPSHOT_SIZE (say 1100x700) sets the page size.
@MainActor
enum Snapshot {
    static func run(into folder: String) {
        let environment = ProcessInfo.processInfo.environment
        NSApplication.shared.setActivationPolicy(.prohibited)
        let model = AppModel()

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
        var size = CGSize(width: 1360, height: 760)
        if let parts = environment["WS_SNAPSHOT_SIZE"]?.split(separator: "x"), parts.count == 2,
           let width = Double(parts[0]), let height = Double(parts[1]) {
            size = CGSize(width: width, height: height)
        }

        var pages: [(name: String, tab: PatchEditorView.Tab)] = patch.activeWaves.map {
            ("wave-\(WSPatchParams.waveLetters[$0])", .wave($0))
        }
        pages.append(("mix", .mix))
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

        for page in pages {
            for dark in [false, true] {
                let view = PatchEditorView(bank: bank, slot: slot, tab: page.tab)
                    .environmentObject(model)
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
                guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
                host.cacheDisplay(in: host.bounds, to: image)
                let file = "\(folder)/\(page.name)-\(dark ? "dark" : "light").png"
                try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
                print(file)
            }
        }
        exit(0)
    }
}
