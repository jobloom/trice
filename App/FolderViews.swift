import SwiftUI
import TriceCore

/// Folder views the iPhone, iPad and Mac libraries share: the folder sheet, Move to, the folder
/// picker of imports and downloads, the empty lists, the sort menu and the upgrade's hint.
extension Folder {
    var systemImage: String { kind == .music ? "music.note" : "film" }
}

extension Folder.Kind {
    var title: String { self == .music ? "Music" : "Videos" }
}

extension ItemOrder {
    var title: String {
        switch self {
        case .title: "Title"
        case .oldestFirst: "Date Added, Oldest First"
        case .newestFirst: "Date Added, Newest First"
        case .lastPlayed: "Last Played"
        }
    }
}

extension LibraryModel {
    /// A list's name in the sidebar and above it.
    func title(of scope: LibraryScope) -> String {
        switch scope {
        case .all: "All"
        case .continueWatching: "Continue Watching"
        case .unfiled: "Unfiled"
        case let .folder(id): folder(id)?.name ?? "Folder"
        }
    }

    func systemImage(of scope: LibraryScope) -> String {
        switch scope {
        case .all: "rectangle.stack"
        case .continueWatching: "play.circle"
        case .unfiled: "tray"
        case let .folder(id): folder(id)?.systemImage ?? "folder"
        }
    }

    /// How UI tests find a list in the sidebar: all, continue, unfiled, or folder-<name>.
    func identifier(of scope: LibraryScope) -> String {
        scope.folderID.map { "folder-" + (folder($0)?.name ?? $0.uuidString) } ?? scope.key
    }

    /// The folder the items in `ids` share: `.some(nil)` when all are Unfiled, nil when they differ.
    func sharedFolder(of ids: Set<UUID>) -> UUID?? {
        let folders = Set(videos.filter { ids.contains($0.id) }.map(\.folderID))
        return folders.count == 1 ? folders.first : nil
    }
}

/// Items waiting for Remove's confirmation, or for a folder to move to.
struct ItemSet: Identifiable {
    let ids: Set<UUID>
    var id: String { ids.map(\.uuidString).sorted().joined(separator: ",") }

    init(_ ids: Set<UUID>) { self.ids = ids }
}

/// A sidebar row: a list's name and symbol, and how many items it holds.
struct ScopeLabel: View {
    let title: String
    let systemImage: String
    let count: Int

    var body: some View {
        Label(title, systemImage: systemImage)
            .badge(count)
            // One element, so its identifier and label are where a tap or VoiceOver lands.
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(title), \(count == 1 ? "1 item" : "\(count) items")")
    }
}

/// A folder being made, perhaps for items to move into it, or renamed and given another kind, while
/// its sheet is open.
@Observable @MainActor
final class FolderDraft: Identifiable {
    enum Purpose {
        case create(moving: Set<UUID>)
        case edit(Folder)
    }

    let id = UUID()
    let purpose: Purpose
    var name: String
    var kind: Folder.Kind
    /// Shown in the sheet: an alert from the window cannot appear over it.
    var error: String?
    var isSaving = false

    init(_ purpose: Purpose) {
        self.purpose = purpose
        if case let .edit(folder) = purpose {
            name = folder.name
            kind = folder.kind
        } else {
            name = ""
            kind = .video
        }
    }

    var editing: Folder? {
        if case let .edit(folder) = purpose { return folder }
        return nil
    }
}

/// Making a folder, or renaming one and changing its kind: a name and Videos or Music.
struct FolderEditor: View {
    @Bindable var draft: FolderDraft
    @ObservedObject var model: LibraryModel
    /// Called with a folder once it is made, so the list can show it.
    var created: (Folder) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss

    private var heading: String { draft.editing == nil ? "New Folder" : "Edit Folder" }

    /// What is wrong with the name as typed, except that it is empty, which only disables saving.
    private var nameProblem: String? {
        do {
            _ = try Folder.validatedName(draft.name, among: model.folders, renaming: draft.editing?.id)
            return nil
        } catch LibraryError.emptyFolderName {
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private var canSave: Bool {
        !draft.isSaving && (try? Folder.validatedName(draft.name, among: model.folders, renaming: draft.editing?.id)) != nil
    }

    private var kindExplanation: String {
        draft.kind == .music
            ? "A Music folder lists songs in the order you add them and keeps them out of Continue Watching."
            : "A Video folder lists videos by title, so a series stays in order, and remembers where you stopped."
    }

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 14) {
            Text(heading).font(.headline)
            TextField("Name", text: $draft.name, prompt: Text("Folder name"))
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
                .accessibilityIdentifier("folder-name")
            kindPicker.pickerStyle(.segmented)
            Text(kindExplanation).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let message = draft.error ?? nameProblem {
                Text(message).font(.callout).foregroundStyle(.red).accessibilityIdentifier("folder-problem")
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(draft.editing == nil ? "Create" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
                    .accessibilityIdentifier("save-folder")
            }
        }
        .padding(20)
        .frame(width: 400)
        #else
        NavigationStack {
            Form {
                Section {
                    TextField("Folder name", text: $draft.name)
                        .submitLabel(.done)
                        .onSubmit(save)
                        .accessibilityIdentifier("folder-name")
                } footer: {
                    if let message = draft.error ?? nameProblem {
                        Text(message).foregroundStyle(.red).accessibilityIdentifier("folder-problem")
                    }
                }
                Section {
                    kindPicker.pickerStyle(.segmented)
                } footer: {
                    Text(kindExplanation)
                }
            }
            .navigationTitle(heading)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(draft.editing == nil ? "Create" : "Save") { save() }
                        .disabled(!canSave)
                        .accessibilityIdentifier("save-folder")
                }
            }
        }
        .presentationDetents([.medium])
        #endif
    }

    private var kindPicker: some View {
        Picker("Kind", selection: $draft.kind) {
            Label(Folder.Kind.video.title, systemImage: "film").tag(Folder.Kind.video)
            Label(Folder.Kind.music.title, systemImage: "music.note").tag(Folder.Kind.music)
        }
        .accessibilityIdentifier("folder-kind")
    }

    private func save() {
        guard canSave else { return }
        draft.isSaving = true
        Task {
            defer { draft.isSaving = false }
            switch draft.purpose {
            case let .create(items):
                switch await model.createFolder(named: draft.name, kind: draft.kind, moving: items) {
                case let .success(folder):
                    created(folder)
                    dismiss()
                case let .failure(failure):
                    draft.error = failure.localizedDescription
                }
            case let .edit(folder):
                draft.error = await model.updateFolder(folder, name: draft.name, kind: draft.kind)
                if draft.error == nil { dismiss() }
            }
        }
    }
}

/// Move to: Unfiled and each folder, the one the items are already in disabled, then a new folder.
struct MoveMenuItems: View {
    let folders: [Folder]
    /// The folder every item is in, `.some(nil)` for Unfiled, or nil when they differ.
    let current: UUID??
    let move: (UUID?) -> Void
    let newFolder: () -> Void

    var body: some View {
        Button { move(nil) } label: { Label("Unfiled", systemImage: "tray") }
            .disabled(current == .some(nil))
        if !folders.isEmpty { Divider() }
        ForEach(folders) { folder in
            Button { move(folder.id) } label: { Label(folder.name, systemImage: folder.systemImage) }
                .disabled(current == .some(folder.id))
        }
        Divider()
        Button("New Folder…", action: newFolder)
    }
}

/// Where an import or download goes: Unfiled or one of the folders.
struct FolderPicker: View {
    let title: String
    let folders: [Folder]
    @Binding var selection: UUID?

    var body: some View {
        Picker(title, selection: $selection) {
            Label("Unfiled", systemImage: "tray").tag(UUID?.none)
            ForEach(folders) { folder in
                Label(folder.name, systemImage: folder.systemImage).tag(Optional(folder.id))
            }
        }
        .accessibilityIdentifier("destination-folder")
    }
}

/// The order of the list on screen.
struct SortMenu: View {
    @ObservedObject var model: LibraryModel
    let scope: LibraryScope

    var body: some View {
        Menu {
            Picker("Sort By", selection: Binding(get: { model.order(for: scope) },
                                                 set: { model.setOrder($0, for: scope) })) {
                ForEach(ItemOrder.allCases, id: \.self) { order in Text(order.title).tag(order) }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Sort By", systemImage: "arrow.up.arrow.down")
        }
        .help("Sort this list")
        .accessibilityIdentifier("sort-menu")
    }
}

/// A list with nothing to show: the first launch, an empty folder, nothing unfiled or started,
/// or no match for the search.
struct ScopeEmptyView: View {
    let scope: LibraryScope
    let title: String
    let libraryIsEmpty: Bool
    let search: String
    let canAdd: Bool
    let importFiles: () -> Void
    let download: (() -> Void)?

    var body: some View {
        content
            // The list's column can be narrow: the text wraps, and the buttons stack.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 12)
    }

    @ViewBuilder private var content: some View {
        if !search.isEmpty {
            ContentUnavailableView.search(text: search)
        } else if libraryIsEmpty, scope == .all {
            ContentUnavailableView {
                Label("Make room for your favorites", systemImage: "play.rectangle")
            } description: {
                #if os(macOS)
                Text("Import a video, or drop one here, to watch it in Trice. The original stays where it is.")
                #else
                Text("Import a video from Files to watch it offline. The original stays where it is.")
                #endif
            } actions: { addButtons }
        } else {
            switch scope {
            case .continueWatching:
                ContentUnavailableView("All caught up", systemImage: "checkmark.circle",
                                       description: Text("Videos you start will appear here."))
            case .unfiled:
                ContentUnavailableView {
                    Label("Nothing unfiled", systemImage: "tray")
                } description: {
                    Text("Every item is in a folder. Items you add without choosing a folder appear here.")
                } actions: { addButtons }
            case .folder:
                ContentUnavailableView {
                    Label("“\(title)” is empty", systemImage: "folder")
                } description: {
                    #if os(macOS)
                    Text("Drag items here from another list, or choose Move to in an item’s menu. "
                         + "Imports and downloads can go straight into this folder too.")
                    #else
                    Text("Choose Move to in an item’s menu to put it here. "
                         + "Imports and downloads can go straight into this folder too.")
                    #endif
                } actions: { addButtons }
            case .all:
                ContentUnavailableView("No items", systemImage: "rectangle.stack")
            }
        }
    }

    @ViewBuilder private var addButtons: some View {
        #if os(macOS)
        VStack {
            Button("Import Videos…", action: importFiles).disabled(!canAdd)
            if let download { Button("Download from YouTube…", action: download).disabled(!canAdd) }
        }
        #else
        Button("Import video", systemImage: "plus", action: importFiles).disabled(!canAdd)
        if let download { Button("Download from YouTube", systemImage: "arrow.down.circle", action: download).disabled(!canAdd) }
        #endif
    }
}

/// Shown once in the Videos folder the upgrade filed every item into, until it is dismissed.
struct SortingHint: View {
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "music.note").foregroundStyle(.tint).accessibilityHidden(true)
            #if os(macOS)
            Text("Drag music videos to Music to play them as music.")
            #else
            Text("Move music videos to Music to play them as music.")
            #endif
            Spacer(minLength: 0)
            Button("Dismiss", systemImage: "xmark", action: dismiss)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .accessibilityIdentifier("dismiss-sorting-hint")
        }
        .font(.callout)
        .padding(10)
        .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 10).padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sorting-hint")
    }
}
