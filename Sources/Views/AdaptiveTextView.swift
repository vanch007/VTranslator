import SwiftUI

#if os(iOS)
import UIKit

public struct AdaptiveTextView: UIViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var minHeight: CGFloat = 120
    var maxHeight: CGFloat = 260

    public init(
        text: Binding<String>,
        placeholder: String,
        minHeight: CGFloat = 120,
        maxHeight: CGFloat = 260
    ) {
        self._text = text
        self.placeholder = placeholder
        self.minHeight = minHeight
        self.maxHeight = maxHeight
    }

    public func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        // The SwiftUI container caps height; overflow must remain reachable.
        view.isScrollEnabled = true
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.accessibilityLabel = placeholder
        view.textColor = UIColor.label
        view.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        view.textContainer.lineFragmentPadding = 0
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        view.text = text
        return view
    }

    public func updateUIView(_ uiView: UITextView, context: Context) {
        if uiView.text != text {
            uiView.text = text
        }
        uiView.accessibilityLabel = placeholder
        context.coordinator.parent = self
        context.coordinator.updatePlaceholder(in: uiView)
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? uiView.bounds.width
        guard width > 0 else { return nil }
        // Measure plain text independently of UIScrollView's current viewport.
        // Keep the proposed height independent of the scroll view viewport.
        let font = uiView.font ?? .preferredFont(forTextStyle: .body)
        let insets = uiView.textContainerInset
        let textWidth = max(1, width - insets.left - insets.right - 2 * uiView.textContainer.lineFragmentPadding)
        let content = (uiView.text ?? "") + "\u{200B}"
        let measured = (content as NSString).boundingRect(
            with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font], context: nil
        )
        let fittingHeight = ceil(measured.height) + insets.top + insets.bottom
        let clampedHeight = min(max(fittingHeight, minHeight), maxHeight)
        return CGSize(width: width, height: clampedHeight)
    }

    public final class Coordinator: NSObject, UITextViewDelegate {
        var parent: AdaptiveTextView
        private let placeholderTag = 42

        init(parent: AdaptiveTextView) {
            self.parent = parent
        }

        public func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text ?? ""
            updatePlaceholder(in: textView)
        }

        func updatePlaceholder(in textView: UITextView) {
            let placeholderLabel: UILabel
            if let existing = textView.viewWithTag(placeholderTag) as? UILabel {
                placeholderLabel = existing
            } else {
                placeholderLabel = UILabel()
                placeholderLabel.tag = placeholderTag
                placeholderLabel.numberOfLines = 0
                placeholderLabel.font = .preferredFont(forTextStyle: .body)
                placeholderLabel.adjustsFontForContentSizeCategory = true
                placeholderLabel.isAccessibilityElement = false
                placeholderLabel.textColor = .secondaryLabel
                placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
                textView.addSubview(placeholderLabel)
                NSLayoutConstraint.activate([
                    placeholderLabel.leadingAnchor.constraint(equalTo: textView.leadingAnchor, constant: 14),
                    placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: textView.trailingAnchor, constant: -14),
                    placeholderLabel.topAnchor.constraint(equalTo: textView.topAnchor, constant: 12)
                ])
            }
            placeholderLabel.text = parent.placeholder
            placeholderLabel.isHidden = !textView.text.isEmpty
        }
    }
}
#endif
