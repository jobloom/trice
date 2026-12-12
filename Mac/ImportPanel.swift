import AppKit
import SwiftUI
import TriceCore
import UniformTypeIdentifiers

/// The Open panel for imports, as a sheet on the window. Below the files it shows "Import into"
/// with Unfiled and the library's folders, starting at the folder on screen. Subtitle files can be
/// chosen with a film, and go with it.
@MainActor
enum ImportPanel {
    /// Calls `completion` with the chosen files, none when cancelled, and the chosen folder.
    /// Without `showsDestination` (a re-import keeps its video's folder) there is no folder menu.
    static func run(folders: [Folder], destination: UUID?, allowsMultipleSelection: Bool, showsDestination: Bool,
                    completion: @escaping ([URL], UUID?) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .audio] + (showsDestination ? UTType.subtitleFiles : [])
        panel.allowsMultipleSelection = allowsMultipleSelection
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = "Import"
        let choice = DestinationChoice(folderID: destination)
        if showsDestination {
            let host = NSHostingView(rootView: DestinationAccessory(folders: folders, choice: choice))
            host.frame.size = host.fittingSize
            panel.accessoryView = host
            panel.isAccessoryViewDisclosed = true
        }
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            completion(response == .OK ? panel.urls : [], choice.folderID)
        }
        present(panel, then: finish)
    }

    /// Add Subtitles…: the Open panel for SRT and WebVTT files to add to `video`.
    static func runForSubtitles(of video: Video, completion: @escaping ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = UTType.subtitleFiles
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = "Add"
        panel.message = "Choose SRT or WebVTT subtitles for “\(video.title)”."
        present(panel) { response in completion(response == .OK ? panel.urls : []) }
    }

    private static func present(_ panel: NSOpenPanel, then finish: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }
}

/// The folder chosen in the panel, shared between its menu and the completion.
@MainActor
private final class DestinationChoice: ObservableObject {
    @Published var folderID: UUID?

    init(folderID: UUID?) { self.folderID = folderID }
}

private struct DestinationAccessory: View {
    let folders: [Folder]
    @ObservedObject var choice: DestinationChoice

    var body: some View {
        FolderPicker(title: "Import into:", folders: folders, selection: $choice.folderID)
            .fixedSize()
            .padding(.horizontal, 20).padding(.vertical, 12)
    }
}
