import SwiftUI
import TriceCore
import UniformTypeIdentifiers

struct LibraryView: View {
    @ObservedObject var model: LibraryModel
    @State private var search = ""
    @State private var showImporter = false
    /// Set while the file picker chooses a new copy for a video that is not on this device.
    @State private var relinking: Video?
    @State private var continueOnly = false
    @State private var renaming: Video?
    @State private var removing: Video?
    @State private var showDownload = false

    private var visible: [Video] { model.videos(matching: search, continueOnly: continueOnly) }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "play.rectangle.on.rectangle.fill")
                        .font(.largeTitle).foregroundStyle(.indigo)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Your own screen").font(.headline)
                        Text("Saved here. Ready when you are.").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding()
                Picker("Show videos", selection: $continueOnly) {
                    Text("All videos").tag(false)
                    Text("Continue watching").tag(true)
                }
                .pickerStyle(.segmented).padding(.horizontal).padding(.bottom, 8)
                if model.isReadOnly {
                    Label("This library was saved by a newer version of Trice. You can watch your videos; "
                          + "update Trice to import, rename or remove them, or to save progress.", systemImage: "lock")
                        .font(.footnote).foregroundStyle(.secondary)
                        .padding(.horizontal).padding(.bottom, 8)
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
                } else if visible.isEmpty {
                    ContentUnavailableView {
                        Label(search.isEmpty ? (continueOnly ? "All caught up" : "Make room for your favorites") : "No matching videos",
                              systemImage: search.isEmpty ? "play.rectangle" : "magnifyingglass")
                    } description: {
                        Text(search.isEmpty ? (continueOnly ? "Videos you start will appear here." : "Import a video from Files to watch it offline. The original stays where it is.") : "Try another name or clear your search.")
                    } actions: {
                        if !continueOnly && search.isEmpty {
                            importButton
                            if model.downloads != nil { downloadButton }
                        }
                    }
                } else {
                    List(selection: $model.selected) {
                        ForEach(visible) { video in
                            let isMissing = model.missing.contains(video.id)
                            NavigationLink(value: video.id) {
                                VideoRow(video: video, url: model.localURL(for: video), isMissing: isMissing)
                            }
                            .contextMenu {
                                if !model.isReadOnly {
                                    if isMissing {
                                        Button("Re-import…", systemImage: "square.and.arrow.down") { reimport(video) }
                                    }
                                    Button("Rename", systemImage: "pencil") { renaming = video }
                                    Button("Remove from library", systemImage: "trash", role: .destructive) { removing = video }
                                }
                            }
                            .swipeActions {
                                if !model.isReadOnly {
                                    // Not .destructive: that role animates the row away before Remove is confirmed.
                                    Button("Remove", systemImage: "trash") { removing = video }.tint(.red)
                                }
                            }
                            .accessibilityHint(isMissing ? "Not on this device. Open it to re-import or remove it."
                                                         : "Open video. More actions include rename and remove.")
                        }
                    }
                    .listStyle(.plain)
                }
                if let status = model.importing {
                    ImportProgressBar(status: status) { model.cancelImport() }
                }
                if let downloads = model.downloads { DownloadsBar(downloads: downloads) }
            }
            .navigationTitle("Trice")
            .searchable(text: $search, prompt: "Find a video")
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if model.downloads != nil { downloadButton }
                    importButton
                }
            }
        } detail: {
            if let video = model.videos.first(where: { $0.id == model.selected }) {
                Group {
                    if model.missing.contains(video.id) {
                        MissingVideoView(video: video, canChange: !model.isReadOnly,
                                         reimport: { reimport(video) }, remove: { removing = video })
                    } else if let playback = model.playback, playback.videoID == video.id {
                        PlayerScreen(video: video, playback: playback)
                    } else {
                        ProgressView()
                    }
                }
                .id(video.id)
                .toolbar {
                    if !model.isReadOnly {
                        Menu("Video actions", systemImage: "ellipsis.circle") {
                            Button("Rename", systemImage: "pencil") { renaming = video }
                            Button("Remove from library", systemImage: "trash", role: .destructive) { removing = video }
                        }
                    }
                }
            } else {
                ContentUnavailableView("Pick something to watch", systemImage: "play.rectangle.on.rectangle",
                                       description: Text("Your library, at your pace."))
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.movie],
                      allowsMultipleSelection: relinking == nil) { result in
            switch result {
            case .success(let urls):
                model.startImport(urls, replacing: relinking)
                relinking = nil
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { model.problem = error.localizedDescription }
            }
        }
        .sheet(item: $renaming) { video in RenameVideo(video: video, model: model) }
        .sheet(isPresented: $showDownload) {
            if let downloads = model.downloads { DownloadSheet(downloads: downloads) }
        }
        .confirmationDialog("Remove this video?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible) {
            if let video = removing {
                Button("Remove \(video.title)", role: .destructive) {
                    Task { await model.remove(video) }
                    removing = nil
                }
            }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: {
            Text("This removes Trice’s copy and its playback progress. Your original file stays in Files.")
        }
        .alert("Something needs attention", isPresented: Binding(
            get: { model.problem != nil }, set: { if !$0 { model.problem = nil } }
        )) { Button("OK") { model.problem = nil } } message: { Text(model.problem ?? "") }
    }

    private var importButton: some View {
        Button("Import video", systemImage: "plus") {
            relinking = nil
            showImporter = true
        }
            .disabled(!model.isAvailable || model.isReadOnly || model.importing != nil)
            .accessibilityIdentifier("import-video")
    }

    /// Opens the download sheet, which shows the personal-use notice until it is accepted. While a
    /// download runs the sheet can look up the next video, and Download waits for it.
    private var downloadButton: some View {
        Button("Download from YouTube", systemImage: "arrow.down.circle") { showDownload = true }
            .disabled(model.isReadOnly)
            .accessibilityIdentifier("download-video")
    }

    private func reimport(_ video: Video) {
        relinking = video
        showImporter = true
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
