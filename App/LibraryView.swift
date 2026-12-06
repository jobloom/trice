import AVFoundation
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

    private var visible: [Video] {
        let filtered = model.videos.filter {
            (!continueOnly || $0.position > 0) && (search.isEmpty || $0.title.localizedStandardContains(search))
        }
        return continueOnly ? filtered.sorted { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) } : filtered
    }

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
                        if !continueOnly && search.isEmpty { importButton }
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
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(status.count > 1 ? "Importing \(status.index) of \(status.count): \(status.name)"
                                                  : "Importing \(status.name)")
                                .font(.footnote).lineLimit(2)
                            Spacer()
                            Button("Cancel") { model.cancelImport() }.font(.footnote)
                        }
                        ProgressView(value: status.fraction).accessibilityLabel("Import progress")
                    }
                    .padding().background(.bar)
                }
            }
            .navigationTitle("Trice")
            .searchable(text: $search, prompt: "Find a video")
            .toolbar { ToolbarItem(placement: .primaryAction) { importButton } }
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

    private func reimport(_ video: Video) {
        relinking = video
        showImporter = true
    }
}

/// Shown instead of the player when Trice's copy of a video is not on this device.
private struct MissingVideoView: View {
    let video: Video
    let canChange: Bool
    let reimport: () -> Void
    let remove: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Not on this device", systemImage: "exclamationmark.icloud")
        } description: {
            Text("Trice’s copy of “\(video.title)” isn’t on this device. Copies aren’t included in backups, "
                 + "so this happens after restoring one. Re-import the file to keep its name and progress, or remove it.")
        } actions: {
            if canChange {
                Button("Re-import…", action: reimport).buttonStyle(.borderedProminent)
                Button("Remove from library", role: .destructive, action: remove)
            }
        }
        .navigationTitle(video.title)
    }
}

private struct VideoRow: View {
    let video: Video
    let url: URL?
    let isMissing: Bool
    @State private var thumbnail: UIImage?

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(.indigo.opacity(0.12))
                if isMissing {
                    Image(systemName: "exclamationmark.icloud").foregroundStyle(.orange)
                } else if let thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFill()
                } else {
                    Image(systemName: "play.fill").foregroundStyle(.indigo)
                }
            }
            .frame(width: 96, height: 64).clipShape(RoundedRectangle(cornerRadius: 10)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(video.title).font(.headline).lineLimit(2)
                if isMissing {
                    Text("Not on this device. Re-import or remove it.").font(.caption).foregroundStyle(.orange)
                } else {
                    Text("\(Duration.seconds(video.duration).formatted(.time(pattern: .hourMinuteSecond))) · \(ByteCountFormatter.string(fromByteCount: video.byteCount, countStyle: .file))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if video.position > 0 {
                    ProgressView(value: video.progress).accessibilityLabel("Playback progress")
                    Text("Resume at \(Duration.seconds(video.position).formatted(.time(pattern: .hourMinuteSecond)))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 6)
        .task(id: isMissing ? nil : video.id) {
            guard !isMissing, let url else { return }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 320, height: 180)
            if let frame = try? await generator.image(at: .zero), !Task.isCancelled {
                thumbnail = UIImage(cgImage: frame.image)
            }
        }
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
