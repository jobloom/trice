import SwiftUI
import TriceCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// What comes into the library and what can go wrong on the way (#9's Downloads and import stream):
// imports wait in a queue instead of bouncing (P1-7), a file the library has already is asked about
// first (P1-5), and a problem with work in the background shows in a banner below the list instead
// of an alert over what plays (P1-8).

/// One import: files picked, dropped or pasted, into a folder (nil: Unfiled), or one file to
/// become a missing item's new copy.
struct ImportRequest {
    var urls: [URL]
    var folderID: UUID?
    var target: Video? = nil
    /// The video subtitle files among `urls` go with when no video of the import is theirs.
    var subtitlesFor: UUID? = nil
    /// The playlist the imported items join, at its end: the one on screen when they were dropped,
    /// pasted or picked.
    var playlistID: UUID? = nil
    /// The Trice transfer the files come from (LibraryTransfer.swift): each goes into its own folder,
    /// with what the transfer says of it, and `folderID` doesn't count.
    var transfer: TransferImport? = nil
    /// Called once the request is done, imported or not, for whoever waits for it.
    var done: (@MainActor () -> Void)? = nil
}

/// A file an import couldn't add, and why.
struct ImportFailure {
    let file: URL
    let error: any Error

    /// Whether importing it again might work: not for a file Trice can't import or play at all.
    var mightWorkAgain: Bool {
        switch error as? LibraryError {
        case .unsupportedFileType?, .invalidVideo?: false
        default: true
        }
    }
}

/// A problem with work that went on in the background: an import, the repairs made at launch,
/// saving progress. A banner below the list says it, with its details and, when trying again may
/// help, Retry; it never interrupts what plays. An alert is only for what the person just did.
struct BackgroundProblem: Identifiable {
    let id = UUID()
    let message: String
    var details: [String] = []
    var retry: (@MainActor () -> Void)? = nil
}

/// Files about to be imported that the library has already, by their name and size or their
/// content: the person skips them, imports them again, or goes to the item.
struct DuplicateImport: Identifiable {
    let id = UUID()
    /// Every file of the import.
    let request: ImportRequest
    /// The files the library has, each with the item it is and the list that item is in.
    let matches: [(file: URL, video: Video, place: String)]

    /// The files of the import the library doesn't have.
    var others: [URL] { request.urls.filter { url in !matches.contains { $0.file == url } } }

    var title: String {
        if request.urls.count == 1, let match = matches.first {
            return "“\(match.file.lastPathComponent)” is already in \(match.place)"
        }
        if others.isEmpty { return "These \(matches.count) files are already in your library" }
        return matches.count == 1 ? "1 of these \(request.urls.count) files is already in your library"
                                  : "\(matches.count) of these \(request.urls.count) files are already in your library"
    }

    var message: String {
        if matches.count == 1, let match = matches.first {
            let added = match.video.importedAt.formatted(date: .abbreviated, time: .omitted)
            let again = others.isEmpty ? "Import it again only to have a second copy." : "The others aren't, and are imported."
            return "It was added on \(added) as “\(match.video.title)”. " + again
        }
        let names = matches.prefix(4).map { "“\($0.file.lastPathComponent)”" }
        let more = matches.count > 4 ? " and \(matches.count - 4) more" : ""
        return "Already there: " + names.joined(separator: ", ") + more + "."
    }
}

extension LibraryModel {
    // MARK: Imports

    /// Starts importing in the background of the app, into a folder or with nil into Unfiled;
    /// `cancelImport()` stops it. A second import waits for the one running. Files the library has
    /// already are asked about first (`duplicateImport`), and a file still waiting to be imported
    /// isn't added twice. With `target`, the first file becomes that video's new copy and keeps its
    /// name, progress and folder. Subtitle files among `urls` go with the video they are named for,
    /// or the one video imported with them, else with `subtitlesFor`. With `playlistID`, the items
    /// imported join that playlist too.
    func startImport(_ urls: [URL], into folderID: UUID? = nil, replacing target: Video? = nil,
                     subtitlesFor fallback: UUID? = nil, playlist playlistID: UUID? = nil) {
        guard !urls.isEmpty else { return }
        if let target {
            return enqueueImport(ImportRequest(urls: Array(urls.prefix(1)), folderID: nil, target: target))
        }
        // A Trice transfer, from another device, brings its items with their own folders.
        for package in urls where Transfer.isTransfer(package) { importTransfer(at: package) }
        let urls = urls.filter { !Transfer.isTransfer($0) }
        guard !urls.isEmpty else { return }
        let queued = Set(importQueue.flatMap(\.urls).map(\.standardizedFileURL))
        let files = urls.filter { !queued.contains($0.standardizedFileURL) }
        guard !files.isEmpty, let library = openLibrary else { return }
        let videos = videos
        let media = files.filter { !SubtitleFile.isSubtitle($0) }
        Task {
            let found = await Task.detached { LibraryModel.duplicates(of: media, in: videos, library: library) }.value
            let request = ImportRequest(urls: files, folderID: folderID, subtitlesFor: fallback, playlistID: playlistID)
            guard !found.isEmpty else { return enqueueImport(request) }
            duplicateImport = DuplicateImport(request: request,
                                              matches: found.map { (file: $0.0, video: $0.1, place: place(of: $0.1)) })
        }
    }

    /// The person's answer to `duplicateImport`: skip the files the library has, import them all
    /// again, or with nil import nothing.
    func resolve(_ duplicate: DuplicateImport, _ choice: DuplicateChoice?) {
        if duplicateImport?.id == duplicate.id { duplicateImport = nil }
        switch choice {
        case .skip?:
            let others = ImportRequest(urls: duplicate.others, folderID: duplicate.request.folderID,
                                       subtitlesFor: duplicate.request.subtitlesFor, playlistID: duplicate.request.playlistID,
                                       transfer: duplicate.request.transfer)
            enqueueImport(others)
        case .importAll?: enqueueImport(duplicate.request)
        case nil: duplicate.request.transfer?.finish()
        }
    }

    enum DuplicateChoice { case skip, importAll }

    /// Imports `urls` and returns once they are in the library or failed, after any import ahead of
    /// them. Unlike `startImport`, it asks nothing about duplicates.
    func importFiles(_ urls: [URL], into folderID: UUID? = nil, replacing target: Video? = nil,
                     subtitlesFor fallback: UUID? = nil) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            enqueueImport(ImportRequest(urls: urls, folderID: folderID, target: target, subtitlesFor: fallback,
                                        done: { continuation.resume() }))
        }
    }

    /// Adds an import to the queue, and starts the queue unless it runs.
    func enqueueImport(_ request: ImportRequest) {
        guard !request.urls.isEmpty else {
            request.transfer?.finish()
            request.done?()
            return
        }
        importQueue.append(request)
        importing?.waiting = waitingImportFiles
        guard importTask == nil else { return }
        importTask = Task { [weak self] in await self?.runImports() }
    }

    /// Imports the queue's requests one after another; the one at the front runs.
    private func runImports() async {
        while !Task.isCancelled, let request = importQueue.first {
            let imported = await runImport(request)
            if !importQueue.isEmpty { importQueue.removeFirst() }
            if let transfer = request.transfer { transferImported(transfer, imported: imported, of: request.urls.count) }
            request.done?()
        }
        importTask = nil
        // Imports asked for after a Cancel start afresh.
        if !importQueue.isEmpty { importTask = Task { [weak self] in await self?.runImports() } }
    }

    /// Stops the import that runs and drops those waiting.
    func cancelImport() {
        let dropped = importQueue.dropFirst()
        importQueue = Array(importQueue.prefix(1))
        importing?.waiting = 0
        dropped.forEach {
            $0.transfer?.finish()
            $0.done?()
        }
        importTask?.cancel()
    }

    /// Files of the imports waiting behind the one that runs.
    var waitingImportFiles: Int { importQueue.dropFirst().reduce(0) { $0 + $1.urls.count } }

    /// The files of `files` the library has already, each with the item it is. Reads only a few
    /// small parts of each, and only of files on this device (`LibraryDuplicates`).
    nonisolated static func duplicates(of files: [URL], in videos: [Video], library: VideoLibrary) -> [(URL, Video)] {
        files.compactMap { file in
            let access = file.startAccessingSecurityScopedResource()
            defer { if access { file.stopAccessingSecurityScopedResource() } }
            return LibraryDuplicates.imports(of: file, in: videos, copy: { library.mediaURL(for: $0) }).first.map { (file, $0) }
        }
    }

    /// The list an item is in, as a message names it: its folder in quotes, or Unfiled.
    func place(of video: Video) -> String {
        folder(video.folderID).map { "“\($0.name)”" } ?? "Unfiled"
    }

    // MARK: Problems in the background

    /// Says in the banner which files an import couldn't add and why, with Retry for those that
    /// might import another time; and which of its subtitle files couldn't be added to a video.
    func reportImportFailures(_ failures: [ImportFailure], of count: Int, request: ImportRequest,
                              subtitleProblems: [String] = []) {
        let lines = failures.map { "\($0.file.lastPathComponent): \($0.error.localizedDescription)" } + subtitleProblems
        guard !lines.isEmpty else { return }
        let retryable = failures.filter(\.mightWorkAgain).map(\.file)
        let message: String
        if lines.count == 1 {
            message = failures.first.map { "“\($0.file.lastPathComponent)” couldn't be imported. \($0.error.localizedDescription)" }
                ?? subtitleProblems[0]
        } else if failures.isEmpty {
            message = "\(subtitleProblems.count) subtitle files couldn't be added."
        } else {
            message = "\(failures.count) of \(count) files couldn't be imported."
                + (subtitleProblems.isEmpty ? "" : " Some subtitles couldn't be added either.")
        }
        let details: [String] = lines.count == 1 ? [] : lines
        var retry: (@MainActor () -> Void)?
        // A transfer is let go of once imported: to try again, open it again.
        if !retryable.isEmpty, request.transfer == nil {
            let again = ImportRequest(urls: retryable, folderID: request.folderID, target: request.target,
                                      subtitlesFor: request.subtitlesFor, playlistID: request.playlistID)
            retry = { [weak self] in
                self?.backgroundProblem = nil
                self?.enqueueImport(again)
            }
        }
        backgroundProblem = BackgroundProblem(message: message, details: details, retry: retry)
        announce(message)
    }

    /// Saving the position of what plays failed: the banner says so, and Retry writes it again.
    func reportProgressNotSaved(_ error: any Error) {
        backgroundProblem = BackgroundProblem(
            message: "Playback progress could not be saved. \(error.localizedDescription)",
            retry: { [weak self] in
                self?.backgroundProblem = nil
                Task { await self?.writeKeptProgress() }
            })
    }

    // MARK: Showing an item

    /// Asks the library window to show an item in its list, selected.
    func reveal(_ id: UUID) { revealRequest = id }

    /// The list that shows an item: its folder, or Unfiled.
    func scope(showing id: UUID) -> LibraryScope? {
        guard let video = videos.first(where: { $0.id == id }) else { return nil }
        if let folderID = video.folderID, folder(folderID) != nil { return .folder(folderID) }
        return .unfiled
    }

    // MARK: Drops and pastes

    /// What a drop or a paste brought: its files are imported into `folderID`, subtitle files among
    /// them going with their video or else with `subtitlesFor`, and its YouTube links handed to
    /// `download`, which opens the download sheet with them. With nothing Trice can add, an alert
    /// says what it can. Returns whether there was something to add.
    @discardableResult
    func add(_ intake: Intake, into folderID: UUID?, playlist playlistID: UUID? = nil, subtitlesFor fallback: UUID? = nil,
             download: ([YouTubeLink]) -> Void) -> Bool {
        guard isAvailable, !isReadOnly else { return false }
        guard !intake.isEmpty else {
            problem = "Trice adds video and music files, and links to YouTube videos. "
                + (intake.unusable > 0 ? "This isn't one of those." : "There was nothing to add.")
            return false
        }
        if !intake.files.isEmpty { startImport(intake.files, into: folderID, subtitlesFor: fallback, playlist: playlistID) }
        if !intake.links.isEmpty {
            if downloads == nil {
                problem = "YouTube downloads are unavailable right now."
            } else {
                download(intake.links)
            }
        }
        return true
    }

    // MARK: Shared from another app

    /// Links shared to Trice from another app's Share button (#9, P2-13): the share extension hands
    /// them over in a URL of Trice's own (`SharedLinks`), and once the library is open the download
    /// sheet opens with them (`downloadRequest`). Returns whether `url` was one.
    @discardableResult
    func openShared(_ url: URL) -> Bool {
        guard let links = SharedLinks.links(in: url) else { return false }
        Task {
            await load()
            guard isAvailable else { return }
            guard !isReadOnly, downloads != nil else {
                problem = "YouTube downloads are unavailable right now."
                return
            }
            downloadRequest = DownloadRequest(links: links)
        }
        return true
    }
}

/// Links to YouTube videos for the download sheet, shared to Trice from another app (#9, P2-13).
/// Each request is new, so the same link shared twice opens the sheet twice.
struct DownloadRequest: Identifiable, Equatable {
    let id = UUID()
    let links: [YouTubeLink]
}

/// The duplicate import dialog's buttons, the same on the Mac, iPhone and iPad.
@MainActor @ViewBuilder
func duplicateImportButtons(_ duplicate: DuplicateImport, model: LibraryModel, show: @escaping (Video) -> Void) -> some View {
    if duplicate.others.isEmpty {
        Button("Import Again") { model.resolve(duplicate, .importAll) }
    } else {
        Button(duplicate.matches.count == 1 ? "Skip It" : "Skip Them") { model.resolve(duplicate, .skip) }
            .keyboardShortcut(.defaultAction)
        Button("Import All") { model.resolve(duplicate, .importAll) }
    }
    if duplicate.matches.count == 1, let video = duplicate.matches.first?.video {
        Button("Show in Library") {
            model.resolve(duplicate, .skip)
            show(video)
        }
    }
    Button("Cancel", role: .cancel) { model.resolve(duplicate, nil) }
}

/// A problem with work in the background, below the list: what happened, its details on request,
/// Retry when trying again can help, and Dismiss.
struct BackgroundProblemBanner: View {
    let problem: BackgroundProblem
    let dismiss: () -> Void
    @ViewState private var showsDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                Text(problem.message).font(.footnote).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("background-problem-message")
                Spacer(minLength: 4)
                if !problem.details.isEmpty {
                    Button(showsDetails ? "Hide Details" : "Details") { showsDetails.toggle() }
                        .font(.footnote)
                }
                if let retry = problem.retry {
                    Button("Retry", action: retry).font(.footnote).accessibilityIdentifier("retry-problem")
                }
                Button(action: dismiss) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Dismiss")
                    .accessibilityLabel("Dismiss")
                    .accessibilityIdentifier("dismiss-problem")
            }
            if showsDetails {
                ForEach(Array(problem.details.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("background-problem")
    }
}
