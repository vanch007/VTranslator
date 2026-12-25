import XCTest
import SwiftUI
import UIKit
@testable import VTranslator

final class TextInputLayoutTests: XCTestCase {
    @MainActor
    func testLongTextRemainsScrollableWithinHeightCap() async throws {
        let input = String(repeating: "长文本输入需要可以滚动。Long text must remain reachable.\n", count: 100)
        let host = UIHostingController(rootView: AdaptiveTextView(
            text: .constant(input), placeholder: "Translation input", minHeight: 120, maxHeight: 260
        ).frame(width: 320))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previousKeyWindow?.makeKey()
        }
        host.view.frame = CGRect(x: 0, y: 0, width: 320, height: 600)
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        host.view.layoutIfNeeded()
        let textView = try XCTUnwrap(findTextView(in: host.view))
        textView.setNeedsLayout()
        textView.layoutIfNeeded()
        XCTAssertTrue(textView.isScrollEnabled)
        XCTAssertEqual(textView.text, input)
        XCTAssertEqual(textView.accessibilityLabel, "Translation input")
        XCTAssertTrue(textView.adjustsFontForContentSizeCategory)
        XCTAssertLessThanOrEqual(textView.bounds.height, 261)
        // TextKit defers contentSize while a hosting test is not drawing frames.
        // Ask UIKit to lay out the full document before checking overflow.
        let documentSize = textView.sizeThatFits(CGSize(width: textView.bounds.width, height: .greatestFiniteMagnitude))
        XCTAssertGreaterThan(documentSize.height, textView.bounds.height)
    }

    @MainActor
    func testFaceToFaceTranscriptScrollsAtSmallSizes() async throws {
        func scrollView(in view: UIView) -> UIScrollView? {
            if let scroll = view as? UIScrollView { return scroll }
            for child in view.subviews {
                if let scroll = scrollView(in: child) { return scroll }
            }
            return nil
        }
        let transcript = FaceToFaceTranscript(
            translation: String(repeating: "请问从这里去机场要多少钱？", count: 10),
            original: "Xin hỏi đi sân bay tốn bao nhiêu tiền?",
            isResult: true
        )
        .dynamicTypeSize(.xxLarge)
        .frame(width: 280, height: 114)
        .rotationEffect(.degrees(180))
        let host = UIHostingController(rootView: transcript)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        let scroll = try XCTUnwrap(scrollView(in: host.view))
        XCTAssertTrue(scroll.isScrollEnabled)
        XCTAssertEqual(scroll.bounds.height, 114, accuracy: 1)
        XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height)
        XCTAssertLessThanOrEqual(scroll.contentSize.width, 281)
    }

    @MainActor
    private func findTextView(in view: UIView) -> UITextView? {
        if let view = view as? UITextView { return view }
        for child in view.subviews {
            if let match = findTextView(in: child) { return match }
        }
        return nil
    }
}
