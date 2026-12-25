import Foundation
import XCTest
@testable import MLXAudioSTT

final class NemotronASRLoadTests: XCTestCase {
    func testLocalEightBitModelLoadDoesNotTrap() throws {
        guard let modelDir = ProcessInfo.processInfo.environment["NEMOTRON_ASR_MODEL_DIR"],
              !modelDir.isEmpty else {
            throw XCTSkip("Set NEMOTRON_ASR_MODEL_DIR to a local Nemotron ASR model directory.")
        }

        let url = URL(fileURLWithPath: modelDir, isDirectory: true)
        XCTAssertNoThrow(try NemotronASRModel.fromDirectory(url))
    }
}
