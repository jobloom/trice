import SwiftUI
import TriceCore
import UniformTypeIdentifiers

/// The Mac window: the videos in the sidebar and the selected one playing in the detail.
struct MacLibraryView: View {
    @ObservedObject var model: LibraryModel
    /// Restored with the window, like its size and position.
    @SceneStorage("selectedVideo") private var savedSelection = ""
    @SceneStorage("continueOnly") private var continueOnly = false
    @State private var search = ""
    @State private var showImporter = false
    /// Set while the importer chooses a new copy for a video that is not on this Mac.
    @State private var relinking: Video?
    @State private var renaming: Video?
    @State private var removing: Video?
    @State private var isDropTargeted = false
    @State private var showDownload = false

    private var visible: [Video] { model.videos(matching: search, continueOnly: continueOnly) }
    private var selectedVideo: Video? { model.videos.first { $0.id == model.selected } }
    private var canImport: Bool { model.isAvailable && !model.isReadOnly && model.importing == nil }
    private var isPresenting: Bool {
        showImporter || showDownload || renaming != nil || removing != nil || model.problem != nil
    }
    private var canDownload: Bool { model.downloads != nil && !model.isReadOnly }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 420)
        } detail: {
            detail
        }
        .searchable(text: $search, placement: .sidebar, prompt: "Find a video")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if model.downloads != nil {
                    Button("Download from YouTube", systemImage: "arrow.down.circle") { showDownload = true }
                        .help("Download a YouTube video (⇧⌘D)")
                        .disabled(!canDownload)
                        .accessibilityIdentifier("download-video")
                }
                Button("Import Videos", systemImage: "plus") { openImporter() }
                    .help("Import videos (⌘O)")
                    .disabled(!canImport)
                    .accessibilityIdentifier("import-video")
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard canImport, !urls.isEmpty else { return false }
            model.startImport(urls.map(Self.filePathURL))
            return true
        } isTargeted: { targeted in
            isDropTargeted = targeted && canImport
        }
        .overlay { if isDropTargeted { DropHighlight() } }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.movie],
                      allowsMultipleSelection: relinking == nil) { result in
            switch result {
            case .success(let urls):
                model.startImport(urls, replacing: relinking)
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { model.problem = error.localizedDescription }
            }
            relinking = nil
        }
        .sheet(item: $renaming) { video in RenameSheet(video: video, model: model) }
        .sheet(isPresented: $showDownload) {
            if let downloads = model.downloads { DownloadSheet(downloads: downloads) }
        }
        .confirmationDialog("Remove this video?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { video in
            Button("Remove “\(video.title)”", role: .destructive) {
                Task { await model.remove(video) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This removes Trice’s copy and its playback progress. Your original file stays where it is.")
        }
        .alert("Something needs attention", isPresented: Binding(
            get: { model.problem != nil }, set: { if !$0 { model.problem = nil } }
        )) { Button("OK") { model.problem = nil } } message: { Text(model.problem ?? "") }
        .focusedSceneValue(\.libraryActions, menuActions)
        .onChange(of: model.selected) { _, id in savedSelection = id?.uuidString ?? "" }
        .onChange(of: model.isLoading) { _, isLoading in if !isLoading { restoreSelection() } }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $continueOnly) {
                Text("All Videos").tag(false)
                Text("Continue Watching").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden()
            .padding(.horizontal, 10).padding(.vertical, 8)
            if model.isReadOnly {
                Label("This library was saved by a newer version of Trice. You can watch your videos; "
                      + "update Trice to import, rename or remove them, or to save progress.", systemImage: "lock")
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.bottom, 8)
            }
            if model.isLoading || !model.isAvailable {
                Spacer()
            } else if visible.isEmpty {
                Group {
                    if !search.isEmpty {
                        ContentUnavailableView.search(text: search)
                    } else if continueOnly {
                        ContentUnavailableView("All caught up", systemImage: "checkmark.circle",
                                               description: Text("Videos you start will appear here."))
                    } else {
                        ContentUnavailableView("No videos yet", systemImage: "play.rectangle")
                    }
                }
                .frame(maxHeight: .infinity)
            } else {
                List(selection: $model.selected) {
                    ForEach(visible) { video in
                        let isMissing = model.missing.contains(video.id)
                        NavigationLink(value: video.id) {
                            VideoRow(video: video, url: model.localURL(for: video), isMissing: isMissing)
                        }
                        .contextMenu { rowActions(for: video, isMissing: isMissing) }
                        .accessibilityHint(isMissing ? "Not on this Mac. Select it to re-import or remove it."
                                                     : "Select it to play. Rename and remove are in the Video menu.")
                    }
                }
                .listStyle(.sidebar)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let status = model.importing {
                    ImportProgressBar(status: status) { model.cancelImport() }
                }
                if let downloads = model.downloads { DownloadsBar(downloads: downloads) }
            }
        }
        .navigationTitle("Trice")
    }

    @ViewBuilder private var detail: some View {
        if model.isLoading {
            ProgressView("Opening library")
        } else if !model.isAvailable {
            ContentUnavailableView {
                Label("Library unavailable", systemImage: "exclamationmark.triangle")
            } description: {
                Text("Your saved files have been kept. Try opening the library again.")
            } actions: {
                Button("Try Again") { Task { await model.load() } }
            }
        } else if let video = selectedVideo {
            Group {
                if model.missing.contains(video.id) {
                    MissingVideoView(video: video, canChange: !model.isReadOnly,
                                     reimport: { reimport(video) }, remove: { removing = video })
                } else if let playback = model.playback, playback.videoID == video.id {
                    MacPlayerView(video: video, playback: playback)
                } else {
                    ProgressView()
                }
            }
            .id(video.id)
        } else if model.videos.isEmpty {
            ContentUnavailableView {
                Label("Make room for your favorites", systemImage: "play.rectangle")
            } description: {
                Text("Import a video, or drop one here, to watch it in Trice. The original stays where it is.")
            } actions: {
                Button("Import Videos…") { openImporter() }.disabled(!canImport)
                if model.downloads != nil {
                    Button("Download from YouTube…") { showDownload = true }.disabled(!canDownload)
                }
            }
        } else {
            ContentUnavailableView("Pick something to watch", systemImage: "play.rectangle.on.rectangle",
                                   description: Text("Your library, at your pace."))
        }
    }

    @ViewBuilder private func rowActions(for video: Video, isMissing: Bool) -> some View {
        if !model.isReadOnly {
            if isMissing {
                Button("Re-import…") { reimport(video) }.disabled(!canImport)
            }
            Button("Rename…") { renaming = video }
            Divider()
            Button("Remove from Library…", role: .destructive) { removing = video }
        }
    }

    /// The menu bar's actions for this window, unavailable while a sheet or dialog is open.
    private var menuActions: LibraryActions {
        guard !isPresenting else { return LibraryActions() }
        var actions = LibraryActions()
        if canImport { actions.importVideos = { openImporter() } }
        if canDownload { actions.downloadFromYouTube = { showDownload = true } }
        if let video = selectedVideo, !model.isReadOnly {
            actions.renameSelected = { renaming = video }
            actions.removeSelected = { removing = video }
            if canImport, model.missing.contains(video.id) { actions.reimportSelected = { reimport(video) } }
        }
        return actions
    }

    private func openImporter() {
        relinking = nil
        showImporter = true
    }

    private func reimport(_ video: Video) {
        relinking = video
        showImporter = true
    }

    /// Selects the video the window showed when it was closed, once the library is open.
    private func restoreSelection() {
        guard model.selected == nil, let id = UUID(uuidString: savedSelection),
              model.videos.contains(where: { $0.id == id }) else { return }
        model.selected = id
    }

    /// Finder can drag file reference URLs (`file:///.file/id=…`); the importer needs the path.
    private static func filePathURL(_ url: URL) -> URL {
        url.isFileURL ? ((url as NSURL).filePathURL ?? url) : url
    }
}

private struct DropHighlight: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 12)
            .strokeBorder(.tint, lineWidth: 3)
            .overlay {
                Label("Drop to import", systemImage: "square.and.arrow.down")
                    .font(.title3)
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
            }
            .padding(6)
            .allowsHitTesting(false)
    }
}

private struct RenameSheet: View {
    let video: Video
    @ObservedObject var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    /// Shown in the sheet: an alert from the window cannot appear over it.
    @State private var error: String?

    init(video: Video, model: LibraryModel) {
        self.video = video
        self.model = model
        _title = State(initialValue: video.title)
    }

    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.count <= 200
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename Video").font(.headline)
            TextField("Video name", text: $title)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("rename-field")
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Rename") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func save() {
        guard canSave else { return }
        Task {
            error = await model.rename(video, to: title)
            if error == nil { dismiss() }
        }
    }
}
