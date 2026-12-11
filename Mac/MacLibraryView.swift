import AVFoundation
import SwiftUI
import TriceCore
import UniformTypeIdentifiers

/// The Mac window: All, Continue Watching, Unfiled and the folders in the sidebar, the chosen
/// list in the middle and the player on the right. A click selects, ⌘-click and ⇧-click select
/// several; Play, a double-click, Return or Space plays, and what plays stays in the player while
/// the lists are browsed.
struct MacLibraryView: View {
    @ObservedObject var model: LibraryModel
    @Bindable var state: LibraryWindowState
    /// Restored with the window, like its size and position.
    @SceneStorage("selectedVideo") private var savedNowPlaying = ""
    @SceneStorage("selectedScope") private var savedScope = LibraryScope.all.key

    private var currentScope: LibraryScope { state.scope ?? .all }
    private var visible: [Video] { model.items(in: currentScope, search: state.search) }
    private var selectedVideos: [Video] { visible.filter { state.selection.contains($0.id) } }
    private var nowPlayingVideo: Video? { model.videos.first { $0.id == model.nowPlaying } }
    /// Where imports and downloads go: the folder on screen, else Unfiled.
    private var destination: UUID? { currentScope.folderID }
    private var canImport: Bool { model.isAvailable && !model.isReadOnly && model.importing == nil }
    private var canDownload: Bool { model.downloads != nil && !model.isReadOnly }
    private var canChange: Bool { model.isAvailable && !model.isReadOnly }
    private var isPresenting: Bool {
        state.showDownload || state.renaming != nil || state.removing != nil || state.folderSheet != nil || state.deletingFolder != nil
            || model.problem != nil
    }

    var body: some View {
        withDialogs(windowContent)
            .focusedSceneValue(\.libraryActions, menuActions)
            .onChange(of: model.nowPlaying) { _, id in savedNowPlaying = id?.uuidString ?? "" }
            .onChange(of: state.scope) { _, scope in
                savedScope = (scope ?? .all).key
                state.selection = []
            }
            .onChange(of: model.folders) { _, folders in
                // The folder on screen was deleted.
                if let id = state.scope?.folderID, !folders.contains(where: { $0.id == id }) { state.scope = .all }
            }
            .onChange(of: model.isLoading) { _, isLoading in if !isLoading { restoreState() } }
    }

    /// The split view; in full screen with something in the player, the player alone. A split view
    /// with three columns can't hide its first two on the Mac (`.detailOnly` leaves them), so full
    /// screen shows the player instead of it.
    private var windowContent: some View {
        Group {
            if state.isFullScreen, let video = nowPlayingVideo, !model.missing.contains(video.id) {
                MacPlayerView(model: model, playback: model.playback, video: video)
            } else {
                splitView
            }
        }
        .background(LibraryWindowMarker())
        .toolbar(state.isFullScreen && model.nowPlaying != nil ? .hidden : .automatic, for: .windowToolbar)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { note in
            guard (note.object as? NSWindow)?.identifier == LibraryWindowState.windowIdentifier else { return }
            state.isFullScreen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { note in
            guard (note.object as? NSWindow)?.identifier == LibraryWindowState.windowIdentifier else { return }
            state.isFullScreen = false
        }
    }

    private var splitView: some View {
        NavigationSplitView(columnVisibility: $state.columns) {
            sidebar
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 320)
        } content: {
            itemList
                .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 560)
        } detail: {
            detail
        }
        .searchable(text: $state.search, placement: .sidebar, prompt: "Find in \(model.title(of: currentScope))")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if model.downloads != nil {
                    Button("Download from YouTube", systemImage: "arrow.down.circle") { openDownload() }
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
            drop(urls, on: currentScope)
        } isTargeted: { targeted in
            state.isDropTargeted = targeted && canImport
        }
        .overlay { if state.isDropTargeted, state.dropTarget == nil { DropHighlight() } }
    }

    private func withDialogs(_ content: some View) -> some View {
        content
        .sheet(item: $state.renaming) { video in RenameSheet(video: video, model: model) }
        .sheet(item: $state.folderSheet) { sheet in
            FolderEditor(draft: sheet, model: model) { folder in
                // A folder made with New Folder opens; one made to move items into stays put.
                if case let .create(items) = sheet.purpose, items.isEmpty { state.scope = .folder(folder.id) }
            }
        }
        .sheet(isPresented: $state.showDownload) {
            if let downloads = model.downloads {
                DownloadSheet(downloads: downloads, folders: model.folders)
            }
        }
        .confirmationDialog(state.removing.map(removalTitle) ?? "", isPresented: Binding(
            get: { state.removing != nil }, set: { if !$0 { state.removing = nil } }
        ), titleVisibility: .visible, presenting: state.removing) { removal in
            Button(removalButton(removal), role: .destructive) {
                state.selection.subtract(removal.ids)
                Task { await model.remove(removal.ids) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { removal in
            Text(removalMessage(removal))
        }
        .confirmationDialog(state.deletingFolder.map { "Delete the folder “\($0.name)”?" } ?? "", isPresented: Binding(
            get: { state.deletingFolder != nil }, set: { if !$0 { state.deletingFolder = nil } }
        ), titleVisibility: .visible, presenting: state.deletingFolder) { folder in
            let count = model.count(in: .folder(folder.id))
            Button(count == 0 ? "Delete Folder" : "Delete Folder, Keep Items") {
                Task { await model.deleteFolder(folder, deletingItems: false) }
            }
            if count > 0 {
                Button(count == 1 ? "Delete Folder and Its Item" : "Delete Folder and Its \(count) Items", role: .destructive) {
                    Task { await model.deleteFolder(folder, deletingItems: true) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { folder in
            Text(deletionMessage(folder))
        }
        .alert("Something needs attention", isPresented: Binding(
            get: { model.problem != nil }, set: { if !$0 { model.problem = nil } }
        )) { Button("OK") { model.problem = nil } } message: { Text(model.problem ?? "") }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: $state.scope) {
            Section {
                scopeRow(.all)
                scopeRow(.continueWatching)
                scopeRow(.unfiled)
            }
            Section("Folders") {
                ForEach(model.folders) { folder in
                    scopeRow(.folder(folder.id))
                        .contextMenu {
                            if canChange {
                                Button("Edit Folder…") { state.folderSheet = FolderDraft(.edit(folder)) }
                                Divider()
                                Button("Delete Folder…", role: .destructive) { state.deletingFolder = folder }
                            }
                        }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Button { state.folderSheet = FolderDraft(.create(moving: [])) } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.borderless)
                .disabled(!canChange)
                .help("Make a folder for music or videos (⇧⌘N)")
                .accessibilityIdentifier("new-folder")
                Spacer()
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
        }
        .navigationTitle("Trice")
    }

    /// A list in the sidebar. Items dragged onto Unfiled or a folder move there; files dropped on
    /// it are imported into it.
    private func scopeRow(_ scope: LibraryScope) -> some View {
        ScopeLabel(title: model.title(of: scope), systemImage: model.systemImage(of: scope), count: model.count(in: scope))
            .overlay {
                if state.dropTarget == scope {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(.tint, lineWidth: 2).padding(-3)
                }
            }
            .onDrop(of: [.url, .fileURL], isTargeted: Binding(
                get: { state.dropTarget == scope },
                set: { targeted in
                    if targeted { state.dropTarget = scope } else if state.dropTarget == scope { state.dropTarget = nil }
                })) { providers in
                    loadURLs(from: providers) { urls in _ = drop(urls, on: scope) }
                    return !providers.isEmpty
                }
            .accessibilityIdentifier(model.identifier(of: scope))
            .tag(scope)
    }

    // MARK: List

    private var itemList: some View {
        let items = visible
        return VStack(spacing: 0) {
            if model.isReadOnly {
                Label("This library was saved by a newer version of Trice. You can watch your videos; "
                      + "update Trice to import, rename or remove them, or to save progress.", systemImage: "lock")
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 8)
            }
            if let hint = model.sortingHintFolder, currentScope == .folder(hint) {
                SortingHint { model.dismissSortingHint() }
            }
            if model.isLoading || !model.isAvailable {
                Spacer()
            } else if items.isEmpty {
                ScopeEmptyView(scope: currentScope, title: model.title(of: currentScope),
                               libraryIsEmpty: model.videos.isEmpty, search: state.search, canAdd: canImport,
                               importFiles: openImporter,
                               download: model.downloads == nil ? nil : { openDownload() })
                    .frame(maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List(selection: $state.selection) {
                        ForEach(items) { video in
                            VideoRow(video: video, url: model.localURL(for: video), artwork: model.artworkURL(for: video),
                                     isMissing: model.missing.contains(video.id), isPlaying: model.nowPlaying == video.id,
                                     folderName: folderName(of: video))
                                // The list's own dragging, which keeps clicks selecting; a drag of a selected row carries
                                // the whole selection.
                                .itemProvider { NSItemProvider(object: ItemDrag.url(for: dragged(video.id, among: items)) as NSURL) }
                                .accessibilityIdentifier("item-" + video.title)
                        }
                    }
                    .contextMenu(forSelectionType: UUID.self) { ids in
                        itemMenu(ids)
                    } primaryAction: { ids in
                        play(ids)
                    }
                    .onDeleteCommand { if canChange, !state.selection.isEmpty { state.removing = ItemSet(state.selection) } }
                    .onChange(of: state.reveal) { _, id in
                        guard let id else { return }
                        withAnimation { proxy.scrollTo(id, anchor: .center) }
                        state.reveal = nil
                    }
                    .accessibilityIdentifier("item-list")
                }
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
        .navigationTitle(model.title(of: currentScope))
        .toolbar {
            ToolbarItem { SortMenu(model: model, scope: currentScope) }
        }
    }

    /// The folder of each item, in the lists that show several folders.
    private func folderName(of video: Video) -> String? {
        switch currentScope {
        case .all, .continueWatching: model.folder(video.folderID)?.name ?? "Unfiled"
        case .unfiled, .folder: nil
        }
    }

    /// A drag from a selected row carries the whole state.selection, in the list's order.
    private func dragged(_ id: UUID, among items: [Video]) -> [UUID] {
        state.selection.contains(id) ? items.filter { state.selection.contains($0.id) }.map(\.id) : [id]
    }

    @ViewBuilder private func itemMenu(_ ids: Set<UUID>) -> some View {
        let videos = visible.filter { ids.contains($0.id) }
        if let first = videos.first {
            Button("Play") { play(ids) }
            if canChange {
                Menu("Move to") { moveItems(ids) }
                if videos.count == 1 {
                    Button("Rename…") { state.renaming = first }
                    if model.missing.contains(first.id) {
                        Button("Re-import…") { reimport(first) }.disabled(!canImport)
                    }
                }
                Divider()
                Button(videos.count == 1 ? "Remove from Library…" : "Remove \(videos.count) Items from Library…",
                       role: .destructive) { state.removing = ItemSet(ids) }
            }
        }
    }

    private func moveItems(_ ids: Set<UUID>) -> some View {
        MoveMenuItems(folders: model.folders, current: model.sharedFolder(of: ids),
                      move: { target in Task { await model.move(ids, to: target) } },
                      newFolder: { state.folderSheet = FolderDraft(.create(moving: ids)) })
    }

    // MARK: Detail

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
        } else if let video = nowPlayingVideo {
            if model.missing.contains(video.id) {
                MissingVideoView(video: video, canChange: canChange,
                                 reimport: { reimport(video) }, remove: { state.removing = ItemSet([video.id]) })
            } else {
                // Not rebuilt for the next item, so full screen and Picture in Picture carry over.
                MacPlayerView(model: model, playback: model.playback, video: video)
            }
        } else if state.selection.count == 1, let video = selectedVideos.first {
            if model.missing.contains(video.id) {
                MissingVideoView(video: video, canChange: canChange,
                                 reimport: { reimport(video) }, remove: { state.removing = ItemSet([video.id]) })
            } else {
                ItemPreview(video: video, url: model.localURL(for: video), artwork: model.artworkURL(for: video),
                            folderName: model.folder(video.folderID)?.name ?? "Unfiled") { play([video.id]) }
                    .id(video.id)
            }
        } else if state.selection.count > 1 {
            ContentUnavailableView {
                Label("\(state.selection.count) items selected", systemImage: "square.stack.3d.up")
            } description: {
                Text("Drag them onto a folder in the sidebar, or move or remove them all at once.")
            } actions: {
                if canChange {
                    Menu("Move to") { moveItems(state.selection) }.fixedSize()
                    Button("Remove from Library…", role: .destructive) { state.removing = ItemSet(state.selection) }
                }
            }
        } else {
            ContentUnavailableView("Nothing playing", systemImage: "play.rectangle.on.rectangle",
                                   description: Text("Double-click an item to play it, or select it and press Return."))
        }
    }

    // MARK: Actions

    /// The menu bar's actions for this window, unavailable while a sheet or dialog is open.
    private var menuActions: LibraryActions {
        guard !isPresenting, model.isAvailable else { return LibraryActions() }
        var actions = LibraryActions()
        actions.find = { SearchField.focus(in: NSApp.keyWindow) }
        if canImport { actions.importFiles = { openImporter() } }
        if canDownload { actions.downloadFromYouTube = { openDownload() } }
        actions.folders = model.folders
        actions.order = Binding(get: { model.order(for: currentScope) }, set: { model.setOrder($0, for: currentScope) })
        if canChange { actions.newFolder = { state.folderSheet = FolderDraft(.create(moving: [])) } }
        let ids = state.selection
        // Return plays Up Next's item at once while it shows.
        if model.upNext != nil { actions.playSelected = { model.playUpNext() } }
        guard !ids.isEmpty else { return actions }
        if model.upNext == nil { actions.playSelected = { play(ids) } }
        if canChange {
            actions.removeSelected = { state.removing = ItemSet(ids) }
            actions.moveSelected = { target in Task { await model.move(ids, to: target) } }
            actions.moveSelectedToNewFolder = { state.folderSheet = FolderDraft(.create(moving: ids)) }
            actions.selectionFolder = model.sharedFolder(of: ids)
            if ids.count == 1, let video = selectedVideos.first {
                actions.renameSelected = { state.renaming = video }
                if canImport, model.missing.contains(video.id) { actions.reimportSelected = { reimport(video) } }
            }
        }
        return actions
    }

    /// Plays the first of `ids` in the list's order, with the list on screen as the queue. One
    /// that is not on this Mac opens with Re-import and Remove.
    private func play(_ ids: Set<UUID>) {
        let items = visible
        guard let first = items.first(where: { ids.contains($0.id) }) else { return }
        model.play(first.id, in: currentScope, visible: items)
    }

    private func openImporter() { runImporter(replacing: nil) }

    /// Opens the YouTube sheet, set to download into the folder on screen.
    private func openDownload() {
        model.downloads?.prepare(destination: destination, kind: model.folder(destination)?.kind)
        state.showDownload = true
    }

    private func reimport(_ video: Video) { runImporter(replacing: video) }

    private func runImporter(replacing target: Video?) {
        #if DEBUG
        if LibraryModel.usesStandInImports {
            model.importStandInClip(into: target == nil ? destination : nil, replacing: target)
            return
        }
        #endif
        ImportPanel.run(folders: model.folders, destination: destination, allowsMultipleSelection: target == nil,
                        showsDestination: target == nil) { urls, folderID in
            guard !urls.isEmpty else { return }
            model.startImport(urls, into: folderID, replacing: target)
        }
    }

    /// Items dragged from a list move to `target`'s folder; files dropped from Finder are imported
    /// into it (All and Continue Watching import into Unfiled and take no items).
    private func drop(_ urls: [URL], on target: LibraryScope) -> Bool {
        state.dropTarget = nil
        let ids = urls.compactMap(ItemDrag.ids(in:)).flatMap { $0 }
        if !ids.isEmpty {
            guard canChange else { return false }
            switch target {
            case .unfiled: Task { await model.move(Set(ids), to: nil) }
            case let .folder(id): Task { await model.move(Set(ids), to: id) }
            case .all, .continueWatching: return false
            }
            return true
        }
        let files = urls.filter(\.isFileURL).map(Self.filePathURL)
        guard canImport, !files.isEmpty else { return false }
        model.startImport(files, into: target.folderID)
        return true
    }

    /// Reads the URLs a drop carries: library items dragged from a list, or files from Finder.
    private func loadURLs(from providers: [NSItemProvider], then handle: @escaping @MainActor ([URL]) -> Void) {
        let group = DispatchGroup()
        let collected = URLCollector()
        for provider in providers where provider.canLoadObject(ofClass: NSURL.self) {
            group.enter()
            _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
                if let url = object as? URL { collected.add(url) }
                group.leave()
            }
        }
        group.notify(queue: .main) { MainActor.assumeIsolated { handle(collected.urls) } }
    }

    /// Opens the list and the item the window showed when it was closed, once the library is open.
    /// The item comes back paused where it stopped.
    private func restoreState() {
        if let saved = LibraryScope(key: savedScope), saved.folderID == nil || model.folder(saved.folderID) != nil {
            state.scope = saved
        }
        guard model.nowPlaying == nil, let id = UUID(uuidString: savedNowPlaying),
              model.videos.contains(where: { $0.id == id }) else { return }
        model.open(id, in: currentScope)
    }

    private func removalMessage(_ removal: ItemSet) -> String {
        removal.ids.count == 1
            ? "This removes Trice’s copy and its playback progress. Your original file stays where it is."
            : "This removes Trice’s copies and their playback progress. Your original files stay where they are."
    }

    private func deletionMessage(_ folder: Folder) -> String {
        let count = model.count(in: .folder(folder.id))
        guard count > 0 else { return "The folder is empty." }
        let items = count == 1 ? "Its item moves" : "Its \(count) items move"
        return items + " to Unfiled, unless you delete " + (count == 1 ? "it" : "them")
            + " too. Deleting removes Trice’s copies and their progress; your original files stay where they are."
    }

    private func removalTitle(_ removal: ItemSet) -> String {
        removal.ids.count == 1 ? "Remove this video?" : "Remove \(removal.ids.count) items?"
    }

    private func removalButton(_ removal: ItemSet) -> String {
        guard removal.ids.count == 1, let id = removal.ids.first, let video = model.videos.first(where: { $0.id == id }) else {
            return "Remove \(removal.ids.count) Items"
        }
        return "Remove “\(video.title)”"
    }

    /// Finder can drag file reference URLs (`file:///.file/id=…`); the importer needs the path.
    private static func filePathURL(_ url: URL) -> URL {
        url.isFileURL ? ((url as NSURL).filePathURL ?? url) : url
    }
}

/// What the library window shows and asks: the list chosen in the sidebar, the selection, the
/// search, and the sheet or dialog that is open. The app keeps it, so it outlasts the window.
@Observable @MainActor
final class LibraryWindowState {
    static let windowIdentifier = NSUserInterfaceItemIdentifier("trice-library")

    var scope: LibraryScope? = .all
    /// Which of the sidebar and the list show. In full screen the window shows the player alone.
    var columns = NavigationSplitViewVisibility.all
    var isFullScreen = false
    var isMiniPlayerOpen = false
    /// An item to scroll to in the list, for Go to Current Item.
    var reveal: UUID?
    var selection = Set<UUID>()
    var search = ""
    var renaming: Video?
    var removing: ItemSet?
    var folderSheet: FolderDraft?
    var deletingFolder: Folder?
    var showDownload = false
    var isDropTargeted = false
    /// The sidebar row a drag is over.
    var dropTarget: LibraryScope?
}

/// The URLs of a drop, collected from the item providers' callbacks.
private final class URLCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var collected: [URL] = []

    var urls: [URL] { lock.withLock { collected } }

    func add(_ url: URL) { lock.withLock { collected.append(url) } }
}

/// Names the library's window, so that full screen and Esc know it from the mini player.
private struct LibraryWindowMarker: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Marker() }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class Marker: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.identifier = LibraryWindowState.windowIdentifier
        }
    }
}

/// Finds the window's search field, for ⌘F. SwiftUI's `searchFocused` needs macOS 15.
@MainActor
enum SearchField {
    static func focus(in window: NSWindow?) {
        guard let window else { return }
        let toolbarField = window.toolbar?.items.lazy.compactMap { ($0 as? NSSearchToolbarItem)?.searchField }.first
        guard let field = find(in: window.contentView) ?? toolbarField else { return }
        window.makeFirstResponder(field)
    }

    private static func find(in view: NSView?) -> NSSearchField? {
        guard let view else { return nil }
        if let field = view as? NSSearchField { return field }
        for subview in view.subviews {
            if let field = find(in: subview) { return field }
        }
        return nil
    }
}

/// The selected item while nothing plays: its picture, name and length, and Play.
private struct ItemPreview: View {
    let video: Video
    let url: URL?
    let artwork: URL?
    let folderName: String
    let play: () -> Void
    @ViewState private var thumbnail: CGImage?

    var body: some View {
        VStack(spacing: 14) {
            Group {
                if artwork != nil || video.isAudio {
                    ArtworkThumbnail(url: artwork, placeholder: video.isAudio ? "music.note" : "film")
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12).fill(.indigo.opacity(0.12))
                        if let thumbnail {
                            Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
                        } else {
                            Image(systemName: "play.rectangle").font(.largeTitle).foregroundStyle(.indigo)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
            .frame(maxWidth: 420).aspectRatio(video.isAudio ? 1 : 16 / 9, contentMode: .fit)
            .accessibilityHidden(true)
            Text(video.title).font(.title2.bold()).multilineTextAlignment(.center).lineLimit(3)
            Text(([video.channel, folderName, Duration.seconds(video.duration).formatted(.time(pattern: .hourMinuteSecond))]
                    as [String?]).compactMap { $0 }.joined(separator: " · "))
                .foregroundStyle(.secondary)
            Button(action: play) {
                Label(video.position > 0
                      ? "Resume at \(Duration.seconds(video.position).formatted(.time(pattern: .hourMinuteSecond)))"
                      : "Play", systemImage: "play.fill")
                    .padding(.horizontal, 8)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .accessibilityIdentifier("play-selected")
            Text("Or press Return or Space. Double-click an item in the list to play it straight away.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: video.id) {
            guard let url, artwork == nil, !video.isAudio else { return }
            // A frame a tenth of the way in: the first one is often black.
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 840, height: 472)
            let time = CMTime(seconds: video.duration / 10, preferredTimescale: 600)
            if let frame = try? await generator.image(at: time), !Task.isCancelled { thumbnail = frame.image }
        }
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
    @ViewState private var title: String
    /// Shown in the sheet: an alert from the window cannot appear over it.
    @ViewState private var error: String?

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
