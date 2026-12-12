import SwiftUI
import TriceCore
import UIKit
import UniformTypeIdentifiers

/// The iPhone and iPad library: All, the smart views, Unfiled, the folders and the playlists, then
/// the chosen list, as rows or as a grid, then the player. A tap plays an item; Select picks several
/// to move, add to a playlist or remove. An iPhone opens on All, with the folders one step back, and
/// in landscape the video playing fills the screen. A change shows a banner with Undo for a few
/// seconds.
struct LibraryView: View {
    @ObservedObject var model: LibraryModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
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
    /// Set while the file picker chooses subtitles for a video.
    @State private var subtitlesFor: Video?
    /// The folder the file picker's files go into.
    @State private var importDestination: UUID?
    /// The playlist they join, when one is on screen.
    @State private var importPlaylist: UUID?
    /// The item Info shows.
    @State private var info: Video?
    @State private var removing: ItemSet?
    @State private var removingWatched: WatchedRemoval?
    @State private var moving: ItemSet?
    /// Items Move to's New Folder… makes a folder for, once the move sheet has closed.
    @State private var newFolderItems: Set<UUID>?
    @State private var folderDraft: FolderDraft?
    @State private var deletingFolder: Folder?
    @State private var showDownload = false
    @State private var playlistDraft: PlaylistDraft?
    /// Items Add to Playlist… is choosing a playlist for.
    @State private var addingToPlaylist: ItemSet?
    /// Items Add to Playlist's New Playlist… makes a playlist for, once its sheet has closed.
    @State private var newPlaylistItems: [UUID]?
    @State private var showSettings = false

    private var currentScope: LibraryScope { scope ?? .all }
    private var visible: [Video] { model.items(in: currentScope, search: search) }
    /// The playlist on screen, if it is one.
    private var currentPlaylist: Playlist? { model.playlist(currentScope.playlistID) }
    private var nowPlayingVideo: Video? { model.videos.first { $0.id == model.nowPlaying } }
    private var canChange: Bool { model.isAvailable && !model.isReadOnly }
    /// One column at a time: an iPhone, in portrait or landscape, or an iPad in Slide Over. The player
    /// is then a screen of its own, which a tap on an item opens. (A large iPhone in landscape has room
    /// for the columns side by side, yet a tap there opens the player as in portrait.)
    private var isCompact: Bool { sizeClass == .compact || verticalSizeClass == .compact }
    /// On an iPhone in landscape the video in the player fills the screen, as in TV and Photos: the
    /// lists, the bars and the transport bar make way, and turning back to portrait brings them back.
    /// Music, and a video that isn't on this device, keep the player's screen as it is.
    private var videoFillsScreen: Bool {
        guard verticalSizeClass == .compact, compactColumn == .detail, let video = nowPlayingVideo else { return false }
        return !video.isAudio && !model.missing.contains(video.id)
    }
    /// The columns on screen: all three where they fit, or the video alone while it fills the screen.
    private var columnVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(get: { videoFillsScreen ? .detailOnly : columns }, set: { if !videoFillsScreen { columns = $0 } })
    }
    /// On an iPhone the search field stays at the top of the list: at the bottom, where iOS puts it
    /// by default, the mini player of what plays covers it.
    private var searchPlacement: SearchFieldPlacement {
        sizeClass == .compact ? .navigationBarDrawer(displayMode: .always) : .automatic
    }
    /// A second import waits for the one running, so importing is always possible.
    private var canImport: Bool { canChange }
    /// What the Files picker offers: subtitles for Add Subtitles…, a film or song for Re-import, and
    /// otherwise films and songs with any subtitles that go with them, and Trice transfers.
    private var importerTypes: [UTType] {
        if subtitlesFor != nil { return UTType.subtitleFiles }
        let media: [UTType] = [.movie, .audio]
        return relinking != nil ? media : media + UTType.subtitleFiles + [.triceTransfer]
    }

    var body: some View {
        withSettingsSheet(withPlaylistSheets(withDuplicateImportDialog(withConfirmations(withDialogs(splitView)))))
            .onChange(of: scope) { _, _ in
                selection = []
                editMode = .inactive
            }
            .onChange(of: model.folders) { _, folders in
                // The folder on screen was deleted.
                if let id = scope?.folderID, !folders.contains(where: { $0.id == id }) { scope = .all }
            }
            .onChange(of: model.playlists) { _, playlists in
                // The playlist on screen was deleted.
                if let id = scope?.playlistID, !playlists.contains(where: { $0.id == id }) { scope = .all }
            }
            .onChange(of: model.nowPlaying) { _, id in
                // Playing, also from Picture in Picture, shows the player on an iPhone; the queue opened
                // again at launch waits in the mini player instead.
                if id != nil, isCompact, !model.queueRestoredAtLaunch { compactColumn = .detail }
            }
            // A download's notification, or Show, asks to show an item: when it asks, and when the
            // window appears for it.
            .task(id: model.revealRequest) { revealIfAsked() }
            // Links shared from another app open the download sheet.
            .task(id: model.downloadRequest?.id) { await openRequestedDownload() }
    }

    private var splitView: some View {
        NavigationSplitView(columnVisibility: columnVisibility, preferredCompactColumn: $compactColumn) {
            sidebar
        } content: {
            itemList
        } detail: {
            detail
        }
        // On an iPhone, what plays stays at the bottom of the lists: music plays on, a video waits.
        // A change's Undo banner shows above it.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let change = model.undoBanner {
                    UndoBanner(message: change.message) { model.undoFromBanner() }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if sizeClass == .compact, compactColumn != .detail {
                    if let video = nowPlayingVideo, model.playback.videoID == video.id {
                        MiniPlayerBar(model: model, playback: model.playback, video: video) { compactColumn = .detail }
                    } else if model.setAside != nil {
                        // Music set aside for a video that was closed: Resume Music plays it on.
                        SetAsideRow(model: model)
                            .padding(.horizontal).padding(.vertical, 10)
                            .background(.bar)
                    }
                }
            }
            .animation(.default, value: model.undoBanner?.message)
        }
    }

    private func withDialogs(_ content: some View) -> some View {
        content
            .fileImporter(isPresented: $showImporter, allowedContentTypes: importerTypes,
                          allowsMultipleSelection: relinking == nil) { result in
                switch result {
                case .success(let urls):
                    if let video = subtitlesFor {
                        subtitlesFor = nil
                        Task { await model.addSubtitles(urls, to: video.id) }
                    } else {
                        model.startImport(urls, into: importDestination, replacing: relinking,
                                          playlist: relinking == nil ? importPlaylist : nil)
                        relinking = nil
                    }
                case .failure(let error):
                    subtitlesFor = nil
                    if (error as NSError).code != NSUserCancelledError { model.problem = error.localizedDescription }
                }
            }
            .sheet(item: $info) { video in InfoSheet(video: video, model: model) }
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
                if let downloads = model.downloads {
                    DownloadSheet(downloads: downloads, folders: model.folders, show: showInList)
                }
            }
    }

    /// The playlist sheets, making or renaming one and choosing one for items: on their own, as each of
    /// these chains must be short enough for the compiler to type-check in reasonable time.
    private func withPlaylistSheets(_ content: some View) -> some View {
        content
            .sheet(item: $playlistDraft) { draft in
                PlaylistEditor(draft: draft, model: model) { playlist in
                    // A playlist made with New Playlist opens; one made for items stays put.
                    if case let .create(items) = draft.purpose, items.isEmpty { scope = .playlist(playlist.id) }
                }
            }
            .sheet(item: $addingToPlaylist, onDismiss: {
                guard let items = newPlaylistItems else { return }
                newPlaylistItems = nil
                playlistDraft = PlaylistDraft(.create(adding: items))
            }) { request in
                PlaylistPickerSheet(items: visible.map(\.id).filter { request.ids.contains($0) }, model: model) { items in
                    newPlaylistItems = items
                    addingToPlaylist = nil
                } added: {
                    selection = []
                    editMode = .inactive
                }
            }
    }

    /// Settings (#9, P1-9), from the gear above the folders.
    private func withSettingsSheet(_ content: some View) -> some View {
        content.sheet(isPresented: $showSettings) { SettingsView(model: model) }
    }

    /// The question asked before importing files the library has already: on its own, as each of
    /// these chains must be short enough for the compiler to type-check in reasonable time.
    private func withDuplicateImportDialog(_ content: some View) -> some View {
        content
            .confirmationDialog(model.duplicateImport?.title ?? "",
                                isPresented: Binding(get: { model.duplicateImport != nil },
                                                     set: { if !$0 { model.duplicateImport = nil } }),
                                titleVisibility: .visible, presenting: model.duplicateImport) { duplicate in
                duplicateImportButtons(duplicate, model: model, show: showInList)
            } message: { duplicate in
                Text(duplicate.message)
            }
    }

    /// The questions asked before a removal or a folder's deletion, and the alert: apart from the
    /// sheets, so that each chain is short enough for the compiler to type-check in reasonable time.
    private func withConfirmations(_ content: some View) -> some View {
        content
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
                     ? "This removes Trice’s copy and its playback progress. Your original file stays in Files. \(Self.undoHint)"
                     : "This removes Trice’s copies and their playback progress. Your original files stay in Files. \(Self.undoHint)")
            }
            .confirmationDialog(removingWatched?.title ?? "",
                                isPresented: Binding(get: { removingWatched != nil }, set: { if !$0 { removingWatched = nil } }),
                                titleVisibility: .visible, presenting: removingWatched) { removal in
                Button(removal.button, role: .destructive) {
                    selection.subtract(removal.summary.watched)
                    Task { await model.removeWatched(in: removal.scope) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { removal in
                Text(removal.message(undo: Self.undoHint))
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
                ForEach(LibraryScope.lists, id: \.self) { list in scopeRow(list) }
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
                            sendLink(model.sendable(model.items(in: .folder(folder.id)).map(\.id)), named: folder.name)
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
            if !model.playlists.isEmpty {
                Section("Playlists") {
                    ForEach(model.playlists) { playlist in
                        scopeRow(.playlist(playlist.id))
                            .swipeActions {
                                if canChange {
                                    Button("Delete", systemImage: "trash") { Task { await model.deletePlaylist(playlist) } }
                                        .tint(.red)
                                    Button("Rename", systemImage: "pencil") { playlistDraft = PlaylistDraft(.rename(playlist)) }
                                }
                            }
                            .contextMenu {
                                if canChange {
                                    Button("Rename playlist", systemImage: "pencil") { playlistDraft = PlaylistDraft(.rename(playlist)) }
                                    Button("Delete playlist", systemImage: "trash", role: .destructive) {
                                        Task { await model.deletePlaylist(playlist) }
                                    }
                                }
                            }
                    }
                }
            }
        }
        .navigationTitle("Trice")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Settings", systemImage: "gear") { showSettings = true }
                    .accessibilityIdentifier("settings")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button("New Playlist", systemImage: Playlist.systemImage) { playlistDraft = PlaylistDraft(.create(adding: [])) }
                    .disabled(!canChange)
                    .accessibilityIdentifier("new-playlist")
                Button("New Folder", systemImage: "folder.badge.plus") { folderDraft = FolderDraft(.create(moving: [])) }
                    .disabled(!canChange)
                    .accessibilityIdentifier("new-folder")
            }
        }
    }

    private func scopeRow(_ scope: LibraryScope) -> some View {
        ScopeLabel(title: model.title(of: scope), systemImage: model.systemImage(of: scope), count: model.count(in: scope),
                   unwatched: model.unwatchedBadge(of: scope))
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
            } else if model.layout(for: currentScope) == .grid {
                itemGrid(items)
            } else {
                List(selection: $selection) {
                    Section {
                        ForEach(items) { video in row(video) }
                            // A playlist's own order, which a drag changes in Select, while the whole playlist shows.
                            .onMove(perform: canReorder ? { offsets, destination in reorder(offsets, to: destination) } : nil)
                    } footer: {
                        ListStatus(summary: model.summary(of: currentScope), removeWatched: nil)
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
            if let problem = model.backgroundProblem {
                BackgroundProblemBanner(problem: problem) { model.backgroundProblem = nil }
            }
            if let status = model.importing {
                ImportProgressBar(status: status) { model.cancelImport() }
            }
            if let downloads = model.downloads { DownloadsBar(downloads: downloads) }
            #if DEBUG
            // UI tests share a link to Trice's share extension from here (SampleVideos.swift).
            if let link = LibraryModel.uiTestShareLink {
                ShareLink(item: link) { Label("Share Test Link", systemImage: "square.and.arrow.up") }
                    .accessibilityIdentifier("share-test-link")
                    .padding(.vertical, 8)
            }
            #endif
        }
        // On iPad, a link dragged from Safari opens the download sheet filled in, and files dragged
        // from Files are imported into the list on screen.
        .dropDestination(for: URL.self) { urls, _ in
            guard canImport else { return false }
            let folderID = currentScope.folderID
            return model.add(Intake(urls: urls), into: folderID, playlist: currentScope.playlistID) { links in
                openDownload(into: folderID, links: links)
            }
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
            ToolbarItem(placement: .primaryAction) { layoutToggle }
            ToolbarItemGroup(placement: .secondaryAction) {
                if currentScope.isSortable { SortMenu(model: model, scope: currentScope) }
                if canChange, currentPlaylist == nil, !model.summary(of: currentScope).watched.isEmpty {
                    Button("Remove Watched Videos…", systemImage: "eye.slash") {
                        removingWatched = WatchedRemoval(scope: currentScope, summary: model.summary(of: currentScope))
                    }
                    .accessibilityIdentifier("remove-watched")
                }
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
                    Button("Add to Playlist", systemImage: Playlist.systemImage) { addingToPlaylist = ItemSet(selection) }
                        .disabled(selection.isEmpty)
                        .accessibilityIdentifier("add-selected-to-playlist")
                    Spacer()
                    Text(selection.count == 1 ? "1 selected" : "\(selection.count) selected").font(.footnote)
                    Spacer()
                    if let playlist = currentPlaylist {
                        Button("Remove", role: .destructive) {
                            let ids = selection
                            selection = []
                            Task { await model.removeFromPlaylist(ids, playlist: playlist.id) }
                        }
                        .disabled(selection.isEmpty)
                    } else {
                        Button("Remove", role: .destructive) { removing = ItemSet(selection) }
                            .disabled(selection.isEmpty)
                    }
                }
            }
        }
    }

    /// The list on screen as rows or as a grid of large pictures, kept for each list.
    private var layoutToggle: some View {
        let layout = model.layout(for: currentScope)
        return Button(layout == .list ? "View as Grid" : "View as List",
                      systemImage: layout == .list ? "square.grid.2x2" : "list.bullet") {
            withAnimation { model.setLayout(layout == .list ? .grid : .list, for: currentScope) }
        }
        .disabled(visible.isEmpty && layout == .list)
        .accessibilityIdentifier("layout-toggle")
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

    /// A row of the list, with its swipe actions: Watched or Unwatched from the leading edge, Remove
    /// and Move from the trailing one; in a playlist, Remove takes the item out of it.
    private func row(_ video: Video) -> some View {
        VideoRow(video: video, thumbnails: model.thumbnails,
                 isMissing: model.missing.contains(video.id), isPlaying: model.nowPlaying == video.id,
                 isWatched: model.showsWatched(video), folderName: folderName(of: video))
            .swipeActions(edge: .leading) {
                if canChange, !model.videosToMark([video.id]).isEmpty {
                    if video.isWatched {
                        Button("Unwatched", systemImage: "eye.slash") { Task { await model.setWatched([video.id], false) } }
                            .tint(.gray)
                    } else {
                        Button("Watched", systemImage: "checkmark.circle") { Task { await model.setWatched([video.id], true) } }
                            .tint(.green)
                    }
                }
            }
            .swipeActions(edge: .trailing) {
                if canChange, let playlist = currentPlaylist {
                    // In a playlist, Remove takes the item out of it, which the banner's Undo puts back.
                    Button("Remove", systemImage: "minus.circle") {
                        Task { await model.removeFromPlaylist([video.id], playlist: playlist.id) }
                    }
                    .tint(.red)
                    // Into another folder; it stays in the playlist.
                    Button("Move", systemImage: "folder") { moving = ItemSet([video.id]) }.tint(.indigo)
                } else if canChange {
                    // Not .destructive: that role animates the row away before Remove is confirmed.
                    Button("Remove", systemImage: "trash") { removing = ItemSet([video.id]) }.tint(.red)
                    Button("Move", systemImage: "folder") { moving = ItemSet([video.id]) }.tint(.indigo)
                }
            }
            .accessibilityIdentifier("item-" + video.title)
            .accessibilityHint(model.missing.contains(video.id)
                               ? "Not on this device. Open it to re-import or remove it."
                               : "Plays the video. More actions include info, watched, move and remove.")
    }

    @ViewBuilder private func itemMenu(_ ids: Set<UUID>) -> some View {
        let videos = visible.filter { ids.contains($0.id) }
        if let first = videos.first {
            Button("Play", systemImage: "play.fill") { play(ids) }
            let queued = videos.map(\.id)
            if model.queueTarget(for: queued) != nil {
                Button("Play Next", systemImage: "text.insert") { model.playNext(queued) }
                Button("Add to Queue", systemImage: "text.append") { model.addToQueue(queued) }
            }
            sendLink(model.sendable(queued))
            if canChange {
                if videos.count == 1 {
                    Button("Info", systemImage: "info.circle") { info = first }
                    if !first.isAudio {
                        Button("Add Subtitles…", systemImage: "captions.bubble") { addSubtitles(to: first) }
                    }
                    if model.missing.contains(first.id) {
                        Button("Re-import…", systemImage: "square.and.arrow.down") { reimport(first) }
                    }
                }
                Button("Move to…", systemImage: "folder") { moving = ItemSet(ids) }
                Button("Add to Playlist…", systemImage: Playlist.systemImage) { addingToPlaylist = ItemSet(ids) }
                let marking = model.videosToMark(ids)
                if marking.contains(where: { !$0.isWatched }) {
                    Button("Mark as Watched", systemImage: "checkmark.circle") { Task { await model.setWatched(ids, true) } }
                }
                if marking.contains(where: \.isWatched) {
                    Button("Mark as Unwatched", systemImage: "eye.slash") { Task { await model.setWatched(ids, false) } }
                }
                if let playlist = currentPlaylist {
                    Button(videos.count == 1 ? "Remove from playlist" : "Remove \(videos.count) items from playlist",
                           systemImage: "minus.circle") {
                        selection.subtract(ids)
                        Task { await model.removeFromPlaylist(ids, playlist: playlist.id) }
                    }
                }
                Button(videos.count == 1 ? "Remove from library" : "Remove \(videos.count) items",
                       systemImage: "trash", role: .destructive) { removing = ItemSet(ids) }
            }
        }
    }

    /// Send to Another Device…: the share sheet with AirDrop and Save to Files, for a Trice transfer of
    /// `ids` that Trice on the other device imports (#9, P2-12).
    @ViewBuilder private func sendLink(_ ids: [UUID], named name: String? = nil) -> some View {
        if !ids.isEmpty {
            let items = model.sentItems(ids, named: name)
            ShareLink(item: items, preview: SharePreview(items.name)) {
                Label("Send to Another Device…", systemImage: "square.and.arrow.up")
            }
            .accessibilityIdentifier("send-items")
        }
    }

    /// The list on screen as a grid of large pictures, with its status line below.
    private func itemGrid(_ items: [Video]) -> some View {
        ItemGrid(items: items, selection: $selection, thumbnails: model.thumbnails, missing: model.missing,
                 nowPlaying: model.nowPlaying, isWatched: { (video: Video) -> Bool in model.showsWatched(video) },
                 folderName: { (video: Video) -> String? in folderName(of: video) },
                 play: { (ids: Set<UUID>) in play(ids) }, reveal: .constant(nil),
                 menu: { (ids: Set<UUID>) in itemMenu(ids) }, isSelecting: editMode.isEditing)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ListStatus(summary: model.summary(of: currentScope), removeWatched: nil)
                    .padding(.horizontal).padding(.vertical, 6)
                    .background(.bar)
            }
    }

    /// The folder of each item, in the lists that show several folders.
    private func folderName(of video: Video) -> String? {
        switch currentScope {
        case .all, .continueWatching, .recentlyAdded, .recentlyPlayed, .unwatched, .playlist:
            model.folder(video.folderID)?.name ?? "Unfiled"
        case .unfiled, .folder: nil
        }
    }

    /// A playlist's items can be dragged into another order, in Select, while the whole playlist shows.
    private var canReorder: Bool { canChange && currentPlaylist != nil && search.isEmpty }

    private func reorder(_ offsets: IndexSet, to destination: Int) {
        guard let playlist = currentPlaylist else { return }
        Task { await model.movePlaylistItems(playlist.id, fromOffsets: offsets, toOffset: destination) }
    }

    /// How the confirmations say the change can be taken back.
    static let undoHint = "You can undo it for a few seconds."

    // MARK: Detail

    @ViewBuilder private var detail: some View {
        if let video = nowPlayingVideo {
            Group {
                if model.missing.contains(video.id) {
                    MissingVideoView(video: video, canChange: canChange,
                                     reimport: { reimport(video) }, remove: { removing = ItemSet([video.id]) })
                } else {
                    // Not rebuilt for the next item, so Picture in Picture carries over.
                    PlayerScreen(model: model, playback: model.playback, video: video, fillsScreen: videoFillsScreen)
                }
            }
            .toolbar {
                if canChange {
                    Menu("Video actions", systemImage: "ellipsis.circle") {
                        Button("Info", systemImage: "info.circle") { info = video }
                        if !video.isAudio {
                            Button("Add Subtitles…", systemImage: "captions.bubble") { addSubtitles(to: video) }
                        }
                        Toggle(isOn: Binding(get: { model.evenLoudness }, set: { model.setEvenLoudness($0) })) {
                            Label("Even Loudness", systemImage: "speaker.wave.2")
                        }
                        Button("Move to…", systemImage: "folder") { moving = ItemSet([video.id]) }
                        Button("Add to Playlist…", systemImage: Playlist.systemImage) { addingToPlaylist = ItemSet([video.id]) }
                        sendLink(model.sendable([video.id]))
                        Button("Remove from library", systemImage: "trash", role: .destructive) {
                            removing = ItemSet([video.id])
                        }
                    }
                }
            }
        } else {
            ContentUnavailableView {
                Label("Pick something to watch", systemImage: "play.rectangle.on.rectangle")
            } description: {
                Text("Your library, at your pace.")
            } actions: {
                // On an iPad, music set aside for a video that was closed waits here with Resume Music.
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

    /// Plays the first of `ids` in the list's order, and on an iPhone shows the player.
    private func play(_ ids: Set<UUID>) {
        let items = visible
        guard let first = items.first(where: { ids.contains($0.id) }) else { return }
        model.play(first.id, in: currentScope, visible: items)
        if isCompact { compactColumn = .detail }
    }

    private func importFiles(into folderID: UUID?) {
        #if DEBUG
        if LibraryModel.usesStandInImports {
            model.importStandInClip(into: folderID)
            return
        }
        #endif
        relinking = nil
        subtitlesFor = nil
        importDestination = folderID
        importPlaylist = folderID == nil ? currentScope.playlistID : nil
        showImporter = true
    }

    private func reimport(_ video: Video) {
        #if DEBUG
        if LibraryModel.usesStandInImports {
            model.importStandInClip(into: nil, replacing: video)
            return
        }
        #endif
        subtitlesFor = nil
        relinking = video
        importDestination = nil
        showImporter = true
    }

    /// Add Subtitles…: the Files picker for SRT and WebVTT files, added to `video`.
    private func addSubtitles(to video: Video) {
        #if DEBUG
        if LibraryModel.usesStandInImports {
            model.addStandInSubtitles(to: video.id)
            return
        }
        #endif
        relinking = nil
        subtitlesFor = video
        showImporter = true
    }

    /// Opens the YouTube sheet, set to download into the folder on screen; with `links`, from a drop,
    /// into `folderID`, with the links filled in.
    private func openDownload(into folderID: UUID? = nil, links: [YouTubeLink] = []) {
        let folderID = links.isEmpty ? currentScope.folderID : folderID
        model.downloads?.prepare(destination: folderID, kind: model.folder(folderID)?.kind, links: links)
        showDownload = true
    }

    /// Opens the download sheet with the links shared from another app's Share button (#9, P2-13),
    /// into the folder on screen, as the toolbar's Download button does. The library's own sheets and
    /// questions close first, and whatever else shows over the library, such as the share sheet the
    /// links came from, is waited for: a sheet asked for meanwhile wouldn't show.
    private func openRequestedDownload() async {
        guard let request = model.downloadRequest else { return }
        if !showDownload {
            closeSheets()
            await untilNothingShowsOverTheLibrary()
            // A newer request takes over.
            guard !Task.isCancelled else { return }
        }
        model.downloadRequest = nil
        openDownload(into: currentScope.folderID, links: request.links)
    }

    /// Closes the library's sheets and questions as Cancel would: what Info or an editor holds unsaved
    /// goes.
    private func closeSheets() {
        newFolderItems = nil
        newPlaylistItems = nil
        info = nil
        folderDraft = nil
        moving = nil
        playlistDraft = nil
        addingToPlaylist = nil
        showSettings = false
        showImporter = false
        removing = nil
        removingWatched = nil
        deletingFolder = nil
    }

    /// Waits until nothing shows over the library, for a few seconds at most.
    private func untilNothingShowsOverTheLibrary() async {
        var waited = 0
        while Self.somethingShowsOverTheLibrary, waited < 20, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            waited += 1
        }
    }

    /// Whether a sheet, a question or a share sheet shows over the library's window.
    @MainActor private static var somethingShowsOverTheLibrary: Bool {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            .contains { $0.isKeyWindow && $0.rootViewController?.presentedViewController != nil }
    }

    /// Show, for an item the library has already: its list, with the item selected.
    private func showInList(_ video: Video) { model.reveal(video.id) }

    /// Shows the item a notification or Show asked for: its list, with the item selected.
    private func revealIfAsked() {
        guard let id = model.revealRequest, model.isAvailable else { return }
        model.revealRequest = nil
        guard let list = model.scope(showing: id) else { return }
        scope = list
        search = ""
        if isCompact { compactColumn = .content }
        // After the list has changed to that scope, which clears the selection.
        Task { @MainActor in selection = [id] }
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

/// Add to Playlist…: a playlist for the items, those already holding them all disabled, or a new one.
private struct PlaylistPickerSheet: View {
    let items: [UUID]
    @ObservedObject var model: LibraryModel
    /// Closes this sheet so a new playlist can be made for the items.
    let newPlaylist: ([UUID]) -> Void
    let added: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.playlists) { playlist in
                        Button { add(to: playlist.id) } label: {
                            Label(playlist.name, systemImage: Playlist.systemImage)
                        }
                        .disabled(playlist.adding(items) == playlist.items)
                        .accessibilityIdentifier("add-to-\(playlist.name)")
                    }
                    Button { newPlaylist(items) } label: { Label("New Playlist…", systemImage: "plus") }
                        .accessibilityIdentifier("add-to-new-playlist")
                } footer: {
                    Text("A playlist plays its items in the order you give them; each stays in its folder too.")
                }
            }
            .navigationTitle(items.count == 1 ? "Add to Playlist" : "Add \(items.count) items to Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func add(to playlist: UUID) {
        Task { await model.addToPlaylist(items, playlist: playlist) }
        added()
        dismiss()
    }
}

/// The change just made, with Undo, for a few seconds at the bottom of the lists.
private struct UndoBanner: View {
    let message: String
    let undo: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(message).font(.subheadline).lineLimit(2)
            Spacer(minLength: 8)
            Button("Undo", action: undo)
                .font(.subheadline.bold())
                .accessibilityIdentifier("undo-change")
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 12).padding(.bottom, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("undo-banner")
    }
}
