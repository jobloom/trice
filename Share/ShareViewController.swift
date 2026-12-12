import SwiftUI
import TriceCore
import UIKit

/// Trice in other apps' Share button, on iPhone and iPad (#9, P2-13): Safari's, YouTube's, or any
/// app's that shares a link or text. The links to YouTube videos in what was shared go to Trice,
/// which opens its download sheet with them (`SharedLinks`, `LibraryModel.openShared`). iOS asks
/// first, "Open in “Trice”?", as it does whenever an extension opens an app; declined, the
/// extension offers Open in Trice again, or Copy Link to paste in the sheet. Without such a link,
/// it says so. Nothing is downloaded until Download is chosen in Trice.
///
/// The links travel in a URL of Trice's own scheme, so the extension needs no App Group or other
/// entitlement that only a paid developer team gives, and keeps nothing.
final class ShareViewController: UIViewController {
    private let status = ShareStatus()
    private var started = false

    override func viewDidLoad() {
        super.viewDidLoad()
        let card = UIHostingController(rootView: ShareCard(status: status, open: { [weak self] in self?.openFromButton() },
                                                           copy: { [weak self] in self?.copyLinks() },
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
        guard !links.isEmpty else {
            status.phase = .noVideo
            return
        }
        status.links = links
        await openTrice()
    }

    /// Opens Trice with the links, once the person agrees to iOS's question; declined, the card
    /// offers it again.
    private func openTrice() async {
        guard let url = SharedLinks.url(for: status.links) else { return }
        status.phase = .opening
        if await open(url) {
            done()
        } else {
            status.phase = .declined
        }
    }

    /// Open in Trice, on the card.
    private func openFromButton() {
        Task { await openTrice() }
    }

    /// Copy Link: the links go to the clipboard, to paste in Trice's download sheet.
    private func copyLinks() {
        UIPasteboard.general.string = status.links.map(\.watchURL.absoluteString).joined(separator: "\n")
        done()
    }

    private func done() {
        extensionContext?.completeRequest(returningItems: nil)
    }

    /// Opens `url`, which brings Trice forward with it, and answers whether it did. A share extension
    /// has no API of its own for that (`NSExtensionContext.open` serves widgets only), so it asks the
    /// application object its view belongs to, through UIKit's `open(_:options:completionHandler:)`,
    /// as an app does, called through the Objective-C runtime as Swift keeps it from extensions. iOS
    /// then asks the person, and UIKit answers once they have. Trice is for personal use and never
    /// goes to the App Store, whose review may refuse this.
    private func open(_ url: URL) async -> Bool {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder {
            if current is UIApplication, let method = class_getInstanceMethod(type(of: current), selector) {
                typealias Open = @convention(c) (AnyObject, Selector, NSURL, NSDictionary,
                                                 (@convention(block) (Bool) -> Void)?) -> Void
                let open = unsafeBitCast(method_getImplementation(method), to: Open.self)
                return await withCheckedContinuation { continuation in
                    open(current, selector, url as NSURL, NSDictionary()) { opened in continuation.resume(returning: opened) }
                }
            }
            responder = current.next
        }
        return await extensionContext?.open(url) ?? false
    }
}

/// What the extension shows: Trice opening, the links again after "Open in “Trice”?" was declined,
/// or that there is no YouTube video.
private final class ShareStatus: ObservableObject {
    enum Phase { case opening, declined, noVideo }
    @Published var phase = Phase.opening
    @Published var links: [YouTubeLink] = []
}

private struct ShareCard: View {
    @ObservedObject var status: ShareStatus
    let open: () -> Void
    let copy: () -> Void
    let done: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            switch status.phase {
            case .opening:
                ProgressView("Opening Trice…")
                Button("Cancel", action: done)
            case .declined:
                Label(status.links.count == 1 ? "YouTube video" : "\(status.links.count) YouTube videos",
                      systemImage: "play.rectangle")
                    .font(.headline)
                Text(status.links.prefix(3).map(\.shortText).joined(separator: "\n") + (status.links.count > 3 ? "\n…" : ""))
                    .font(.callout.monospaced()).multilineTextAlignment(.center).foregroundStyle(.secondary)
                Button("Open in Trice", action: open)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("share-open")
                HStack(spacing: 20) {
                    Button("Copy Link", action: copy)
                        .accessibilityIdentifier("share-copy")
                    Button("Cancel", action: done)
                }
            case .noVideo:
                Label("No YouTube video here", systemImage: "link").font(.headline)
                Text("Trice downloads YouTube videos. Share a video’s page or its link.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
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
