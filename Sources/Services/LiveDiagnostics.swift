import Foundation
import OSLog

enum LiveDiagnostics {
    #if DEBUG
    private static let logger = Logger(subsystem: "com.vanch.VTranslator", category: "LiveTranslate")

    static func log(_ message: String) {
        print(message)
        logger.notice("\(message, privacy: .public)")
    }
    #else
    static func log(_ message: String) {}
    #endif
}
