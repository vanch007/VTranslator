import Foundation

public enum MediaTranscriptionMediaType: String, Codable, CaseIterable, Sendable {
    case audio
    case video

    public var systemImage: String {
        switch self {
        case .audio:
            return "waveform"
        case .video:
            return "video"
        }
    }
}

public enum MediaTranscriptionImportSource: String, Codable, CaseIterable, Sendable {
    case files
    case photoLibrary
    case recording
    case shareExtension
}

public enum MediaTranscriptionJobStage: String, Codable, CaseIterable, Sendable {
    case importing
    case preparingMedia
    case needsMossModel
    case transcribing
    case needsHyMTModel
    case translating
    case ready
    case exportingVideo
    case waitingToResume
    case paused
    case failed
    case cancelled

    public var isTerminal: Bool {
        switch self {
        case .ready, .failed, .cancelled:
            return true
        default:
            return false
        }
    }

    public var systemImage: String {
        switch self {
        case .importing:
            return "tray.and.arrow.down"
        case .preparingMedia:
            return "waveform.badge.magnifyingglass"
        case .needsMossModel, .needsHyMTModel:
            return "arrow.down.circle"
        case .transcribing:
            return "text.badge.checkmark"
        case .translating:
            return "translate"
        case .ready:
            return "checkmark.circle"
        case .exportingVideo:
            return "film.stack"
        case .waitingToResume:
            return "clock.arrow.circlepath"
        case .paused:
            return "pause.circle"
        case .failed:
            return "exclamationmark.triangle"
        case .cancelled:
            return "xmark.circle"
        }
    }

    public var title: String {
        switch self {
        case .importing:
            return "Importing"
        case .preparingMedia:
            return "Preparing media"
        case .needsMossModel:
            return "Speech model needed"
        case .transcribing:
            return "Transcribing"
        case .needsHyMTModel:
            return "Translation model needed"
        case .translating:
            return "Translating"
        case .ready:
            return "Ready"
        case .exportingVideo:
            return "Exporting video"
        case .waitingToResume:
            return "Waiting to resume"
        case .paused:
            return "Paused"
        case .failed:
            return "Needs attention"
        case .cancelled:
            return "Cancelled"
        }
    }
}

public enum MediaTranscriptionParagraphStage: String, Codable, Sendable {
    case transcribed
    case translating
    case translated
    case failed

    public var isTranslated: Bool {
        self == .translated
    }
}

public enum MediaSubtitleMode: String, Codable, CaseIterable, Sendable {
    case source
    case translation
    case bilingual

    public var title: String {
        switch self {
        case .source:
            return "Original"
        case .translation:
            return "Translation"
        case .bilingual:
            return "Bilingual"
        }
    }
}

public enum MediaTranscriptionTextExportFormat: String, Codable, CaseIterable, Sendable {
    case plainText
    case markdown
    case srt

    public var fileExtension: String {
        switch self {
        case .plainText:
            return "txt"
        case .markdown:
            return "md"
        case .srt:
            return "srt"
        }
    }
}

public struct MediaTranscriptionParagraph: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var speakerID: String?
    public var startTime: TimeInterval
    public var endTime: TimeInterval
    public var recognizedText: String
    public var editedSourceText: String?
    public var translatedText: String?
    public var stage: MediaTranscriptionParagraphStage
    public var errorMessage: String?
    public var transcriptionRevision: Int
    public var translationRevision: Int

    public init(
        id: UUID = UUID(),
        speakerID: String? = nil,
        startTime: TimeInterval,
        endTime: TimeInterval,
        recognizedText: String,
        editedSourceText: String? = nil,
        translatedText: String? = nil,
        stage: MediaTranscriptionParagraphStage = .transcribed,
        errorMessage: String? = nil,
        transcriptionRevision: Int = 1,
        translationRevision: Int = 0
    ) {
        self.id = id
        self.speakerID = speakerID
        self.startTime = max(0, startTime)
        self.endTime = max(startTime, endTime)
        self.recognizedText = recognizedText
        self.editedSourceText = editedSourceText
        self.translatedText = translatedText
        self.stage = stage
        self.errorMessage = errorMessage
        self.transcriptionRevision = transcriptionRevision
        self.translationRevision = translationRevision
    }

    public var sourceText: String {
        let edited = editedSourceText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return edited.isEmpty ? recognizedText : edited
    }

    public mutating func applySourceEdit(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        editedSourceText = trimmed == recognizedText ? nil : trimmed
        translatedText = nil
        stage = .transcribed
        errorMessage = nil
        transcriptionRevision += 1
    }

    public mutating func applyTranslation(_ text: String) {
        translatedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        stage = .translated
        errorMessage = nil
        translationRevision += 1
    }
}

public struct MediaTranscriptionJob: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var displayName: String
    public var mediaType: MediaTranscriptionMediaType
    public var importSource: MediaTranscriptionImportSource
    public var shareInboxItemID: UUID?
    public var originalMediaFilename: String?
    public var preparedAudioFilename: String?
    public var transcriptionNextWindowIndex: Int?
    // Absent on jobs created before the explicit ASR checkpoint.
    public var transcriptionCompleted: Bool?
    public var duration: TimeInterval
    // Older checkpoints always used MOSS. Never change recognizer partway through a job.
    public var speechModelRepo: String?
    public var sourceLanguageCode: String?
    public var targetLanguageCode: String
    public var stage: MediaTranscriptionJobStage
    public var progress: Double
    public var paragraphs: [MediaTranscriptionParagraph]
    public var errorMessage: String?
    public var retainOriginalMedia: Bool
    public var subtitleMode: MediaSubtitleMode
    public var exportedVideoFilename: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var completedAt: Date?

    public init(
        id: UUID = UUID(),
        displayName: String,
        mediaType: MediaTranscriptionMediaType,
        importSource: MediaTranscriptionImportSource,
        shareInboxItemID: UUID? = nil,
        originalMediaFilename: String? = nil,
        preparedAudioFilename: String? = nil,
        transcriptionNextWindowIndex: Int? = nil,
        duration: TimeInterval = 0,
        sourceLanguageCode: String? = nil,
        targetLanguageCode: String,
        stage: MediaTranscriptionJobStage = .importing,
        progress: Double = 0,
        paragraphs: [MediaTranscriptionParagraph] = [],
        errorMessage: String? = nil,
        retainOriginalMedia: Bool = true,
        subtitleMode: MediaSubtitleMode = .bilingual,
        exportedVideoFilename: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        completedAt: Date? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.mediaType = mediaType
        self.importSource = importSource
        self.shareInboxItemID = shareInboxItemID
        self.originalMediaFilename = originalMediaFilename
        self.preparedAudioFilename = preparedAudioFilename
        self.transcriptionNextWindowIndex = transcriptionNextWindowIndex
        self.duration = max(0, duration)
        self.sourceLanguageCode = sourceLanguageCode
        self.targetLanguageCode = targetLanguageCode
        self.stage = stage
        self.progress = min(max(progress, 0), 1)
        self.paragraphs = paragraphs
        self.errorMessage = errorMessage
        self.retainOriginalMedia = retainOriginalMedia
        self.subtitleMode = subtitleMode
        self.exportedVideoFilename = exportedVideoFilename
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.completedAt = completedAt
    }

    public var needsTranslation: Bool {
        subtitleMode != .source && !targetLanguageCode.isEmpty
    }

    public var hasTranscript: Bool {
        paragraphs.contains { !$0.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    public var requiresTranscription: Bool {
        guard hasTranscript else { return true }
        if let transcriptionCompleted { return !transcriptionCompleted }
        // Legacy jobs stored the resolved language after the last window.
        // A partially checkpointed job can also have a user-provided language.
        if stage == .ready { return false }
        if (transcriptionNextWindowIndex ?? 0) > 0, progress < 0.56 { return true }
        return sourceLanguageCode?.isEmpty != false && progress < 0.56
    }

    public var translatedParagraphCount: Int {
        paragraphs.filter { $0.stage.isTranslated }.count
    }

    public var isVideo: Bool {
        mediaType == .video
    }

    public mutating func setStage(
        _ stage: MediaTranscriptionJobStage,
        progress: Double? = nil,
        errorMessage: String? = nil,
        at date: Date = Date()
    ) {
        self.stage = stage
        if let progress {
            self.progress = min(max(progress, 0), 1)
        }
        self.errorMessage = errorMessage
        updatedAt = date
        if stage == .ready {
            self.progress = 1
            completedAt = date
        } else if stage != .exportingVideo {
            completedAt = nil
        }
    }
}
