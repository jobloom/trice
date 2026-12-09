import SwiftUI
import TriceCore
import UniformTypeIdentifiers

/// The iPhone and iPad library: All, Continue Watching, Unfiled and the folders, then the chosen
/// list, then the player. A tap plays an item; Select picks several to move or remove. An iPhone
/// opens on All, with the folders one step back.
struct LibraryView: View {
    @ObservedObject var model: LibraryModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var scope: LibraryScope? = .all
    /// All three columns where they fit, so the folders are one tap away on an iPad.
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var compactColumn = NavigationSplitViewColumn.content
    @State private var selection = Set<UUID>()
    @State private var editMode = EditMode.inactive
    @State private var search = ""
    @State private var showImporter = false
    /// Set while the file picker chooses a new copy for a video that is not on this device.
    @State private var relinking: Video?
    /// The folder the file picker's files go into.
    @State private var importDestination: UUID?
    @State private var renaming: Video?
    @State private var removing: ItemSet?
    @State private var moving: ItemSet?
    /// Items Move to's New Folder… makes a folder for, once the move sheet has closed.
    @State private var newFolderItems: Set<UUID>?
    @State private var folderDraft: FolderDraft?
    @State private var deletingFolder: Folder?
    @State private var showDownload = false

    private var currentScope: LibraryScope { scope ?? .all }
    private var visible: [Video] { model.items(in: currentScope, search: search) }
    private var nowPlayingVideo: Video? { model.videos.first { $0.id == model.nowPlaying } }
    private var canChange: Bool { model.isAvailable && !model.isReadOnly }
    /// On an iPhone the search field stays at the top of the list: at the bottom, where iOS puts it
    /// by default, the mini player of what plays covers it.
    private var searchPlacement: SearchFieldPlacement {
        sizeClass == .compact ? .navigationBarDrawer(displayMode: .always) : .automatic
    }
    private var canImport: Bool { canChange && model.importing == nil }

    var body: some View {
        withDialogs(splitView)
            .onChange(of: scope) { _, _ in
                selection = []
                editMode = .inactive
            }
            .onChange(of: model.folders) { _, folders in
                // The folder on screen was deleted.
                if let id = scope?.folderID, !folders.contains(where: { $0.id == id }) { scope = .all }
            }
            .onChange(of: model.nowPlaying) { _, id in
                // Playing, also from Picture in Picture, shows the player on an iPhone.
                if id != nil, sizeClass == .compact { compactColumn = .detail }
            }

    }

    private var splitView: some View {
        NavigationSplitView(columnVisibility: $columns, preferredCompactColumn: $compactColumn) {
            sidebar
        } content: {
            itemList
        } detail: {
            detail
        }
        // On an iPhone, what plays stays at the bottom of the lists: music plays on, a video waits.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if sizeClass == .compact, compactColumn != .detail, let video = nowPlayingVideo,
               model.playback.videoID == video.id {
                MiniPlayerBar(model: model, playback: model.playback, video: video) { compactColumn = .detail }
            }
        }
    }

    private func withDialogs(_ content: some View) -> some View {
        content
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.movie, .audio],
                          allowsMultipleSelection: relinking == nil) { result in
                switch result {
                case .success(let urls):
                    model.startImport(urls, into: importDestination, replacing: relinking)
                    relinking = nil
                case .failure(let error):
                    if (error as NSError).code != NSUserCancelledError { model.problem = error.localizedDescription }
                }
            }
            .sheet(item: $renaming) { video in RenameVideo(video: video, model: model) }
            .sheet(item: $folderDraft) { draft in
                FolderEditor(draft: draft, model: model) { folder in
                    // A folder made with New Folder opens; one made to move items into stays put.
                    if case let .create(items) = draft.purpose, items.isEmpty { scope = .folder(folder.id) }
                }
            }
            .sheet(item: $moving, onDismiss: {
                guard let items = newFolderItems else { return }
                newFolderItems = nil
                folderDraft = FolderDraft(.create(moving: items))
            }) { request in
                MoveSheet(items: request.ids, model: model) {
                    newFolderItems = request.ids
                    moving = nil
                } moved: {
                    selection = []
                    editMode = .inactive
                }
            }
            .sheet(isPresented: $showDownload) {
                if let downloads = model.downloads { DownloadSheet(downloads: downloads, folders: model.folders) }
            }
            .confirmationDialog(removing.map { $0.ids.count == 1 ? "Remove this video?" : "Remove \($0.ids.count) items?" } ?? "",
                                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                                titleVisibility: .visible, presenting: removing) { request in
                Button(request.ids.count == 1 ? "Remove from library" : "Remove \(request.ids.count) items",
                       role: .destructive) {
                    selection.subtract(request.ids)
                    Task { await model.remove(request.ids) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { request in
                Text(request.ids.count == 1
                     ? "This removes Trice’s copy and its playback progress. Your original file stays in Files."
                     : "This removes Trice’s copies and their playback progress. Your original files stay in Files.")
            }
            .confirmationDialog(deletingFolder.map { "Delete the folder “\($0.name)”?" } ?? "",
                                isPresented: Binding(get: { deletingFolder != nil }, set: { if !$0 { deletingFolder = nil } }),
                                titleVisibility: .visible, presenting: deletingFolder) { folder in
                let count = model.count(in: .folder(folder.id))
                Button(count == 0 ? "Delete folder" : "Delete folder, keep items") {
                    Task { await model.deleteFolder(folder, deletingItems: false) }
                }
                if count > 0 {
                    Button(count == 1 ? "Delete folder and its item" : "Delete folder and its \(count) items",
                           role: .destructive) {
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
        List(selection: $scope) {
            Section {
                scopeRow(.all)
                scopeRow(.continueWatching)
                scopeRow(.unfiled)
            }
            Section("Folders") {
                ForEach(model.folders) { folder in
                    scopeRow(.folder(folder.id))
                        .swipeActions {
                            if canChange {
                                // Not .destructive: that role animates the row away before Delete is confirmed.
                                Button("Delete", systemImage: "trash") { deletingFolder = folder }.tint(.red)
                                Button("Edit", systemImage: "pencil") { folderDraft = FolderDraft(.edit(folder)) }
                            }
                        }
                        .contextMenu {
                            if canChange {
                                Button("Edit folder", systemImage: "pencil") { folderDraft = FolderDraft(.edit(folder)) }
                                Button("Delete folder", systemImage: "trash", role: .destructive) { deletingFolder = folder }
                            }
                        }
                }
                if model.folders.isEmpty, model.isAvailable {
                    Text("Make folders to keep music and videos apart.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Trice")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("New Folder", systemImage: "folder.badge.plus") { folderDraft = FolderDraft(.create(moving: [])) }
                    .disabled(!canChange)
                    .accessibilityIdentifier("new-folder")
            }
        }
    }

    private func scopeRow(_ scope: LibraryScope) -> some View {
        ScopeLabel(title: model.title(of: scope), systemImage: model.systemImage(of: scope), count: model.count(in: scope))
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
                    .padding(.horizontal).padding(.vertical, 8)
            }
            if let hint = model.sortingHintFolder, currentScope == .folder(hint) {
                SortingHint { model.dismissSortingHint() }
            }
            if model.isLoading {
                ProgressView("Opening library").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !model.isAvailable {
                ContentUnavailableView {
                    Label("Library unavailable", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("Your saved files have been kept. Try opening the library again.")
                } actions: {
                    Button("Try again") { Task { await model.load() } }
                }
            } else if items.isEmpty {
                ScopeEmptyView(scope: currentScope, title: model.title(of: currentScope),
                               libraryIsEmpty: model.videos.isEmpty, search: search, canAdd: canImport,
                               importFiles: { importFiles(into: currentScope.folderID) },
                               download: model.downloads == nil ? nil : { openDownload() })
                    .frame(maxHeight: .infinity)
            } else {
                List(selection: $selection) {
                    ForEach(items) { video in
                        VideoRow(video: video, url: model.localURL(for: video), artwork: model.artworkURL(for: video),
                                 isMissing: model.missing.contains(video.id), isPlaying: model.nowPlaying == video.id,
                                 folderName: folderName(of: video))
                            .swipeActions {
                                if canChange {
                                    // Not .destructive: that role animates the row away before Remove is confirmed.
                                    Button("Remove", systemImage: "trash") { removing = ItemSet([video.id]) }.tint(.red)
                                    Button("Move", systemImage: "folder") { moving = ItemSet([video.id]) }.tint(.indigo)
                                }
                            }
                            .accessibilityIdentifier("item-" + video.title)
                            .accessibilityHint(model.missing.contains(video.id)
                                               ? "Not on this device. Open it to re-import or remove it."
                                               : "Plays the video. More actions include move, rename and remove.")
                    }
                }
                .listStyle(.plain)
                .contextMenu(forSelectionType: UUID.self) { ids in
                    itemMenu(ids)
                } primaryAction: { ids in
                    play(ids)
                }
                .environment(\.editMode, $editMode)
            }
            if let status = model.importing {
                ImportProgressBar(status: status) { model.cancelImport() }
            }
            if let downloads = model.downloads { DownloadsBar(downloads: downloads) }
        }
        .navigationTitle(model.title(of: currentScope))
        .searchable(text: $search, placement: searchPlacement, prompt: "Find in \(model.title(of: currentScope))")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if model.downloads != nil {
                    Button("Download from YouTube", systemImage: "arrow.down.circle") { openDownload() }
                        .disabled(!canChange)
                        .accessibilityIdentifier("download-video")
                }
                importMenu
            }
            ToolbarItemGroup(placement: .secondaryAction) {
                SortMenu(model: model, scope: currentScope)
                if !visible.isEmpty, canChange {
                    Button(editMode.isEditing ? "Done" : "Select", systemImage: "checkmark.circle") {
                        withAnimation {
                            editMode = editMode.isEditing ? .inactive : .active
                            selection = []
                        }
                    }
                    .accessibilityIdentifier("select-items")
                }
            }
            if editMode.isEditing {
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("Move") { moving = ItemSet(selection) }
                        .disabled(selection.isEmpty)
                        .accessibilityIdentifier("move-selected")
                    Spacer()
                    Text(selection.count == 1 ? "1 selected" : "\(selection.count) selected").font(.footnote)
                    Spacer()
                    Button("Remove", role: .destructive) { removing = ItemSet(selection) }
                        .disabled(selection.isEmpty)
                }
            }
        }
    }

    /// Imports into the folder on screen; a long press offers the other folders.
    private var importMenu: some View {
        Menu {
            Button("Import into Unfiled", systemImage: "tray") { importFiles(into: nil) }
            ForEach(model.folders) { folder in
                Button("Import into “\(folder.name)”", systemImage: folder.systemImage) { importFiles(into: folder.id) }
            }
        } label: {
            Label("Import video", systemImage: "plus")
        } primaryAction: {
            importFiles(into: currentScope.folderID)
        }
        .disabled(!canImport)
        .accessibilityIdentifier("import-video")
    }

    @ViewBuilder private func itemMenu(_ ids: Set<UUID>) -> some View {
        let videos = visible.filter { ids.contains($0.id) }
        if let first = videos.first {
            Button("Play", systemImage: "play.fill") { play(ids) }
            if canChange {
                Button("Move to…", systemImage: "folder") { moving = ItemSet(ids) }
                if videos.count == 1 {
                    Button("Rename", systemImage: "pencil") { renaming = first }
                    if model.missing.contains(first.id) {
                        Button("Re-import…", systemImage: "square.and.arrow.down") { reimport(first) }
                    }
                }
                Button(videos.count == 1 ? "Remove from library" : "Remove \(videos.count) items",
                       systemImage: "trash", role: .destructive) { removing = ItemSet(ids) }
            }
        }
    }

    /// The folder of each item, in the lists that show several folders.
    private func folderName(of video: Video) -> String? {
        switch currentScope {
        case .all, .continueWatching: model.folder(video.folderID)?.name ?? "Unfiled"
        case .unfiled, .folder: nil
        }
    }

    // MARK: Detail

    @ViewBuilder private var detail: some View {
        if let video = nowPlayingVideo {
            Group {
                if model.missing.contains(video.id) {
                    MissingVideoView(video: video, canChange: canChange,
                                     reimport: { reimport(video) }, remove: { removing = ItemSet([video.id]) })
                } else {
                    // Not rebuilt for the next item, so Picture in Picture carries over.
                    PlayerScreen(model: model, playback: model.playback, video: video)
                }
            }
            .toolbar {
                if canChange {
                    Menu("Video actions", systemImage: "ellipsis.circle") {
                        Button("Move to…", systemImage: "folder") { moving = ItemSet([video.id]) }
                        Button("Rename", systemImage: "pencil") { renaming = video }
                        Button("Remove from library", systemImage: "trash", role: .destructive) {
                            removing = ItemSet([video.id])
                        }
                    }
                }
            }
        } else {
            ContentUnavailableView("Pick something to watch", systemImage: "play.rectangle.on.rectangle",
                                   description: Text("Your library, at your pace."))
        }
    }

    // MARK: Actions

    /// Plays the first of `ids` in the list's order, and on an iPhone shows the player.
    private func play(_ ids: Set<UUID>) {
        let items = visible
        guard let first = items.first(where: { ids.contains($0.id) }) else { return }
        model.play(first.id, in: currentScope, visible: items)
        if sizeClass == .compact { compactColumn = .detail }
    }

    private func importFiles(into folderID: UUID?) {
        #if DEBUG
        if LibraryModel.usesStandInImports {
            model.importStandInClip(into: folderID)
            return
        }
        #endif
        relinking = nil
        importDestination = folderID
        showImporter = true
    }

    private func reimport(_ video: Video) {
        #if DEBUG
        if LibraryModel.usesStandInImports {
            model.importStandInClip(into: nil, replacing: video)
            return
        }
        #endif
        relinking = video
        importDestination = nil
        showImporter = true
    }

    /// Opens the YouTube sheet, set to download into the folder on screen.
    private func openDownload() {
        model.downloads?.prepare(destination: currentScope.folderID, kind: model.folder(currentScope.folderID)?.kind)
        showDownload = true
    }

    private func deletionMessage(_ folder: Folder) -> String {
        let count = model.count(in: .folder(folder.id))
        guard count > 0 else { return "The folder is empty." }
        let items = count == 1 ? "Its item moves" : "Its \(count) items move"
        return items + " to Unfiled, unless you delete " + (count == 1 ? "it" : "them")
            + " too. Deleting removes Trice’s copies and their progress; your original files stay in Files."
    }
}

/// Where to move items: Unfiled or a folder, or a new folder.
private struct MoveSheet: View {
    let items: Set<UUID>
    @ObservedObject var model: LibraryModel
    /// Closes this sheet so a new folder can be made for the items.
    let newFolder: () -> Void
    let moved: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let current = model.sharedFolder(of: items)
        NavigationStack {
            List {
                Button { move(to: nil) } label: { Label("Unfiled", systemImage: "tray") }
                    .disabled(current == .some(nil))
                Section("Folders") {
                    ForEach(model.folders) { folder in
                        Button { move(to: folder.id) } label: {
                            Label(folder.name, systemImage: folder.systemImage)
                        }
                        .disabled(current == .some(folder.id))
                        .accessibilityIdentifier("move-to-\(folder.name)")
                    }
                    Button(action: newFolder) { Label("New Folder…", systemImage: "folder.badge.plus") }
                }
            }
            .navigationTitle(items.count == 1 ? "Move to" : "Move \(items.count) items to")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func move(to folder: UUID?) {
        Task { await model.move(items, to: folder) }
        moved()
        dismiss()
    }
}

private struct RenameVideo: View {
    let video: Video
    @ObservedObject var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    /// Shown in the sheet: an alert from the library screen cannot appear over it.
    @State private var error: String?

    init(video: Video, model: LibraryModel) {
        self.video = video
        self.model = model
        _title = State(initialValue: video.title)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Video name", text: $title)
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            }
                .navigationTitle("Rename video")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            Task {
                                error = await model.rename(video, to: title)
                                if error == nil { dismiss() }
                            }
                        }
                            .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || title.count > 200)
                    }
                }
        }
        .presentationDetents([.medium])
    }
}
