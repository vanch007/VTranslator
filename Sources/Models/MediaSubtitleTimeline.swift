import Foundation

public struct MediaSubtitleCue: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let startTime: TimeInterval
    public let endTime: TimeInterval
    public let text: String

    public init(
        id: UUID,
        startTime: TimeInterval,
        endTime: TimeInterval,
        text: String
    ) {
        self.id = id
        self.startTime = max(0, startTime)
        self.endTime = max(startTime, endTime)
        self.text = text
    }
}

public enum MediaSubtitleTimeline {
    public static func cues(
        from paragraphs: [MediaTranscriptionParagraph],
        mode: MediaSubtitleMode
    ) -> [MediaSubtitleCue] {
        paragraphs
            .sorted {
                if $0.startTime == $1.startTime {
                    return $0.id.uuidString < $1.id.uuidString
                }
                return $0.startTime < $1.startTime
            }
            .compactMap { paragraph in
                let text = subtitleText(for: paragraph, mode: mode)
                guard !text.isEmpty else { return nil }
                return MediaSubtitleCue(
                    id: paragraph.id,
                    startTime: paragraph.startTime,
                    endTime: max(paragraph.endTime, paragraph.startTime + 0.05),
                    text: text
                )
            }
    }

    public static func activeCue(
        at time: TimeInterval,
        paragraphs: [MediaTranscriptionParagraph],
        mode: MediaSubtitleMode
    ) -> MediaSubtitleCue? {
        activeCue(at: time, in: cues(from: paragraphs, mode: mode))
    }

    public static func activeCue(at time: TimeInterval, in cues: [MediaSubtitleCue]) -> MediaSubtitleCue? {
        guard time.isFinite else { return nil }
        return cues.first {
            time >= $0.startTime && time <= $0.endTime
        }
    }

    public static func plainText(
        from paragraphs: [MediaTranscriptionParagraph],
        mode: MediaSubtitleMode
    ) -> String {
        paragraphs
            .sorted { $0.startTime < $1.startTime }
            .compactMap { paragraph -> String? in
                let text = subtitleText(for: paragraph, mode: mode)
                guard !text.isEmpty else { return nil }
                let speaker = paragraph.speakerID.map { "\($0) " } ?? ""
                return "\(formattedClock(paragraph.startTime)) \(speaker)\(text)"
            }
            .joined(separator: "\n\n")
    }

    public static func markdown(
        title: String,
        paragraphs: [MediaTranscriptionParagraph],
        mode: MediaSubtitleMode
    ) -> String {
        let escapedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let blocks = paragraphs
            .sorted { $0.startTime < $1.startTime }
            .compactMap { paragraph -> String? in
                let text = subtitleText(for: paragraph, mode: mode)
                guard !text.isEmpty else { return nil }
                let speaker = paragraph.speakerID.map { " · \($0)" } ?? ""
                return "### \(formattedClock(paragraph.startTime))\(speaker)\n\n\(text)"
            }
            .joined(separator: "\n\n")
        return "# \(escapedTitle.isEmpty ? "Media transcription" : escapedTitle)\n\n\(blocks)"
    }

    public static func srt(
        from paragraphs: [MediaTranscriptionParagraph],
        mode: MediaSubtitleMode
    ) -> String {
        cues(from: paragraphs, mode: mode)
            .enumerated()
            .map { index, cue in
                """
                \(index + 1)
                \(formattedSRTTime(cue.startTime)) --> \(formattedSRTTime(cue.endTime))
                \(cue.text)
                """
            }
            .joined(separator: "\n\n")
    }

    public static func exportedText(
        title: String,
        paragraphs: [MediaTranscriptionParagraph],
        mode: MediaSubtitleMode,
        format: MediaTranscriptionTextExportFormat
    ) -> String {
        switch format {
        case .plainText:
            return plainText(from: paragraphs, mode: mode)
        case .markdown:
            return markdown(title: title, paragraphs: paragraphs, mode: mode)
        case .srt:
            return srt(from: paragraphs, mode: mode)
        }
    }

    private static func subtitleText(
        for paragraph: MediaTranscriptionParagraph,
        mode: MediaSubtitleMode
    ) -> String {
        let source = paragraph.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        let translation = paragraph.translatedText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch mode {
        case .source:
            return source
        case .translation:
            return translation
        case .bilingual:
            switch (translation.isEmpty, source.isEmpty) {
            case (false, false):
                return "\(translation)\n\(source)"
            case (false, true):
                return translation
            case (true, false):
                return source
            case (true, true):
                return ""
            }
        }
    }

    private static func formattedClock(_ time: TimeInterval) -> String {
        let totalSeconds = max(0, Int(time.rounded(.down)))
        let hours = totalSeconds / 3_600
        let minutes = (totalSeconds % 3_600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%02d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    private static func formattedSRTTime(_ time: TimeInterval) -> String {
        let milliseconds = max(0, Int((time * 1_000).rounded()))
        let hours = milliseconds / 3_600_000
        let minutes = (milliseconds % 3_600_000) / 60_000
        let seconds = (milliseconds % 60_000) / 1_000
        let remainder = milliseconds % 1_000
        return String(format: "%02d:%02d:%02d,%03d", hours, minutes, seconds, remainder)
    }
}
