import AVFoundation
import SwiftUI
import TriceCore
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
private typealias ThumbnailImage = NSImage
#else
import UIKit
private typealias ThumbnailImage = UIImage
#endif

struct LibraryView: View {
    @ObservedObject var model: LibraryModel
    @State private var selected: UUID?
    @State private var search = ""
    @State private var showImporter = false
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
                        Text(search.isEmpty ? (continueOnly ? "Videos you start will appear here." : "Import a video to watch it offline. The original stays where it is.") : "Try another name or clear your search.")
                    } actions: {
                        if !continueOnly && search.isEmpty { importButton }
                    }
                } else {
                    List(selection: $selected) {
                        ForEach(visible) { video in
                            NavigationLink(value: video.id) {
                                VideoRow(video: video, url: model.localURL(for: video))
                            }
                            .contextMenu {
                                Button("Rename", systemImage: "pencil") { renaming = video }
                                Button("Remove from library", systemImage: "trash", role: .destructive) { removing = video }
                            }
                            .swipeActions {
                                Button("Remove", role: .destructive) { removing = video }
                            }
                            .accessibilityHint("Open video. More actions include rename and remove.")
                        }
                    }
                    .listStyle(.plain)
                }
                if let name = model.importingName {
                    HStack { ProgressView(); Text("Importing \(name)").font(.footnote).lineLimit(2); Spacer() }
                        .padding().background(.bar)
                }
            }
            .navigationTitle("Trice")
            .searchable(text: $search, prompt: "Find a video")
            .toolbar { ToolbarItem(placement: .primaryAction) { importButton } }
        } detail: {
            if let video = model.videos.first(where: { $0.id == selected }), let url = model.localURL(for: video) {
                PlayerScreen(video: video, url: url, model: model)
                .id(video.id)
                .toolbar {
                    Menu("Video actions", systemImage: "ellipsis.circle") {
                        Button("Rename", systemImage: "pencil") { renaming = video }
                        Button("Remove from library", systemImage: "trash", role: .destructive) { removing = video }
                    }
                }
            } else {
                ContentUnavailableView("Pick something to watch", systemImage: "play.rectangle.on.rectangle",
                                       description: Text("Your library, at your pace."))
            }
        }
        #if os(macOS)
        .focusedSceneValue(\.importVideos, importAction)
        #endif
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.movie],
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await model.importFiles(urls) }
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
            Text("This removes Trice’s copy and its playback progress. Your original file stays where it is.")
        }
        .alert("Something needs attention", isPresented: Binding(
            get: { model.problem != nil }, set: { if !$0 { model.problem = nil } }
        )) { Button("OK") { model.problem = nil } } message: { Text(model.problem ?? "") }
    }

    private var importButton: some View {
        Button("Import video", systemImage: "plus") { showImporter = true }
            .disabled(!model.isAvailable || model.importingName != nil)
            .accessibilityIdentifier("import-video")
    }

    #if os(macOS)
    private var importAction: (() -> Void)? {
        guard model.isAvailable, model.importingName == nil else { return nil }
        return { showImporter = true }
    }
    #endif
}

private struct VideoRow: View {
    let video: Video
    let url: URL?
    @State private var thumbnail: ThumbnailImage?

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(.indigo.opacity(0.12))
                if let thumbnail {
                    #if os(macOS)
                    Image(nsImage: thumbnail).resizable().scaledToFill()
                    #else
                    Image(uiImage: thumbnail).resizable().scaledToFill()
                    #endif
                } else {
                    Image(systemName: "play.fill").foregroundStyle(.indigo)
                }
            }
            .frame(width: 96, height: 64).clipShape(RoundedRectangle(cornerRadius: 10)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(video.title).font(.headline).lineLimit(2)
                Text("\(Duration.seconds(video.duration).formatted(.time(pattern: .hourMinuteSecond))) · \(ByteCountFormatter.string(fromByteCount: video.byteCount, countStyle: .file))")
                    .font(.caption).foregroundStyle(.secondary)
                if video.position > 0 {
                    ProgressView(value: video.progress).accessibilityLabel("Playback progress")
                    Text("Resume at \(Duration.seconds(video.position).formatted(.time(pattern: .hourMinuteSecond)))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 6)
        .task(id: video.id) {
            guard let url else { return }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 320, height: 180)
            if let frame = try? await generator.image(at: .zero), !Task.isCancelled {
                #if os(macOS)
                thumbnail = NSImage(cgImage: frame.image, size: .zero)
                #else
                thumbnail = UIImage(cgImage: frame.image)
                #endif
            }
        }
    }
}

private struct RenameVideo: View {
    let video: Video
    @ObservedObject var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var title: String

    init(video: Video, model: LibraryModel) {
        self.video = video
        self.model = model
        _title = State(initialValue: video.title)
    }

    var body: some View {
        NavigationStack {
            Form { TextField("Video name", text: $title) }
                .navigationTitle("Rename video")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { Task { if await model.rename(video, to: title) { dismiss() } } }
                            .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || title.count > 200)
                    }
                }
        }
        #if os(macOS)
        .frame(width: 420, height: 180)
        #else
        .presentationDetents([.medium])
        #endif
    }
}
