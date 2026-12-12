import SwiftUI
import TriceCore
import UIKit

/// Trice in other apps' Share button, on iPhone and iPad (#9, P2-13): Safari's, YouTube's, or any
/// app's that shares a link or text. The links to YouTube videos in what was shared go to Trice,
/// which opens its download sheet with them (`SharedLinks`, `LibraryModel.openShared`). Where iOS
/// doesn't let the extension bring Trice forward by itself, it shows the links with Open in Trice,
/// which does. Without such a link, it says so; nothing is downloaded until Download is chosen in
/// Trice.
///
/// The links travel in a URL of Trice's own scheme, so the extension needs no App Group or other
/// entitlement that only a paid developer team gives, and keeps nothing.
final class ShareViewController: UIViewController {
    private let status = ShareStatus()
    private var started = false

    override func viewDidLoad() {
        super.viewDidLoad()
        let card = UIHostingController(rootView: ShareCard(status: status, open: { [weak self] in self?.openFromButton() },
                                                           done: { [weak self] in self?.done() }))
        addChild(card)
        card.view.frame = view.bounds
        card.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        card.view.backgroundColor = .clear
        view.addSubview(card.view)
        card.didMove(toParent: self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // On screen, the view is in the application's responder chain, which `open(_:)` needs.
        guard !started else { return }
        started = true
        Task { await handOff() }
    }

    private func handOff() async {
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        let links = await SharedLinks.links(in: items)
        note("shared " + items.flatMap { $0.attachments ?? [] }.map { $0.registeredTypeIdentifiers.joined(separator: "+") }
                .joined(separator: ", ") + ", \(links.count) links")
        guard let url = SharedLinks.url(for: links) else {
            status.phase = .noVideo
            return
        }
        if await open(url) {
            return done()
        }
        // Once more a moment later, should the extension not have been quite on screen yet.
        try? await Task.sleep(for: .milliseconds(700))
        if await open(url) {
            return done()
        }
        // iOS wants the person to ask: Open in Trice.
        status.phase = .ready(links)
    }

    /// Open in Trice, for the links on the card.
    private func openFromButton() {
        guard case let .ready(links) = status.phase, let url = SharedLinks.url(for: links) else { return }
        status.phase = .opening
        Task {
            if await open(url) {
                return done()
            }
            // Trice didn't come forward: the links go to the clipboard, to paste in its download sheet.
            UIPasteboard.general.string = links.map(\.watchURL.absoluteString).joined(separator: "\n")
            status.phase = .notOpened
        }
    }

    private func done() {
        extensionContext?.completeRequest(returningItems: nil)
    }

    /// What happened, shown in debug builds when the links can't be handed over, for UI tests to read.
    private func note(_ text: @autoclosure () -> String) {
        #if DEBUG
        status.detail += (status.detail.isEmpty ? "" : "; ") + text()
        #endif
    }

    /// The application object's state, 0 while active, for the notes.
    private static func state(of application: UIResponder) -> String {
        (application.value(forKey: "applicationState") as? Int).map(String.init) ?? "?"
    }

    /// Opens `url`, which brings Trice forward with it. A share extension has no API of its own for
    /// that (`NSExtensionContext.open` serves widgets only), so it asks the application object its
    /// view belongs to, through UIKit's `open(_:options:completionHandler:)`, as an app does; Swift
    /// keeps that method from extensions, hence the call through the Objective-C runtime. Trice is
    /// for personal use and never goes to the App Store, whose review may refuse this.
    private func open(_ url: URL) async -> Bool {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        var chain: [String] = []
        while let current = responder {
            chain.append("\(type(of: current))")
            if current is UIApplication, let method = class_getInstanceMethod(type(of: current), selector) {
                typealias Open = @convention(c) (AnyObject, Selector, NSURL, NSDictionary,
                                                 (@convention(block) (Bool) -> Void)?) -> Void
                let open = unsafeBitCast(method_getImplementation(method), to: Open.self)
                let opened = await withCheckedContinuation { continuation in
                    let answer = Answer(continuation)
                    open(current, selector, url as NSURL, NSDictionary()) { success in answer.give(success) }
                    // UIKit answers at once; should it not, the extension doesn't wait forever.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { answer.give(false) }
                }
                note("\(type(of: current)) in state \(Self.state(of: current)) answered \(opened)")
                if opened { return true }
                break
            }
            responder = current.next
        }
        let opened = await extensionContext?.open(url) ?? false
        note((chain.last == "UIApplication" ? "" : "no application in " + chain.joined(separator: " > ") + "; ")
             + "the extension context answered \(opened)")
        return opened
    }
}

/// A continuation that the first answer resumes, on the main queue, where UIKit answers.
private final class Answer {
    private var continuation: CheckedContinuation<Bool, Never>?

    init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }

    func give(_ value: Bool) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}

/// What the extension shows while it hands the links over, and when it can't.
private final class ShareStatus: ObservableObject {
    enum Phase: Equatable { case opening, ready([YouTubeLink]), noVideo, notOpened }
    @Published var phase = Phase.opening
    /// What happened, in debug builds.
    @Published var detail = ""
}

private struct ShareCard: View {
    @ObservedObject var status: ShareStatus
    let open: () -> Void
    let done: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            switch status.phase {
            case .opening:
                ProgressView("Opening Trice…")
            case let .ready(links):
                Label(links.count == 1 ? "YouTube video" : "\(links.count) YouTube videos", systemImage: "play.rectangle")
                    .font(.headline)
                Text(links.prefix(3).map(\.shortText).joined(separator: "\n") + (links.count > 3 ? "\n…" : ""))
                    .font(.callout.monospaced()).multilineTextAlignment(.center).foregroundStyle(.secondary)
                Button("Open in Trice", action: open)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("share-open")
                Button("Cancel", action: done)
                    .accessibilityIdentifier("share-cancel")
            case .noVideo:
                Label("No YouTube video here", systemImage: "link").font(.headline)
                Text("Trice downloads YouTube videos. Share a video’s page or its link.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
            case .notOpened:
                Label("Trice didn’t open", systemImage: "exclamationmark.triangle").font(.headline)
                Text("The link is copied. Open Trice, choose Download from YouTube and paste it.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
            }
            #if DEBUG
            if status.phase != .opening, !status.detail.isEmpty {
                Text(status.detail).font(.caption2).foregroundStyle(.secondary).accessibilityIdentifier("share-detail")
            }
            #endif
            if status.phase == .noVideo || status.phase == .notOpened {
                Button("Done", action: done)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("share-done")
            }
        }
        .padding(24)
        .frame(maxWidth: 360)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tint(.indigo)
    }
}
