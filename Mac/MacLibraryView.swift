import SwiftUI
import TriceCore
import UniformTypeIdentifiers

/// The Mac window: All, the smart views, Unfiled, the folders and the playlists in the sidebar, the
/// chosen list in the middle, as rows or as a grid, and the player on the right. A click selects,
/// ⌘-click and ⇧-click select several; Play, a double-click, Return or Space plays, and what plays
/// stays in the player while the lists are browsed. The library's changes go into the window's
/// Edit > Undo.
struct MacLibraryView: View {
    @ObservedObject var model: LibraryModel
    @Bindable var state: LibraryWindowState
    /// Restored with the window, like its size and position.
    @SceneStorage("selectedVideo") private var savedNowPlaying = ""
    @SceneStorage("selectedScope") private var savedScope = LibraryScope.all.key

    private var currentScope: LibraryScope { state.scope ?? .all }
    private var visible: [Video] { model.items(in: currentScope, search: state.search) }
    /// The playlist on screen, if it is one.
    private var currentPlaylist: Playlist? { model.playlist(currentScope.playlistID) }
    private var selectedVideos: [Video] { visible.filter { state.selection.contains($0.id) } }
    private var nowPlayingVideo: Video? { model.videos.first { $0.id == model.nowPlaying } }
    /// Where imports and downloads go: the folder on screen, else Unfiled.
    private var destination: UUID? { currentScope.folderID }
    /// A second import waits for the one running, so importing is always possible.
    private var canImport: Bool { model.isAvailable && !model.isReadOnly }
    private var canDownload: Bool { model.downloads != nil && !model.isReadOnly }
    private var canChange: Bool { model.isAvailable && !model.isReadOnly }
    private var isPresenting: Bool {
        state.showDownload || state.info != nil || state.removing != nil || state.folderSheet != nil
            || state.deletingFolder != nil || state.removingWatched != nil || model.problem != nil
            || model.duplicateImport != nil || state.playlistSheet != nil
    }

    var body: some View {
        withConfirmations(withDialogs(withPlaylistSheet(windowContent)))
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
            .onChange(of: model.playlists) { _, playlists in
                // The playlist on screen was deleted.
                if let id = state.scope?.playlistID, !playlists.contains(where: { $0.id == id }) { state.scope = .all }
            }
            .onChange(of: model.isLoading) { _, isLoading in if !isLoading { restoreState() } }
            // A download's notification, or Show, asks to show an item: when it asks, and when the
            // window appears for it.
            .task(id: model.revealRequest) { revealIfAsked() }
    }

    /// The split view; in full screen with something in the player, the player alone. A split view
    /// with three columns can't hide its first two on the Mac (`.detailOnly` leaves them), so full
    /// screen shows the player instead of it.
    private var windowContent: some View {
        Group {
            if state.isFullScreen, let video = nowPlayingVideo, !model.missing.contains(video.id) {
                MacPlayerView(model: model, playback: model.playback, video: video)
                    // Subtitle files dropped on the video are added to it.
                    .dropDestination(for: URL.self) { urls, _ in drop(urls, on: currentScope) }
            } else {
                splitView
            }
        }
        // The window's undo manager is Edit > Undo's: the library's changes go there. Edit > Select All
        // reaches the grid through the window.
        .background(LibraryWindowMarker { window in
            model.undoManager = window?.undoManager
            if let window { GridSelectAll.install(in: window, state: state) }
        })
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
            // The grid wants room for at least two columns of pictures, and can take most of the window.
            if model.layout(for: currentScope) == .grid {
                itemList.navigationSplitViewColumnWidth(min: 440, ideal: 660, max: 1400)
            } else {
                itemList.navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 560)
            }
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
        // Edit > Paste (⌘V) outside a text field: YouTube links open the download sheet filled in,
        // files copied in Finder are imported into the list on screen.
        .onPasteCommand(of: [.fileURL, .url, .plainText]) { providers in paste(providers) }
    }

    /// The playlist sheet: in a chain of its own, so that each is short enough for the compiler to
    /// type-check in reasonable time.
    private func withPlaylistSheet(_ content: some View) -> some View {
        content
        .sheet(item: $state.playlistSheet) { draft in
            PlaylistEditor(draft: draft, model: model) { playlist in
                // A playlist made with New Playlist opens; one made for items stays put.
                if case let .create(items) = draft.purpose, items.isEmpty { state.scope = .playlist(playlist.id) }
            }
        }
    }

    private func withDialogs(_ content: some View) -> some View {
        content
        .sheet(item: $state.info) { video in InfoSheet(video: video, model: model) }
        .sheet(item: $state.folderSheet) { sheet in
            FolderEditor(draft: sheet, model: model) { folder in
                // A folder made with New Folder opens; one made to move items into stays put.
                if case let .create(items) = sheet.purpose, items.isEmpty { state.scope = .folder(folder.id) }
            }
        }
        .sheet(isPresented: $state.showDownload) {
            if let downloads = model.downloads {
                DownloadSheet(downloads: downloads, folders: model.folders, show: showInList)
            }
        }
        // Asked before importing files the library has already.
        .confirmationDialog(model.duplicateImport?.title ?? "", isPresented: Binding(
            get: { model.duplicateImport != nil }, set: { if !$0 { model.duplicateImport = nil } }
        ), titleVisibility: .visible, presenting: model.duplicateImport) { duplicate in
            duplicateImportButtons(duplicate, model: model, show: showInList)
        } message: { duplicate in
            Text(duplicate.message)
        }
    }

    /// The questions asked before a removal or a folder's deletion, and the alert: apart from the
    /// sheets, so that each chain is short enough for the compiler to type-check in reasonable time.
    private func withConfirmations(_ content: some View) -> some View {
        content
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
        .confirmationDialog(state.removingWatched?.title ?? "", isPresented: Binding(
            get: { state.removingWatched != nil }, set: { if !$0 { state.removingWatched = nil } }
        ), titleVisibility: .visible, presenting: state.removingWatched) { removal in
            Button(removal.button, role: .destructive) {
                state.selection.subtract(removal.summary.watched)
                Task { await model.removeWatched(in: removal.scope) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { removal in
            Text(removal.message(undo: Self.undoHint))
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
                ForEach(LibraryScope.lists, id: \.self) { scope in scopeRow(scope) }
            }
            Section("Folders") {
                ForEach(model.folders) { folder in
                    scopeRow(.folder(folder.id))
                        .contextMenu {
                            if canChange {
                                Button("Edit Folder…") { state.folderSheet = FolderDraft(.edit(folder)) }
                                if folder.kind == .video, !model.summary(of: .folder(folder.id)).watched.isEmpty {
                                    Button("Remove Watched Videos…") { askToRemoveWatched(in: .folder(folder.id)) }
                                }
                            }
                            // The folder's items, to be imported into a folder of its name and kind.
                            let items = model.sendable(model.items(in: .folder(folder.id)).map(\.id))
                            if !items.isEmpty {
                                Divider()
                                Button("Send to iPhone or iPad…") { SendToDevice.airDrop(items, named: folder.name, model: model) }
                                Button("Export…") { SendToDevice.export(items, named: folder.name, model: model) }
                            }
                            if canChange {
                                Divider()
                                Button("Delete Folder…", role: .destructive) { state.deletingFolder = folder }
                            }
                        }
                }
            }
            if !model.playlists.isEmpty {
                Section("Playlists") {
                    ForEach(model.playlists) { playlist in
                        scopeRow(.playlist(playlist.id))
                            .contextMenu {
                                if canChange {
                                    Button("Rename Playlist…") { state.playlistSheet = PlaylistDraft(.rename(playlist)) }
                                    Divider()
                                    Button("Delete Playlist", role: .destructive) {
                                        Task { await model.deletePlaylist(playlist) }
                                    }
                                }
                            }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 14) {
                Button { state.folderSheet = FolderDraft(.create(moving: [])) } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                }
                .help("Make a folder for music or videos (⇧⌘N)")
                .accessibilityIdentifier("new-folder")
                Button { state.playlistSheet = PlaylistDraft(.create(adding: [])) } label: {
                    Label("New Playlist", systemImage: Playlist.systemImage)
                }
                .labelStyle(.iconOnly)
                .help("Make a playlist of items from any folder (⌘N)")
                .accessibilityIdentifier("new-playlist")
                Spacer()
            }
            .buttonStyle(.borderless)
            .disabled(!canChange)
            .padding(.horizontal, 12).padding(.vertical, 10)
        }
        .navigationTitle("Trice")
    }

    /// A list in the sidebar. Items dragged onto Unfiled or a folder move there, and onto a playlist
    /// join it; files dropped on it are imported into it.
    private func scopeRow(_ scope: LibraryScope) -> some View {
        ScopeLabel(title: model.title(of: scope), systemImage: model.systemImage(of: scope), count: model.count(in: scope),
                   unwatched: model.unwatchedBadge(of: scope))
            .help(model.help(of: scope))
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
            } else if model.layout(for: currentScope) == .grid {
                itemGrid(items)
            } else {
                ScrollViewReader { proxy in
                    List(selection: $state.selection) {
                        ForEach(items) { video in
                            VideoRow(video: video, thumbnails: model.thumbnails,
                                     isMissing: model.missing.contains(video.id), isPlaying: model.nowPlaying == video.id,
                                     isWatched: model.showsWatched(video), folderName: folderName(of: video))
                                // The list's own dragging, which keeps clicks selecting; a drag of a selected row carries
                                // the whole selection.
                                .itemProvider { NSItemProvider(object: ItemDrag.url(for: dragged(video.id, among: items)) as NSURL) }
                                .accessibilityIdentifier("item-" + video.title)
                        }
                        // A playlist's own order, which a drag changes, while the whole playlist shows.
                        .onMove(perform: canReorder ? { offsets, destination in reorder(offsets, to: destination) } : nil)
                    }
                    .contextMenu(forSelectionType: UUID.self) { ids in
                        itemMenu(ids)
                    } primaryAction: { ids in
                        play(ids)
                    }
                    .onDeleteCommand { deleteSelected() }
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
                if model.isAvailable, !items.isEmpty {
                    ListStatus(summary: model.summary(of: currentScope),
                               removeWatched: canChange && currentPlaylist == nil ? { askToRemoveWatched(in: currentScope) } : nil)
                        .buttonStyle(.link)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.bar)
                }
                if let problem = model.backgroundProblem {
                    BackgroundProblemBanner(problem: problem) { model.backgroundProblem = nil }
                }
                if let status = model.importing {
                    ImportProgressBar(status: status) { model.cancelImport() }
                }
                if let downloads = model.downloads { DownloadsBar(downloads: downloads) }
            }
        }
        .navigationTitle(model.title(of: currentScope))
        .toolbar {
            ToolbarItemGroup {
                LayoutPicker(layout: Binding(get: { model.layout(for: currentScope) },
                                             set: { model.setLayout($0, for: currentScope) }))
                if currentScope.isSortable { SortMenu(model: model, scope: currentScope) }
            }
        }
    }

    /// The list on screen as a grid of large pictures.
    private func itemGrid(_ items: [Video]) -> some View {
        ItemGrid(items: items, selection: $state.selection, thumbnails: model.thumbnails, missing: model.missing,
                 nowPlaying: model.nowPlaying, isWatched: { (video: Video) -> Bool in model.showsWatched(video) },
                 folderName: { (video: Video) -> String? in folderName(of: video) },
                 play: { (ids: Set<UUID>) in play(ids) }, reveal: $state.reveal,
                 menu: { (ids: Set<UUID>) in itemMenu(ids) },
                 dragged: { (id: UUID) -> URL in ItemDrag.url(for: dragged(id, among: items)) },
                 delete: { deleteSelected() }, focusChanged: { (focused: Bool) in state.isGridFocused = focused },
                 selectAllRequests: state.selectAllRequests)
    }

    /// The folder of each item, in the lists that show several folders.
    private func folderName(of video: Video) -> String? {
        switch currentScope {
        case .all, .continueWatching, .recentlyAdded, .recentlyPlayed, .unwatched, .playlist:
            model.folder(video.folderID)?.name ?? "Unfiled"
        case .unfiled, .folder: nil
        }
    }

    /// A playlist's items can be dragged into another order while the whole playlist shows.
    private var canReorder: Bool { canChange && currentPlaylist != nil && state.search.isEmpty }

    private func reorder(_ offsets: IndexSet, to destination: Int) {
        guard let playlist = currentPlaylist else { return }
        Task { await model.movePlaylistItems(playlist.id, fromOffsets: offsets, toOffset: destination) }
    }

    /// ⌫ in the list or the grid: in a playlist, the selected items leave it, which Undo takes back;
    /// elsewhere, removing them from the library asks first.
    private func deleteSelected() {
        guard canChange, !state.selection.isEmpty else { return }
        if let playlist = currentPlaylist {
            let ids = state.selection
            state.selection = []
            Task { await model.removeFromPlaylist(ids, playlist: playlist.id) }
        } else {
            state.removing = ItemSet(state.selection)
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
            let queued = videos.map(\.id)
            Button("Play Next") { model.playNext(queued) }
                .disabled(model.queueTarget(for: queued) == nil)
            Button("Add to Queue") { model.addToQueue(queued) }
                .disabled(model.queueTarget(for: queued) == nil)
            Divider()
            let sendable = model.sendable(queued)
            Button("Send to iPhone or iPad…") { SendToDevice.airDrop(sendable, model: model) }
                .disabled(sendable.isEmpty)
            Button("Export…") { SendToDevice.export(sendable, model: model) }
                .disabled(sendable.isEmpty)
            Divider()
            if canChange {
                if videos.count == 1 {
                    Button("Get Info") { state.info = first }
                    if !first.isAudio { Button("Add Subtitles…") { addSubtitles(to: first) } }
                    if model.missing.contains(first.id) {
                        Button("Re-import…") { reimport(first) }.disabled(!canImport)
                    }
                }
                Menu("Move to") { moveItems(ids) }
                Menu("Add to Playlist") { addToPlaylistItems(queued) }
                let marking = model.videosToMark(ids)
                if marking.contains(where: { !$0.isWatched }) {
                    Button("Mark as Watched") { Task { await model.setWatched(ids, true) } }
                }
                if marking.contains(where: \.isWatched) {
                    Button("Mark as Unwatched") { Task { await model.setWatched(ids, false) } }
                }
                if let playlist = currentPlaylist {
                    Divider()
                    Button("Move Up") { Task { await model.shiftPlaylistItems(ids, in: playlist.id, by: -1) } }
                        .disabled(!model.canShift(ids, in: playlist.id, by: -1))
                    Button("Move Down") { Task { await model.shiftPlaylistItems(ids, in: playlist.id, by: 1) } }
                        .disabled(!model.canShift(ids, in: playlist.id, by: 1))
                    Button(videos.count == 1 ? "Remove from Playlist" : "Remove \(videos.count) Items from Playlist") {
                        state.selection.subtract(ids)
                        Task { await model.removeFromPlaylist(ids, playlist: playlist.id) }
                    }
                }
                Divider()
                Button(videos.count == 1 ? "Remove from Library…" : "Remove \(videos.count) Items from Library…",
                       role: .destructive) { state.removing = ItemSet(ids) }
            }
        }
    }

    private func addToPlaylistItems(_ ids: [UUID]) -> some View {
        AddToPlaylistMenuItems(playlists: model.playlists, items: ids,
                               add: { playlist in Task { await model.addToPlaylist(ids, playlist: playlist) } },
                               newPlaylist: { state.playlistSheet = PlaylistDraft(.create(adding: ids)) })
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
                ItemPreview(video: video, thumbnails: model.thumbnails,
                            folderName: model.folder(video.folderID)?.name ?? "Unfiled",
                            isWatched: model.showsWatched(video)) { play([video.id]) }
                    .id(video.id)
            }
        } else if state.selection.count > 1 {
            ContentUnavailableView {
                Label("\(state.selection.count) items selected", systemImage: "square.stack.3d.up")
            } description: {
                Text("Drag them onto a folder or a playlist in the sidebar, or move or remove them all at once.")
            } actions: {
                if canChange {
                    Menu("Move to") { moveItems(state.selection) }.fixedSize()
                    Button("Remove from Library…", role: .destructive) { state.removing = ItemSet(state.selection) }
                }
            }
        } else {
            ContentUnavailableView {
                Label("Nothing playing", systemImage: "play.rectangle.on.rectangle")
            } description: {
                Text("Double-click an item to play it, or select it and press Return.")
            } actions: {
                if model.setAside != nil {
                    SetAsideRow(model: model)
                        .padding(12)
                        .frame(maxWidth: 440)
                        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
                }
            }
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
        actions.playlists = model.playlists
        if currentScope.isSortable {
            actions.order = Binding(get: { model.order(for: currentScope) }, set: { model.setOrder($0, for: currentScope) })
        }
        let shown = currentScope
        actions.layout = Binding(get: { model.layout(for: shown) }, set: { model.setLayout($0, for: shown) })
        if canChange {
            actions.newFolder = { state.folderSheet = FolderDraft(.create(moving: [])) }
            actions.newPlaylist = { state.playlistSheet = PlaylistDraft(.create(adding: [])) }
        }
        let scope = currentScope
        if canChange, !model.summary(of: scope).watched.isEmpty { actions.removeWatched = { askToRemoveWatched(in: scope) } }
        let ids = state.selection
        // Return plays Up Next's item at once while it shows.
        if model.upNext != nil { actions.playSelected = { model.playUpNext() } }
        if canChange, let target = subtitleTarget, let video = model.videos.first(where: { $0.id == target }) {
            actions.addSubtitles = { addSubtitles(to: video) }
        }
        guard !ids.isEmpty else { return actions }
        if model.upNext == nil { actions.playSelected = { play(ids) } }
        let queued = selectedVideos.map(\.id)
        let sendable = model.sendable(queued)
        if !sendable.isEmpty {
            actions.sendSelected = { SendToDevice.airDrop(sendable, model: model) }
            actions.exportSelected = { SendToDevice.export(sendable, model: model) }
        }
        if model.queueTarget(for: queued) != nil {
            actions.playNextSelected = { model.playNext(queued) }
            actions.addSelectedToQueue = { model.addToQueue(queued) }
        }
        if canChange {
            actions.removeSelected = { state.removing = ItemSet(ids) }
            actions.addSelectedToPlaylist = { playlist in Task { await model.addToPlaylist(queued, playlist: playlist) } }
            actions.addSelectedToNewPlaylist = { state.playlistSheet = PlaylistDraft(.create(adding: queued)) }
            actions.selectionItems = queued
            if let playlist = currentPlaylist {
                actions.removeSelectedFromPlaylist = {
                    state.selection.subtract(ids)
                    Task { await model.removeFromPlaylist(ids, playlist: playlist.id) }
                }
                if model.canShift(ids, in: playlist.id, by: -1) {
                    actions.moveSelectedUp = { Task { await model.shiftPlaylistItems(ids, in: playlist.id, by: -1) } }
                }
                if model.canShift(ids, in: playlist.id, by: 1) {
                    actions.moveSelectedDown = { Task { await model.shiftPlaylistItems(ids, in: playlist.id, by: 1) } }
                }
            }
            actions.moveSelected = { target in Task { await model.move(ids, to: target) } }
            actions.moveSelectedToNewFolder = { state.folderSheet = FolderDraft(.create(moving: ids)) }
            actions.selectionFolder = model.sharedFolder(of: ids)
            if ids.count == 1, let video = selectedVideos.first {
                actions.infoSelected = { state.info = video }
                actions.renameSelected = { state.info = video }
                if canImport, model.missing.contains(video.id) { actions.reimportSelected = { reimport(video) } }
            }
            let marking = model.videosToMark(ids)
            if marking.contains(where: { !$0.isWatched }) { actions.markSelectedWatched = { Task { await model.setWatched(ids, true) } } }
            if marking.contains(where: \.isWatched) { actions.markSelectedUnwatched = { Task { await model.setWatched(ids, false) } } }
        }
        return actions
    }

    /// Asks before removing the watched videos `scope` shows.
    private func askToRemoveWatched(in scope: LibraryScope) {
        let summary = model.summary(of: scope)
        guard !summary.watched.isEmpty else { return }
        state.removingWatched = WatchedRemoval(scope: scope, summary: summary)
    }

    /// How the confirmations say the change can be taken back.
    static let undoHint = "Edit > Undo (⌘Z) can take it back for ten minutes."

    /// Plays the first of `ids` in the list's order, with the list on screen as the queue. One
    /// that is not on this Mac opens with Re-import and Remove.
    private func play(_ ids: Set<UUID>) {
        let items = visible
        guard let first = items.first(where: { ids.contains($0.id) }) else { return }
        model.play(first.id, in: currentScope, visible: items)
    }

    private func openImporter() { runImporter(replacing: nil) }

    /// Opens the YouTube sheet, set to download into the folder on screen; with `links`, from a drop
    /// or a paste, into `folderID`, with the links filled in.
    private func openDownload(into folderID: UUID? = nil, links: [YouTubeLink] = []) {
        let folderID = links.isEmpty ? destination : folderID
        model.downloads?.prepare(destination: folderID, kind: model.folder(folderID)?.kind, links: links)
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
            model.startImport(urls, into: folderID, replacing: target,
                              playlist: target == nil && folderID == nil ? currentScope.playlistID : nil)
        }
    }

    /// The video subtitles go to: the one playing, else the one selected. Sound files take none.
    private var subtitleTarget: UUID? {
        if let video = nowPlayingVideo, !video.isAudio, !model.missing.contains(video.id) { return video.id }
        if state.selection.count == 1, let video = selectedVideos.first, !video.isAudio { return video.id }
        return nil
    }

    /// Add Subtitles…: an Open panel for SRT and WebVTT files, added to `video`.
    private func addSubtitles(to video: Video) {
        #if DEBUG
        if LibraryModel.usesStandInImports {
            model.addStandInSubtitles(to: video.id)
            return
        }
        #endif
        ImportPanel.runForSubtitles(of: video) { urls in
            guard !urls.isEmpty else { return }
            Task { await model.addSubtitles(urls, to: video.id) }
        }
    }

    /// Items dragged from a list move to `target`'s folder; files dropped from Finder are imported
    /// into it (All and the smart views import into Unfiled and take no items). Subtitle files go
    /// with the video dropped with them, else the one playing or selected.
    private func drop(_ urls: [URL], on target: LibraryScope) -> Bool {
        state.dropTarget = nil
        let ids = urls.compactMap(ItemDrag.ids(in:)).flatMap { $0 }
        if !ids.isEmpty {
            guard canChange else { return false }
            switch target {
            case .unfiled: Task { await model.move(Set(ids), to: nil) }
            case let .folder(id): Task { await model.move(Set(ids), to: id) }
            case let .playlist(id): Task { await model.addToPlaylist(ids, playlist: id) }
            case .all, .continueWatching, .recentlyAdded, .recentlyPlayed, .unwatched: return false
            }
            return true
        }
        return add(Intake(urls: urls.map(Self.filePathURL)), on: target)
    }

    /// What a drop or a paste brings to `target`. Subtitle files alone go with the film playing or
    /// selected; files from Finder are imported, any subtitles with them; YouTube links dragged from
    /// a browser or pasted open the download sheet filled in.
    @discardableResult
    private func add(_ intake: Intake, on target: LibraryScope) -> Bool {
        if !intake.files.isEmpty, intake.links.isEmpty, intake.files.allSatisfy(SubtitleFile.isSubtitle) {
            guard canChange, let video = subtitleTarget else { return false }
            Task { await model.addSubtitles(intake.files, to: video) }
            return true
        }
        guard canImport else { return false }
        return model.add(intake, into: target.folderID, playlist: target.playlistID, subtitlesFor: subtitleTarget) { links in
            openDownload(into: target.folderID, links: links)
        }
    }

    /// Edit > Paste in the window: what was copied is added as a drop on the list on screen is.
    private func paste(_ providers: [NSItemProvider]) {
        guard canChange else { return }
        let scope = currentScope
        loadIntake(from: providers) { intake in add(intake, on: scope) }
    }

    /// Reads what a paste carries: file and web addresses, and text that may hold links.
    private func loadIntake(from providers: [NSItemProvider], then handle: @escaping @MainActor (Intake) -> Void) {
        let group = DispatchGroup()
        let urls = URLCollector()
        let texts = URLCollector.Texts()
        for provider in providers {
            if provider.canLoadObject(ofClass: NSURL.self) {
                group.enter()
                _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
                    if let url = object as? URL { urls.add(url) }
                    group.leave()
                }
            } else if provider.canLoadObject(ofClass: NSString.self) {
                group.enter()
                _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                    if let text = object as? String { texts.add(text) }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            MainActor.assumeIsolated { handle(Intake(urls: urls.urls.map(Self.filePathURL), texts: texts.all)) }
        }
    }

    /// Show, for an item the library has already: its list, the item selected and in view.
    private func showInList(_ video: Video) { model.reveal(video.id) }

    /// Shows the item a notification or Show asked for: its list, the item selected and in view.
    private func revealIfAsked() {
        guard let id = model.revealRequest, model.isAvailable else { return }
        model.revealRequest = nil
        guard let scope = model.scope(showing: id) else { return }
        state.scope = scope
        state.search = ""
        // After the list has changed to that scope.
        Task { @MainActor in
            state.selection = [id]
            state.reveal = id
        }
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
        if let saved = LibraryScope(key: savedScope), saved.folderID == nil || model.folder(saved.folderID) != nil,
           saved.playlistID == nil || model.playlist(saved.playlistID) != nil {
            state.scope = saved
        }
        guard model.nowPlaying == nil, let id = UUID(uuidString: savedNowPlaying),
              model.videos.contains(where: { $0.id == id }) else { return }
        model.open(id, in: currentScope)
    }

    private func removalMessage(_ removal: ItemSet) -> String {
        (removal.ids.count == 1
            ? "This removes Trice’s copy and its playback progress. Your original file stays where it is. "
            : "This removes Trice’s copies and their playback progress. Your original files stay where they are. ")
            + Self.undoHint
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
    /// The item Get Info (⌘I) or Rename… (⇧⌘R) shows.
    var info: Video?
    var removing: ItemSet?
    var removingWatched: WatchedRemoval?
    var folderSheet: FolderDraft?
    var playlistSheet: PlaylistDraft?
    var deletingFolder: Folder?
    var showDownload = false
    /// The grid has the keyboard's focus, so the arrows move its selection (TextEditingKeys).
    var isGridFocused = false
    /// Edit > Select All's requests to the grid with the focus (`GridSelectAll`).
    var selectAllRequests = 0
    var isDropTargeted = false
    /// The sidebar row a drag is over.
    var dropTarget: LibraryScope?
}

/// Edit > Select All (⌘A) for the grid. A list, a table or a text field takes Select All itself;
/// the grid is SwiftUI's own view, which doesn't, so the action goes on up to the window and then
/// to this, which the library window puts right after itself in its chain of responders. It acts,
/// and its menu item is enabled, only while the grid has the focus.
@MainActor
final class GridSelectAll: NSResponder, NSMenuItemValidation {
    private let state: LibraryWindowState

    private init(state: LibraryWindowState) {
        self.state = state
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    /// Puts one after `window`, unless it has one. The window keeps it: a responder doesn't keep the
    /// one after it.
    static func install(in window: NSWindow, state: LibraryWindowState) {
        guard !(window.nextResponder is GridSelectAll) else { return }
        let responder = GridSelectAll(state: state)
        responder.nextResponder = window.nextResponder
        window.nextResponder = responder
        objc_setAssociatedObject(window, &keptKey, responder, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private nonisolated(unsafe) static var keptKey: UInt8 = 0

    @objc override func selectAll(_ sender: Any?) {
        guard state.isGridFocused else { return }
        state.selectAllRequests += 1
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action != #selector(selectAll(_:)) || state.isGridFocused
    }
}

/// The URLs of a drop, collected from the item providers' callbacks.
private final class URLCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var collected: [URL] = []

    var urls: [URL] { lock.withLock { collected } }

    func add(_ url: URL) { lock.withLock { collected.append(url) } }

    /// The text a paste carries, collected the same way.
    final class Texts: @unchecked Sendable {
        private let lock = NSLock()
        private var collected: [String] = []

        var all: [String] { lock.withLock { collected } }

        func add(_ text: String) { lock.withLock { collected.append(text) } }
    }
}

/// Names the library's window, so that full screen and Esc know it from the mini player, and hands
/// the window to `found` as it comes and goes, for its undo manager.
private struct LibraryWindowMarker: NSViewRepresentable {
    let found: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView { Marker(found: found) }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class Marker: NSView {
        let found: (NSWindow?) -> Void

        init(found: @escaping (NSWindow?) -> Void) {
            self.found = found
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.identifier = LibraryWindowState.windowIdentifier
            found(window)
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
    let thumbnails: ThumbnailCache?
    let folderName: String
    var isWatched = false
    let play: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            ItemThumbnail(video: video, thumbnails: thumbnails, maxPixels: ItemThumbnail.largePixels,
                          placeholder: video.isAudio ? "music.note" : "film", cornerRadius: 12, symbolFont: .largeTitle)
                .aspectRatio(video.isAudio ? 1 : 16 / 9, contentMode: .fit).frame(maxWidth: 420)
                .accessibilityHidden(true)
            Text(video.title).font(.title2.bold()).multilineTextAlignment(.center).lineLimit(3)
            Text(([video.channel, folderName, TimeSlider.time(video.duration), isWatched ? "Watched" : nil,
                   video.subtitles.isEmpty ? nil : "Subtitles"] as [String?]).compactMap { $0 }.joined(separator: " · "))
                .foregroundStyle(.secondary)
            Button(action: play) {
                Label(video.position > 0 ? "Resume at \(TimeSlider.time(video.position))" : "Play", systemImage: "play.fill")
                    .padding(.horizontal, 8)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .accessibilityIdentifier("play-selected")
            Text("Or press Return or Space. Double-click an item in the list to play it straight away.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
