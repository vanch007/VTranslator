import ReplayKit
import UIKit

final class BroadcastSetupViewController: UIViewController {
    private var didCompleteSetup = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let label = UILabel()
        label.text = "Starting VTranslator Screen Broadcast..."
        label.font = .systemFont(ofSize: 17, weight: .semibold)
        label.textColor = .label
        label.textAlignment = .center
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        completeSetupIfNeeded()
    }

    private func completeSetupIfNeeded() {
        guard !didCompleteSetup else { return }
        didCompleteSetup = true

        let setupInfo: [String: NSCoding & NSObjectProtocol] = [
            "mode": "screenTranslator" as NSString
        ]
        let broadcastURL = URL(string: "vtranslator://screen-translator/broadcast")!
        extensionContext?.completeRequest(withBroadcast: broadcastURL, setupInfo: setupInfo)
    }
}
