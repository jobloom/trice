import AppKit
import TriceCore
import UniformTypeIdentifiers

/// Send to iPhone or iPad… and Export… (#9, P2-12): the selected items or a folder are packed as a
/// Trice transfer (LibraryTransfer.swift) and sent with AirDrop, or saved where the person chooses,
/// such as iCloud Drive, for Files on the other device. Trice there imports them into the same
/// folders, with their titles, artists, artwork, subtitles and where a video was.
@MainActor
enum SendToDevice {
    /// Packs the items and opens AirDrop with them, where the person picks the iPhone, iPad or Mac.
    static func airDrop(_ ids: [UUID], named name: String? = nil, model: LibraryModel) {
        Task {
            guard let package = await pack(ids, named: name, model: model) else { return }
            guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: [package]) else {
                discard(package)
                model.problem = "AirDrop isn't available on this Mac. Turn on Wi-Fi and Bluetooth, or choose Export… "
                    + "to save the items in iCloud Drive and open them on your iPhone or iPad from the Files app."
                return
            }
            let delegate = Delegate(package: package)
            delegates.insert(delegate)
            service.delegate = delegate
            service.perform(withItems: [package])
        }
    }

    /// Packs the items and saves the transfer where the person chooses. Opened from the Files app on
    /// an iPhone or iPad, or from Finder on another Mac, it imports into Trice.
    static func export(_ ids: [UUID], named name: String? = nil, model: LibraryModel) {
        Task {
            guard let package = await pack(ids, named: name, model: model) else { return }
            let panel = NSSavePanel()
            panel.title = "Export"
            panel.prompt = "Export"
            panel.message = "Save it in iCloud Drive, then open it on your iPhone or iPad from the Files app: Trice imports it."
            panel.nameFieldStringValue = package.lastPathComponent
            panel.allowedContentTypes = [.triceTransfer]
            panel.canCreateDirectories = true
            panel.isExtensionHidden = false
            let save: (NSApplication.ModalResponse) -> Void = { response in
                defer { discard(package) }
                guard response == .OK, let destination = panel.url else { return }
                do {
                    // The panel asked before replacing.
                    if FileManager.default.fileExists(atPath: destination.path) {
                        try FileManager.default.removeItem(at: destination)
                    }
                    try FileManager.default.copyItem(at: package, to: destination)
                    model.announce("Exported “\(destination.deletingPathExtension().lastPathComponent)”.")
                } catch {
                    model.problem = "The items couldn't be exported. \(error.localizedDescription)"
                }
            }
            if let window = NSApp.keyWindow ?? NSApp.mainWindow {
                panel.beginSheetModal(for: window, completionHandler: save)
            } else {
                panel.begin(completionHandler: save)
            }
        }
    }

    /// The transfer, or nil after saying why it couldn't be made.
    private static func pack(_ ids: [UUID], named name: String?, model: LibraryModel) async -> URL? {
        do {
            return try await model.makeTransfer(of: ids, named: name)
        } catch {
            model.problem = error.localizedDescription
            return nil
        }
    }

    /// Deletes a transfer that won't go; one AirDrop sends goes at the next launch, as AirDrop may
    /// still read it after it says it is sent.
    private static func discard(_ package: URL) {
        try? FileManager.default.removeItem(at: package.deletingLastPathComponent())
    }

    /// Kept until AirDrop is done with them.
    private static var delegates: Set<Delegate> = []

    private final class Delegate: NSObject, NSSharingServiceDelegate {
        let package: URL

        init(package: URL) { self.package = package }

        func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
            MainActor.assumeIsolated { _ = SendToDevice.delegates.remove(self) }
        }

        func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: any Error) {
            MainActor.assumeIsolated {
                SendToDevice.discard(package)
                _ = SendToDevice.delegates.remove(self)
            }
        }

        func sharingService(_ sharingService: NSSharingService, sourceWindowForShareItems items: [Any],
                            sharingContentScope: UnsafeMutablePointer<NSSharingService.SharingContentScope>) -> NSWindow? {
            MainActor.assumeIsolated { NSApp.keyWindow ?? NSApp.mainWindow }
        }
    }
}
