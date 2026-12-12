import SwiftUI
import TriceCore

// Playlists and the queue (#9, P2-1), on the Mac, iPhone and iPad: the playlist sheet, Add to
// Playlist, and Playing Next, which shows what plays after the item playing: the items put in with
// Play Next and Add to Queue, then the rest of the list.

extension Playlist {
    static let systemImage = "music.note.list"
}

/// A playlist being made, perhaps for items, or renamed, while its sheet is open.
@Observable @MainActor
final class PlaylistDraft: Identifiable {
    enum Purpose {
        /// A new playlist, holding these items.
        case create(adding: [UUID])
        case rename(Playlist)
    }

    let id = UUID()
    let purpose: Purpose
    var name: String
    /// Shown in the sheet: an alert from the window cannot appear over it.
    var error: String?
    var isSaving = false

    init(_ purpose: Purpose) {
        self.purpose = purpose
        if case let .rename(playlist) = purpose { name = playlist.name } else { name = "" }
    }

    var renaming: Playlist? {
        if case let .rename(playlist) = purpose { return playlist }
        return nil
    }

    var items: [UUID] {
        if case let .create(items) = purpose { return items }
        return []
    }
}

/// Making a playlist, perhaps with items in it, or renaming one: a name.
struct PlaylistEditor: View {
    @Bindable var draft: PlaylistDraft
    @ObservedObject var model: LibraryModel
    /// Called with a playlist once it is made, so the list can show it.
    var created: (Playlist) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss

    private var heading: String { draft.renaming == nil ? "New Playlist" : "Rename Playlist" }

    /// What is wrong with the name as typed, except that it is empty, which only disables saving.
    private var nameProblem: String? {
        do {
            _ = try Playlist.validatedName(draft.name, among: model.playlists, renaming: draft.renaming?.id)
            return nil
        } catch LibraryError.emptyPlaylistName {
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private var canSave: Bool {
        !draft.isSaving && (try? Playlist.validatedName(draft.name, among: model.playlists, renaming: draft.renaming?.id)) != nil
    }

    private var explanation: String {
        let count = draft.items.count
        let start = count == 0 ? "" : count == 1 ? "The item selected goes in it. " : "The \(count) items selected go in it. "
        return start + "A playlist plays its items in the order you give them; each stays in its folder too."
    }

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 14) {
            Text(heading).font(.headline)
            TextField("Name", text: $draft.name, prompt: Text("Playlist name"))
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
                .accessibilityIdentifier("playlist-name")
            if draft.renaming == nil {
                Text(explanation).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let message = draft.error ?? nameProblem {
                Text(message).font(.callout).foregroundStyle(.red).accessibilityIdentifier("playlist-problem")
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(draft.renaming == nil ? "Create" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
                    .accessibilityIdentifier("save-playlist")
            }
        }
        .padding(20)
        .frame(width: 400)
        #else
        NavigationStack {
            Form {
                Section {
                    TextField("Playlist name", text: $draft.name)
                        .submitLabel(.done)
                        .onSubmit(save)
                        .accessibilityIdentifier("playlist-name")
                } footer: {
                    if let message = draft.error ?? nameProblem {
                        Text(message).foregroundStyle(.red).accessibilityIdentifier("playlist-problem")
                    } else if draft.renaming == nil {
                        Text(explanation)
                    }
                }
            }
            .navigationTitle(heading)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(draft.renaming == nil ? "Create" : "Save") { save() }
                        .disabled(!canSave)
                        .accessibilityIdentifier("save-playlist")
                }
            }
        }
        .presentationDetents([.medium])
        #endif
    }

    private func save() {
        guard canSave else { return }
        draft.isSaving = true
        Task {
            defer { draft.isSaving = false }
            switch draft.purpose {
            case let .create(items):
                switch await model.createPlaylist(named: draft.name, adding: items) {
                case let .success(playlist):
                    created(playlist)
                    dismiss()
                case let .failure(failure):
                    draft.error = failure.localizedDescription
                }
            case let .rename(playlist):
                draft.error = await model.renamePlaylist(playlist, to: draft.name)
                if draft.error == nil { dismiss() }
            }
        }
    }
}

/// Add to Playlist: each playlist, those already holding every item disabled, then a new playlist.
struct AddToPlaylistMenuItems: View {
    let playlists: [Playlist]
    let items: [UUID]
    let add: (UUID) -> Void
    let newPlaylist: () -> Void

    var body: some View {
        ForEach(playlists) { playlist in
            Button { add(playlist.id) } label: { Label(playlist.name, systemImage: Playlist.systemImage) }
                .disabled(playlist.adding(items) == playlist.items)
        }
        if !playlists.isEmpty { Divider() }
        Button("New Playlist…", action: newPlaylist)
    }
}

// MARK: Playing Next

/// Playing Next, as Music shows its queue: the item playing; the items put in with Play Next and Add
/// to Queue, which can be reordered, taken out and cleared; then the rest of the list the queue
/// started in. A double-click, or a tap on iPhone and iPad, plays an item at once.
struct QueueView: View {
    @ObservedObject var model: LibraryModel

    /// One row: an item in a section, so an item in both is told apart.
    private struct Entry: Identifiable, Hashable {
        enum Section: Hashable { case added, list }
        let section: Section
        let item: UUID
        let index: Int
        var id: String { "\(section == .added ? "added" : "list")-\(index)-\(item.uuidString)" }
    }

    @ViewState private var selection = Set<String>()

    var body: some View {
        let upcoming = model.upcoming
        let added = upcoming.added.enumerated().map { Entry(section: .added, item: $1, index: $0) }
        let list = upcoming.list.enumerated().map { Entry(section: .list, item: $1, index: $0) }
        #if os(macOS)
        content(added: added, list: list)
            .frame(width: 380, height: 460)
        #else
        NavigationStack {
            content(added: added, list: list)
                .navigationTitle("Playing Next")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { model.showsQueue = false } }
                    if !added.isEmpty { ToolbarItem(placement: .primaryAction) { EditButton() } }
                }
        }
        .presentationDetents([.medium, .large])
        #endif
    }

    @ViewBuilder private func content(added: [Entry], list: [Entry]) -> some View {
        if model.nowPlaying == nil {
            ContentUnavailableView("Nothing playing", systemImage: "list.bullet",
                                   description: Text("Play something, then choose Play Next or Add to Queue in an item’s menu."))
        } else {
            List(selection: $selection) {
                if let video = model.videos.first(where: { $0.id == model.nowPlaying }) {
                    Section("Now Playing") {
                        row(video).selectionDisabled()
                    }
                }
                Section {
                    if added.isEmpty {
                        Text("Items you choose Play Next or Add to Queue for play here, before the list goes on.")
                            .font(.callout).foregroundStyle(.secondary)
                            .selectionDisabled()
                    }
                    ForEach(added) { entry in
                        if let video = video(entry.item) { row(video).tag(entry.id) }
                    }
                    .onMove { offsets, destination in model.moveInQueue(fromOffsets: offsets, toOffset: destination) }
                    .onDelete { offsets in model.removeFromQueue(Set(offsets.map { added[$0].item })) }
                } header: {
                    HStack {
                        Text("Playing Next")
                        Spacer()
                        if !added.isEmpty {
                            Button("Clear") { model.clearQueue() }
                                .buttonStyle(.borderless)
                                .accessibilityIdentifier("clear-queue")
                        }
                    }
                }
                if !list.isEmpty {
                    Section("Then from “\(model.queue.map { model.title(of: $0.scope) } ?? "the list")”") {
                        ForEach(list) { entry in
                            if let video = video(entry.item) { row(video).tag(entry.id) }
                        }
                    }
                }
            }
            .contextMenu(forSelectionType: String.self) { ids in
                let entries = (added + list).filter { ids.contains($0.id) }
                if let first = entries.first {
                    Button("Play") { model.playFromQueue(first.item) }
                    let removable = entries.filter { $0.section == .added }
                    if !removable.isEmpty {
                        Button("Remove from Queue") { model.removeFromQueue(Set(removable.map(\.item))) }
                    }
                }
            } primaryAction: { ids in
                if let first = (added + list).first(where: { ids.contains($0.id) }) { model.playFromQueue(first.item) }
            }
            #if os(macOS)
            .onDeleteCommand {
                model.removeFromQueue(Set(added.filter { selection.contains($0.id) }.map(\.item)))
                selection = []
            }
            #endif
            .accessibilityIdentifier("queue-list")
        }
    }

    private func video(_ id: UUID) -> Video? { model.videos.first { $0.id == id } }

    private func row(_ video: Video) -> some View {
        HStack(spacing: 10) {
            ItemThumbnail(video: video, thumbnails: model.thumbnails, maxPixels: ItemThumbnail.rowPixels,
                          placeholder: video.isAudio ? "music.note" : "play.fill", cornerRadius: 6)
                .frame(width: 48, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(video.title).lineLimit(1)
                Text(([video.channel, TimeSlider.time(video.duration)] as [String?]).compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(video.title + ", " + TimeSlider.spoken(video.duration))
        .accessibilityIdentifier("queue-" + video.title)
    }
}
