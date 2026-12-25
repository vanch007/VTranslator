import Foundation

public struct MixedTTSTextSegment: Equatable, Sendable {
    public let text: String
    public let languageCode: String

    public init(text: String, languageCode: String) {
        self.text = text
        self.languageCode = languageCode
    }
}

public enum MixedTTSTextSegmenter {
    public static func segments(
        for text: String,
        baseLanguageCode: String
    ) -> [MixedTTSTextSegment] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let normalizedBase = EngineCapabilityMatrix.normalizedLanguageCode(baseLanguageCode)
        guard isChineseLike(normalizedBase),
              containsCJK(trimmed),
              containsLatinLetter(trimmed) else {
            return [MixedTTSTextSegment(text: trimmed, languageCode: baseLanguageCode)]
        }

        enum SegmentKind {
            case base
            case english
        }

        var output: [(kind: SegmentKind, text: String)] = []
        var currentKind: SegmentKind?
        var current = ""
        var pendingNeutral = ""

        func flush() {
            let value = current.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, let kind = currentKind else {
                current.removeAll()
                currentKind = nil
                return
            }
            if output.last?.kind == kind {
                output[output.count - 1].text += value
            } else {
                output.append((kind, value))
            }
            current.removeAll()
            currentKind = nil
        }

        func switchTo(_ kind: SegmentKind, appending character: Character) {
            if currentKind != kind {
                flush()
                currentKind = kind
            }
            if !pendingNeutral.isEmpty {
                current += pendingNeutral
                pendingNeutral.removeAll()
            }
            current.append(character)
        }

        for character in trimmed {
            if isLatinLetter(character) {
                switchTo(.english, appending: character)
            } else if isCJK(character) {
                switchTo(.base, appending: character)
            } else if currentKind == .english,
                      isEnglishContinuingCharacter(character) {
                if !pendingNeutral.isEmpty {
                    current += pendingNeutral
                    pendingNeutral.removeAll()
                }
                current.append(character)
            } else if currentKind != nil {
                pendingNeutral.append(character)
            } else {
                pendingNeutral.append(character)
            }
        }
        if !pendingNeutral.isEmpty {
            if currentKind == nil {
                currentKind = .base
            }
            current += pendingNeutral
            pendingNeutral.removeAll()
        }
        flush()

        return output.map { item in
            MixedTTSTextSegment(
                text: item.text,
                languageCode: item.kind == .english ? "en-US" : baseLanguageCode
            )
        }
    }

    private static func isChineseLike(_ code: String) -> Bool {
        code == "zh" || code.hasPrefix("zh-") || code == "yue"
    }

    private static func containsCJK(_ text: String) -> Bool {
        text.contains { isCJK($0) }
    }

    private static func containsLatinLetter(_ text: String) -> Bool {
        text.contains { isLatinLetter($0) }
    }

    private static func isLatinLetter(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            (0x41...0x5A).contains(scalar.value) || (0x61...0x7A).contains(scalar.value)
        }
    }

    private static func isCJK(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3400...0x4DBF,
                 0x4E00...0x9FFF,
                 0xF900...0xFAFF,
                 0x20000...0x2A6DF,
                 0x2A700...0x2B73F,
                 0x2B740...0x2B81F,
                 0x2B820...0x2CEAF:
                return true
            default:
                return false
            }
        }
    }

    private static func isEnglishContinuingCharacter(_ character: Character) -> Bool {
        if character.isWhitespace { return true }
        if character.unicodeScalars.allSatisfy({ CharacterSet.decimalDigits.contains($0) }) {
            return true
        }
        return "-_./+#@&'’".contains(character)
    }
}
