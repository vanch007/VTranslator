import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        receiveMedia()
    }

    private func receiveMedia() {
        guard let extensionItem = extensionContext?.inputItems.first as? NSExtensionItem,
              let provider = extensionItem.attachments?.first,
              let typeIdentifier = supportedTypeIdentifier(for: provider) else {
            finish(with: "Share one audio or video file to VTranslator.")
            return
        }

        provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { [weak self] url, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    self.finish(with: error.localizedDescription)
                    return
                }
                guard let url else {
                    self.finish(with: "The shared media file is unavailable.")
                    return
                }
                do {
                    _ = try MediaShareInbox.receive(fileURL: url)
                    if let appURL = URL(string: "vtranslator://media") {
                        self.extensionContext?.open(appURL) { _ in
                            self.extensionContext?.completeRequest(returningItems: nil)
                        }
                    } else {
                        self.extensionContext?.completeRequest(returningItems: nil)
                    }
                } catch {
                    self.finish(with: error.localizedDescription)
                }
            }
        }
    }

    private func supportedTypeIdentifier(for provider: NSItemProvider) -> String? {
        let candidates: [UTType] = [.movie, .video, .audio]
        return candidates.first(where: {
            provider.hasItemConformingToTypeIdentifier($0.identifier)
        })?.identifier
    }

    private func finish(with message: String) {
        let error = NSError(
            domain: "VTranslator.MediaShare",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
        extensionContext?.cancelRequest(withError: error)
    }
}
