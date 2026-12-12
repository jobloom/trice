import SwiftUI
import TriceCore

/// Get Info (⌘I on the Mac, Info on iPhone and iPad): edits an item's title, its artist or channel
/// and its folder, in one change that Undo takes back, and shows what Trice knows of it.
struct InfoSheet: View {
    let video: Video
    @ObservedObject var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @ViewState private var title: String
    @ViewState private var artist: String
    @ViewState private var folderID: UUID?
    /// Shown in the sheet: an alert from the window cannot appear over it.
    @ViewState private var error: String?
    @ViewState private var isSaving = false

    init(video: Video, model: LibraryModel) {
        self.video = video
        self.model = model
        _title = ViewState(initialValue: video.title)
        _artist = ViewState(initialValue: video.channel ?? "")
        _folderID = ViewState(initialValue: video.folderID)
    }

    private var canSave: Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return !isSaving && !trimmed.isEmpty && trimmed.count <= 200 && artist.count <= 200
    }

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section { fields }
                Section { details }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            if let error {
                Text(error).font(.callout).foregroundStyle(.red).padding(.horizontal, 20)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
                    .accessibilityIdentifier("save-info")
            }
            .padding(.horizontal, 20).padding(.bottom, 16)
        }
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        #else
        NavigationStack {
            Form {
                Section { fields }
                Section("Details") { details }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            .navigationTitle("Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!canSave)
                        .accessibilityIdentifier("save-info")
                }
            }
        }
        .presentationDetents([.medium, .large])
        #endif
    }

    @ViewBuilder private var fields: some View {
        TextField("Title", text: $title, prompt: Text("Title"))
            .accessibilityIdentifier("info-title")
        TextField("Artist", text: $artist, prompt: Text("Artist or channel"))
            .accessibilityIdentifier("info-artist")
        FolderPicker(title: "Folder", folders: model.folders, selection: $folderID)
    }

    @ViewBuilder private var details: some View {
        LabeledContent("Kind", value: video.playbackKind(among: model.folders) == .music ? "Music" : "Video")
        LabeledContent("Length", value: TimeSlider.time(video.duration))
        if model.missing.contains(video.id) {
            LabeledContent("Size", value: "Not on \(ThisDevice.name)")
        } else {
            LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: video.byteCount, countStyle: .file))
        }
        LabeledContent("Added", value: video.importedAt.formatted(date: .abbreviated, time: .shortened))
        LabeledContent("Last Played", value: video.lastPlayedAt?.formatted(date: .abbreviated, time: .shortened) ?? "Never")
        if video.playbackKind(among: model.folders) == .video {
            LabeledContent("Watched", value: video.watchedAt?.formatted(date: .abbreviated, time: .shortened) ?? "Not yet")
        }
        if let source = video.sourceURL {
            LabeledContent("Source") {
                Link(source.host().map { $0 + source.path() } ?? source.absoluteString, destination: source)
                    .lineLimit(1).truncationMode(.middle)
            }
        }
    }

    private func save() {
        guard canSave else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            error = await model.editDetails(of: video, title: title, artist: artist, folderID: folderID)
            if error == nil { dismiss() }
        }
    }
}
