import Foundation

// With WS_SNAPSHOT set to a folder, the app draws the patch editor into PNG
// files there and quits without opening a window. Otherwise it starts normally.
if let folder = ProcessInfo.processInfo.environment["WS_SNAPSHOT"] {
    MainActor.assumeIsolated { Snapshot.run(into: folder) }
} else {
    WavestationEditorApp.main()
}
