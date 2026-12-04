import AVFoundation
import Combine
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

@MainActor
private final class LibraryPresentation: ObservableObject {
    @Published var selected: UUID?
    @Published var search = ""
    @Published var showImporter = false
    @Published var continueOnly = false
    @Published var renaming: Video?
    @Published var removing: Video?
}

@MainActor
private final class ThumbnailPresentation: ObservableObject {
    @Published var image: ThumbnailImage?
}

@MainActor
private final class RenamePresentation: ObservableObject {
    @Published var title: String
    init(title: String) { self.title = title }
}

@MainActor
struct LibraryView: View {
    @ObservedObject var model: LibraryModel
    @StateObject private var presentation = LibraryPresentation()

    private var visible: [Video] {
        let filtered = model.videos.filter {
            (!presentation.continueOnly || $0.position > 0) && (presentation.search.isEmpty || $0.title.localizedStandardContains(presentation.search))
        }
        return presentation.continueOnly ? filtered.sorted { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) } : filtered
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
                Picker("Show videos", selection: $presentation.continueOnly) {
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
                        Label(presentation.search.isEmpty ? (presentation.continueOnly ? "All caught up" : "Make room for your favorites") : "No matching videos",
                              systemImage: presentation.search.isEmpty ? "play.rectangle" : "magnifyingglass")
                    } description: {
                        Text(presentation.search.isEmpty ? (presentation.continueOnly ? "Videos you start will appear here." : "Import a video to watch it offline. The original stays where it is.") : "Try another name or clear your search.")
                    } actions: {
                        if !presentation.continueOnly && presentation.search.isEmpty { importButton }
                    }
                } else {
                    List(selection: $presentation.selected) {
                        ForEach(visible) { video in
                            NavigationLink(value: video.id) {
                                VideoRow(video: video, url: model.localURL(for: video))
                            }
                            .contextMenu {
                                Button("Rename", systemImage: "pencil") { presentation.renaming = video }
                                Button("Remove from library", systemImage: "trash", role: .destructive) { presentation.removing = video }
                            }
                            .swipeActions {
                                Button("Remove", role: .destructive) { presentation.removing = video }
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
            .searchable(text: $presentation.search, prompt: "Find a video")
            .toolbar { ToolbarItem(placement: .primaryAction) { importButton } }
        } detail: {
            if let video = model.videos.first(where: { $0.id == presentation.selected }), let url = model.localURL(for: video) {
                PlayerScreen(video: video, url: url, model: model)
                .id(video.id)
                .toolbar {
                    Menu("Video actions", systemImage: "ellipsis.circle") {
                        Button("Rename", systemImage: "pencil") { presentation.renaming = video }
                        Button("Remove from library", systemImage: "trash", role: .destructive) { presentation.removing = video }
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
        .fileImporter(isPresented: $presentation.showImporter, allowedContentTypes: [.movie],
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await model.importFiles(urls) }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { model.problem = error.localizedDescription }
            }
        }
        .sheet(item: $presentation.renaming) { video in RenameVideo(video: video, model: model) }
        .confirmationDialog("Remove this video?", isPresented: Binding(
            get: { presentation.removing != nil }, set: { if !$0 { presentation.removing = nil } }
        ), titleVisibility: .visible) {
            if let video = presentation.removing {
                Button("Remove \(video.title)", role: .destructive) {
                    Task { await model.remove(video) }
                    presentation.removing = nil
                }
            }
            Button("Cancel", role: .cancel) { presentation.removing = nil }
        } message: {
            Text("This removes Trice’s copy and its playback progress. Your original file stays where it is.")
        }
        .alert("Something needs attention", isPresented: Binding(
            get: { model.problem != nil }, set: { if !$0 { model.problem = nil } }
        )) { Button("OK") { model.problem = nil } } message: { Text(model.problem ?? "") }
    }

    private var importButton: some View {
        Button("Import video", systemImage: "plus") { presentation.showImporter = true }
            .disabled(!model.isAvailable || model.importingName != nil)
            .accessibilityIdentifier("import-video")
    }

    #if os(macOS)
    private var importAction: (() -> Void)? {
        guard model.isAvailable, model.importingName == nil else { return nil }
        return { presentation.showImporter = true }
    }
    #endif
}

@MainActor
private struct VideoRow: View {
    let video: Video
    let url: URL?
    @StateObject private var presentation = ThumbnailPresentation()

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(.indigo.opacity(0.12))
                if let thumbnail = presentation.image {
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
                presentation.image = NSImage(cgImage: frame.image, size: .zero)
                #else
                presentation.image = UIImage(cgImage: frame.image)
                #endif
            }
        }
    }
}

@MainActor
private struct RenameVideo: View {
    let video: Video
    @ObservedObject var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var presentation: RenamePresentation

    init(video: Video, model: LibraryModel) {
        self.video = video
        self.model = model
        _presentation = StateObject(wrappedValue: RenamePresentation(title: video.title))
    }

    var body: some View {
        NavigationStack {
            Form { TextField("Video name", text: $presentation.title) }
                .navigationTitle("Rename video")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { Task { if await model.rename(video, to: presentation.title) { dismiss() } } }
                            .disabled(presentation.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || presentation.title.count > 200)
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
