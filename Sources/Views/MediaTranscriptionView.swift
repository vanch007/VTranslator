import AVKit
import CoreTransferable
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

public struct MediaTranscriptionView: View {
    @ObservedObject private var modelManager: ModelManager
    @ObservedObject private var settings: AppSettings
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @StateObject private var coordinator: MediaTranscriptionCoordinator
    @StateObject private var recorder = MediaFileRecorder()
    @State private var isFileImporterPresented = false
    @State private var isPhotoVideoPickerPresented = false
    @State private var selectedPhotoVideo: PhotosPickerItem?
    @State private var selectedTargetLanguageCode: String
    @State private var importError: String?
    @State private var pendingDeletionJob: MediaTranscriptionJob?
    @State private var pendingImport: MediaPendingImportInfo?

    public init(modelManager: ModelManager, settings: AppSettings) {
        self.modelManager = modelManager
        self.settings = settings
        _coordinator = StateObject(
            wrappedValue: MediaTranscriptionCoordinator(
                modelManager: modelManager,
                settings: settings
            )
        )
        _selectedTargetLanguageCode = State(initialValue: settings.primaryLanguage.code)
    }

    public var body: some View {
        RTAppBackground {
            Group {
                if coordinator.store.jobs.isEmpty {
                    ContentUnavailableView {
                        Label("No Media Tasks", systemImage: "waveform.badge.magnifyingglass")
                    } actions: {
                        Button {
                            isFileImporterPresented = true
                        } label: {
                            Label("Choose File", systemImage: "folder")
                        }
                        .buttonStyle(.borderedProminent)

                        Button {
                            isPhotoVideoPickerPresented = true
                        } label: {
                            Label("Choose Video from Photos", systemImage: "photo.on.rectangle")
                        }
                        .buttonStyle(.bordered)

                        Button {
                            startRecording()
                        } label: {
                            Label("Record Audio", systemImage: "mic")
                        }
                        .buttonStyle(.bordered)
                    }
                } else {
                    List {
                        if !activeJobs.isEmpty {
                            Section("In Progress") {
                                ForEach(activeJobs) { job in
                                    NavigationLink(value: job.id) {
                                        MediaJobRow(job: job)
                                    }
                                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                        deleteAction(for: job)
                                    }
                                }
                            }
                        }
                        if !attentionJobs.isEmpty {
                            Section("Needs Attention") {
                                ForEach(attentionJobs) { job in
                                    NavigationLink(value: job.id) {
                                        MediaJobRow(job: job)
                                    }
                                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                        deleteAction(for: job)
                                    }
                                }
                            }
                        }
                        if !completedJobs.isEmpty {
                            Section("Completed") {
                                ForEach(completedJobs) { job in
                                    NavigationLink(value: job.id) {
                                        MediaJobRow(job: job)
                                    }
                                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                        deleteAction(for: job)
                                    }
                                }
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .frame(maxWidth: horizontalSizeClass == .regular ? 900 : .infinity)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .navigationTitle("Media Transcription")
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Menu {
                    ForEach(settings.commonLanguages) { language in
                        Button(language.menuTitle) {
                            selectedTargetLanguageCode = language.code
                        }
                    }
                } label: {
                    Label(selectedTargetLanguage.menuTitle, systemImage: "globe")
                }
                .accessibilityLabel("Target language \(selectedTargetLanguage.name)")
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button {
                        isFileImporterPresented = true
                    } label: {
                        Label("Choose File", systemImage: "folder")
                    }
                    Button {
                        isPhotoVideoPickerPresented = true
                    } label: {
                        Label("Choose Video", systemImage: "photo.on.rectangle")
                    }
                    Button {
                        startRecording()
                    } label: {
                        Label("Record Audio", systemImage: "mic")
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add media task")
            }
        }
        .safeAreaInset(edge: .bottom) {
            if recorder.isRecording {
                recordingBar
            }
        }
        .navigationDestination(for: UUID.self) { jobID in
            MediaTranscriptionDetailView(
                coordinator: coordinator,
                settings: settings,
                jobID: jobID
            )
        }
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: [.audio, .movie, .video],
            allowsMultipleSelection: false
        ) { result in
            handleFileImport(result)
        }
        .photosPicker(
            isPresented: $isPhotoVideoPickerPresented,
            selection: $selectedPhotoVideo,
            matching: .videos
        )
        .onChange(of: selectedPhotoVideo) { _, item in
            guard let item else { return }
            Task {
                await handlePhotoVideo(item)
            }
        }
        .onAppear {
            Task {
                await coordinator.consumeSharedInbox()
                coordinator.resumePendingJobs()
            }
        }
        .alert("Media Import", isPresented: importErrorBinding) {
            Button("OK", role: .cancel) {
                importError = nil
            }
        } message: {
            Text(importError ?? "")
        }
        .sheet(item: $pendingImport) { info in
            MediaImportConfirmationSheet(
                settings: settings,
                modelManager: modelManager,
                info: info,
                initialTargetCode: selectedTargetLanguageCode,
                onConfirm: { mode, targetLanguage, sourceCode in
                    Task {
                        do {
                            let job = try await coordinator.importMedia(
                                from: info.url,
                                source: info.source,
                                targetLanguage: targetLanguage,
                                subtitleMode: mode,
                                sourceLanguageCode: sourceCode
                            )
                            coordinator.start(job.id)
                        } catch {
                            importError = error.localizedDescription
                        }
                    }
                    pendingImport = nil
                },
                onCancel: {
                    pendingImport = nil
                }
            )
        }
        .confirmationDialog(
            "Delete media task?",
            isPresented: pendingDeletionBinding,
            titleVisibility: .visible
        ) {
            Button("Delete Task", role: .destructive) {
                deletePendingTask()
            }
            Button("Cancel", role: .cancel) {
                pendingDeletionJob = nil
            }
        } message: {
            Text("The original media, transcript, translations, and generated exports for this task will be permanently removed.")
        }
    }

    private var activeJobs: [MediaTranscriptionJob] {
        coordinator.store.jobs.filter {
            ![
                .ready,
                .failed,
                .cancelled,
                .needsMossModel,
                .needsHyMTModel,
                .waitingToResume,
                .paused
            ].contains($0.stage)
        }
    }

    private var attentionJobs: [MediaTranscriptionJob] {
        coordinator.store.jobs.filter {
            [.failed, .needsMossModel, .needsHyMTModel, .waitingToResume, .paused].contains($0.stage)
        }
    }

    private var completedJobs: [MediaTranscriptionJob] {
        coordinator.store.jobs.filter { $0.stage == .ready || $0.stage == .cancelled }
    }

    private var importErrorBinding: Binding<Bool> {
        Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )
    }

    private var pendingDeletionBinding: Binding<Bool> {
        Binding(
            get: { pendingDeletionJob != nil },
            set: { if !$0 { pendingDeletionJob = nil } }
        )
    }

    private func deleteAction(for job: MediaTranscriptionJob) -> some View {
        Button(role: .destructive) {
            pendingDeletionJob = job
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    private func deletePendingTask() {
        guard let job = pendingDeletionJob else { return }
        pendingDeletionJob = nil
        do {
            try coordinator.delete(job)
        } catch {
            importError = error.localizedDescription
        }
    }

    private var recordingBar: some View {
        RTGlassBottomBar {
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: recorder.isPaused ? "pause.circle.fill" : "record.circle.fill")
                        .font(.title2)
                        .foregroundStyle(recorder.isPaused ? RTTheme.warning : RTTheme.danger)
                        .accessibilityHidden(true)
                    Text(Self.durationFormatter.string(from: recorder.duration) ?? "00:00")
                        .font(.body.monospacedDigit().weight(.semibold))
                    ProgressView(value: Double(recorder.inputLevel))
                        .tint(RTTheme.accent)
                        .accessibilityLabel("Recording input level")
                }

                HStack(spacing: 10) {
                    Button(role: .cancel) {
                        recorder.cancel()
                    } label: {
                        recordingActionLabel("Cancel", systemImage: "xmark")
                    }
                    .buttonStyle(.bordered)

                    Button {
                        recorder.pauseOrResume()
                    } label: {
                        recordingActionLabel(
                            recorder.isPaused ? "Resume" : "Pause",
                            systemImage: recorder.isPaused ? "play.fill" : "pause.fill"
                        )
                    }
                    .buttonStyle(.bordered)

                    Button {
                        finishRecording()
                    } label: {
                        recordingActionLabel("Finish", systemImage: "stop.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(RTTheme.danger)
                }
                .controlSize(.large)
            }
            .contentShape(Rectangle())
        }
        .zIndex(10)
    }

    private func recordingActionLabel(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
            Text(title)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .font(.subheadline.weight(.semibold))
        .frame(maxWidth: .infinity, minHeight: 24)
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        Task {
            do {
                guard let url = try result.get().first else { return }
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let mediaType = try await MediaTranscriptionCoordinator.mediaType(for: url)
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
                let sizeStr = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
                let name = url.deletingPathExtension().lastPathComponent
                await MainActor.run {
                    pendingImport = MediaPendingImportInfo(
                        url: url,
                        source: .files,
                        displayName: name.isEmpty ? "Media file" : name,
                        mediaType: mediaType,
                        fileSizeString: sizeStr
                    )
                }
            } catch {
                importError = error.localizedDescription
            }
        }
    }

    private func handlePhotoVideo(_ item: PhotosPickerItem) async {
        defer { selectedPhotoVideo = nil }
        do {
            guard let movie = try await item.loadTransferable(type: ImportedMovie.self) else {
                throw VTranslatorError.operationFailed("The selected video could not be imported.")
            }
            let size = (try? FileManager.default.attributesOfItem(atPath: movie.url.path)[.size] as? Int64) ?? 0
            let sizeStr = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
            let name = movie.url.deletingPathExtension().lastPathComponent
            await MainActor.run {
                pendingImport = MediaPendingImportInfo(
                    url: movie.url,
                    source: .photoLibrary,
                    displayName: name.isEmpty ? "Video from Photos" : name,
                    mediaType: .video,
                    fileSizeString: sizeStr
                )
            }
        } catch {
            importError = error.localizedDescription
        }
    }

    private func startRecording() {
        do {
            try recorder.start()
        } catch {
            importError = error.localizedDescription
        }
    }

    private func finishRecording() {
        guard let url = recorder.finish() else { return }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        let sizeStr = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        pendingImport = MediaPendingImportInfo(
            url: url,
            source: .recording,
            displayName: "Recorded Audio",
            mediaType: .audio,
            fileSizeString: sizeStr
        )
    }

    private var selectedTargetLanguage: AppLanguage {
        LanguageCatalog.language(
            for: selectedTargetLanguageCode,
            includeLowQuality: settings.snapshot.enableLowQualityLanguages
        )
    }

    private static let durationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.minute, .second]
        formatter.unitsStyle = .positional
        formatter.zeroFormattingBehavior = [.pad]
        return formatter
    }()
}

private struct ImportedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(
            contentType: .movie,
            exporting: { movie in
                SentTransferredFile(movie.url)
            },
            importing: { received in
                let destination = FileManager.default.temporaryDirectory
                    .appendingPathComponent("VTranslatorPhoto-\(UUID().uuidString)")
                    .appendingPathExtension(
                        received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
                    )
                try FileManager.default.copyItem(at: received.file, to: destination)
                return ImportedMovie(url: destination)
            }
        )
    }
}

private struct MediaJobRow: View {
    let job: MediaTranscriptionJob

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: job.mediaType.systemImage)
                .font(.title3.weight(.semibold))
                .foregroundStyle(job.isVideo ? Color.purple : Color.teal)
                .frame(width: 38, height: 38)
                .background((job.isVideo ? Color.purple : Color.teal).opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(job.displayName)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Text(job.stage.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !job.stage.isTerminal, job.stage != .needsMossModel, job.stage != .needsHyMTModel {
                    ProgressView(value: job.progress)
                        .tint(RTTheme.accent)
                }
            }
            Spacer(minLength: 8)
            if job.stage == .ready {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(RTTheme.success)
            } else {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

private struct MediaTranscriptionDetailView: View {
    @ObservedObject var coordinator: MediaTranscriptionCoordinator
    @ObservedObject var settings: AppSettings
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    let jobID: UUID
    @State private var player: AVPlayer?
    @State private var editingParagraph: MediaTranscriptionParagraph?
    @State private var exportURL: URL?
    @State private var exportedVideoToPlay: ExportedMediaURL?
    @State private var mediaError: String?
    @State private var isOriginalRemovalConfirmationPresented = false
    @State private var isExportedVideoRemovalConfirmationPresented = false
    @State private var isFullScreenPreviewPresented = false
    @State private var isSavingVideoToPhotos = false
    @State private var savedVideoMessage: String?
    @State private var videoAspectRatio: CGFloat = 16 / 9

    private var job: MediaTranscriptionJob? {
        coordinator.store.jobs.first { $0.id == jobID }
    }

    var body: some View {
        Group {
            if let job {
                ScrollView {
                    Group {
                        if horizontalSizeClass == .regular {
                            HStack(alignment: .top, spacing: 24) {
                                VStack(alignment: .leading, spacing: 18) {
                                    if job.isVideo, coordinator.store.originalMediaURL(for: job) != nil {
                                        videoPreview(job)
                                    }
                                    statusSection(job)
                                }
                                .frame(maxWidth: 440)

                                if !job.paragraphs.isEmpty {
                                    transcriptSection(job)
                                        .frame(maxWidth: 620)
                                }
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 18) {
                                if job.isVideo, coordinator.store.originalMediaURL(for: job) != nil {
                                    videoPreview(job)
                                }
                                statusSection(job)
                                if !job.paragraphs.isEmpty {
                                    transcriptSection(job)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, RTTheme.pagePadding)
                    .padding(.vertical, 16)
                    .padding(.bottom, 28)
                    .frame(maxWidth: horizontalSizeClass == .regular ? 1120 : .infinity)
                    .frame(maxWidth: .infinity)
                }
                .background(RTTheme.background)
                .navigationTitle(job.displayName)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if job.stage == .ready {
                        Menu {
                            Button {
                                prepareExport(job, format: .plainText)
                            } label: {
                                Label("Export Text", systemImage: "doc.plaintext")
                            }
                            Button {
                                prepareExport(job, format: .markdown)
                            } label: {
                                Label("Export Markdown", systemImage: "doc.richtext")
                            }
                            Button {
                                prepareExport(job, format: .srt)
                            } label: {
                                Label("Export SRT", systemImage: "captions.bubble")
                            }
                            if job.isVideo {
                                Button {
                                    coordinator.exportBurnedSubtitles(jobID: job.id)
                                } label: {
                                    Label("Generate Subtitled Video", systemImage: "film.stack")
                                }
                                if let videoURL = coordinator.store.exportedVideoURL(for: job) {
                                    Button {
                                        exportedVideoToPlay = ExportedMediaURL(url: videoURL)
                                    } label: {
                                        Label("Play Subtitled Video", systemImage: "play.rectangle")
                                    }
                                    Button {
                                        saveVideoToPhotos(job)
                                    } label: {
                                        Label("Save Subtitled Video to Photos", systemImage: "photo.badge.arrow.down")
                                    }
                                    .disabled(isSavingVideoToPhotos)
                                    Button {
                                        exportURL = videoURL
                                    } label: {
                                        Label("Share Subtitled Video", systemImage: "square.and.arrow.up")
                                    }
                                    Divider()
                                    Button(role: .destructive) {
                                        isExportedVideoRemovalConfirmationPresented = true
                                    } label: {
                                        Label("Delete Subtitled Video", systemImage: "trash")
                                    }
                                }
                            }
                            if coordinator.store.originalMediaURL(for: job) != nil {
                                Divider()
                                Button(role: .destructive) {
                                    isOriginalRemovalConfirmationPresented = true
                                } label: {
                                    Label("Remove Original Media", systemImage: "trash")
                                }
                            }
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                }
                .sheet(item: $editingParagraph) { paragraph in
                    MediaParagraphEditor(
                        paragraph: paragraph,
                        onSave: { source in
                            do {
                                try coordinator.updateSourceParagraph(
                                    jobID: jobID,
                                    paragraphID: paragraph.id,
                                    sourceText: source
                                )
                                coordinator.retranslateParagraph(jobID: jobID, paragraphID: paragraph.id)
                            } catch {
                                mediaError = error.localizedDescription
                            }
                            editingParagraph = nil
                        },
                        onDismiss: {
                            editingParagraph = nil
                        }
                    )
                }
                .sheet(item: exportURLBinding) { url in
                    MediaExportShareSheet(url: url.url)
                }
                .fullScreenCover(isPresented: $isFullScreenPreviewPresented) {
                    if let player {
                        MediaSubtitleFullScreenPlayer(
                            player: player,
                            paragraphs: job.paragraphs,
                            subtitleMode: job.subtitleMode
                        )
                    }
                }
                .fullScreenCover(item: $exportedVideoToPlay) { item in
                    MediaExportedVideoPlayer(url: item.url)
                }
                .alert("Media Task", isPresented: mediaErrorBinding) {
                    Button("OK", role: .cancel) {
                        mediaError = nil
                    }
                } message: {
                    Text(verbatim: mediaErrorMessage)
                }
                .alert("Saved to Photos", isPresented: savedVideoBinding) {
                    Button("OK", role: .cancel) {
                        savedVideoMessage = nil
                    }
                } message: {
                    Text(savedVideoMessage ?? "")
                }
                .confirmationDialog(
                    "Remove original media?",
                    isPresented: $isOriginalRemovalConfirmationPresented,
                    titleVisibility: .visible
                ) {
                    Button("Remove Original", role: .destructive) {
                        do {
                            try coordinator.removeOriginalMedia(jobID: job.id)
                            player = nil
                        } catch {
                            mediaError = error.localizedDescription
                        }
                    }
                } message: {
                    Text("Transcript, translations, and exported files will remain. Video preview and subtitle video generation will no longer be available.")
                }
                .confirmationDialog(
                    "Delete rendered video?",
                    isPresented: $isExportedVideoRemovalConfirmationPresented,
                    titleVisibility: .visible
                ) {
                    Button("Delete Rendered Video", role: .destructive) {
                        do {
                            exportedVideoToPlay = nil
                            try coordinator.removeExportedVideo(jobID: job.id)
                        } catch {
                            mediaError = error.localizedDescription
                        }
                    }
                } message: {
                    Text("Only the rendered subtitle video will be deleted. The original media, transcript, and translations will remain, and you can generate it again later.")
                }
                .onAppear {
                    configurePlayer(for: job)
                }

            } else {
                ContentUnavailableView {
                    Label("Task Not Found", systemImage: "exclamationmark.triangle")
                }
            }
        }
    }

    private func videoPreview(_ job: MediaTranscriptionJob) -> some View {
        let previewShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VideoPlayer(player: player)
            .frame(maxWidth: .infinity)
            .aspectRatio(videoAspectRatio, contentMode: .fit)
            .frame(maxHeight: 420)
            .background(.black)
            .overlay(alignment: .bottom) {
                MediaPlaybackSubtitle(player: player, paragraphs: job.paragraphs, mode: job.subtitleMode)
            }
            .overlay(alignment: .topTrailing) {
                Button {
                    isFullScreenPreviewPresented = true
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                .buttonStyle(RTIconButtonStyle(tint: .white))
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(12)
                .accessibilityLabel("Play full screen with subtitles")
            }
            .compositingGroup()
            .clipShape(previewShape)
            .accessibilityElement(children: .contain)
    }

    private func statusSection(_ job: MediaTranscriptionJob) -> some View {
        RTSectionSurface(tint: stageColor(job.stage).opacity(0.07)) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(job.stage.title, systemImage: job.stage.systemImage)
                        .font(.headline)
                        .foregroundStyle(stageColor(job.stage))
                    Spacer()
                    if !job.stage.isTerminal {
                        Text("\(Int((job.progress * 100).rounded()))%")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                if !job.stage.isTerminal {
                    ProgressView(value: job.progress)
                        .tint(stageColor(job.stage))
                }
                if let errorMessage = job.errorMessage, !errorMessage.isEmpty {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(job.stage == .failed ? RTTheme.danger : RTTheme.secondaryText)
                }
                actionButtons(for: job)
                if job.isVideo, job.stage == .ready {
                    MediaVideoExportControls(
                        subtitleMode: job.subtitleMode,
                        hasExportedVideo: coordinator.store.exportedVideoURL(for: job) != nil,
                        isSavingToPhotos: isSavingVideoToPhotos,
                        onSelectMode: { mode in
                            _ = try? coordinator.store.update(jobID: job.id) {
                                $0.subtitleMode = mode
                            }
                        },
                        onGenerate: {
                            coordinator.exportBurnedSubtitles(jobID: job.id)
                        },
                        onPlay: {
                            guard let url = coordinator.store.exportedVideoURL(for: job) else { return }
                            exportedVideoToPlay = ExportedMediaURL(url: url)
                        },
                        onSaveToPhotos: {
                            saveVideoToPhotos(job)
                        },
                        onDelete: {
                            isExportedVideoRemovalConfirmationPresented = true
                        }
                    )
                }
            }
        }
    }

    private func transcriptSection(_ job: MediaTranscriptionJob) -> some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            Text("Transcript")
                .font(.title3.weight(.semibold))
            ForEach(job.paragraphs) { paragraph in
                RTSectionSurface(padding: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(Self.timestamp(paragraph.startTime))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            if let speaker = paragraph.speakerID, !speaker.isEmpty {
                                Text(speaker)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(RTTheme.accent)
                            }
                            Spacer()
                            Button {
                                editingParagraph = paragraph
                            } label: {
                                Image(systemName: "pencil")
                            }
                            .buttonStyle(RTIconButtonStyle(tint: RTTheme.secondaryText))
                            .disabled([.transcribing, .translating, .exportingVideo].contains(job.stage))
                            .accessibilityLabel("Edit transcript paragraph")
                        }
                        Text(paragraph.sourceText)
                            .font(.body)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                        if let translation = paragraph.translatedText, !translation.isEmpty {
                            Text(translation)
                                .font(.body)
                                .foregroundStyle(RTTheme.accent)
                                .multilineTextAlignment(.leading)
                        } else if paragraph.stage == .translating {
                            ProgressView()
                                .controlSize(.small)
                        } else if let error = paragraph.errorMessage {
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(RTTheme.danger)
                        }
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    if job.isVideo, let player {
                        player.seek(to: CMTime(seconds: paragraph.startTime, preferredTimescale: 600))
                        player.play()
                    }
                }
            }
        }
    }

    private var exportURLBinding: Binding<ExportedMediaURL?> {
        Binding(
            get: {
                exportURL.map { ExportedMediaURL(url: $0) }
            },
            set: { exportURL = $0?.url }
        )
    }

    private var mediaErrorBinding: Binding<Bool> {
        Binding(
            get: { mediaError != nil },
            set: { if !$0 { mediaError = nil } }
        )
    }

    private var mediaErrorMessage: String {
        mediaError ?? ""
    }

    private var savedVideoBinding: Binding<Bool> {
        Binding(
            get: { savedVideoMessage != nil },
            set: { if !$0 { savedVideoMessage = nil } }
        )
    }

    private func configurePlayer(for job: MediaTranscriptionJob) {
        guard job.isVideo, let url = coordinator.store.originalMediaURL(for: job) else { return }
        if player == nil {
            player = AVPlayer(url: url)
        }
        Task {
            let asset = AVURLAsset(url: url)
            guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                  let naturalSize = try? await track.load(.naturalSize),
                  let transform = try? await track.load(.preferredTransform) else {
                return
            }
            let presentedSize = naturalSize.applying(transform)
            let width = abs(presentedSize.width)
            let height = abs(presentedSize.height)
            guard width > 0, height > 0 else { return }
            videoAspectRatio = width / height
        }
    }

    private func prepareExport(_ job: MediaTranscriptionJob, format: MediaTranscriptionTextExportFormat) {
        do {
            exportURL = try coordinator.exportText(
                jobID: job.id,
                format: format,
                mode: job.subtitleMode
            )
        } catch {
            mediaError = error.localizedDescription
        }
    }

    private func saveVideoToPhotos(_ job: MediaTranscriptionJob) {
        guard !isSavingVideoToPhotos else { return }
        isSavingVideoToPhotos = true
        Task {
            defer { isSavingVideoToPhotos = false }
            do {
                try await coordinator.saveExportedVideoToPhotoLibrary(jobID: job.id)
                savedVideoMessage = "The subtitled video was added to your photo library."
            } catch {
                mediaError = error.localizedDescription
            }
        }
    }

    @ViewBuilder
    private func actionButtons(for job: MediaTranscriptionJob) -> some View {
        HStack(spacing: 10) {
            switch job.stage {
            case .paused:
                Button {
                    coordinator.resume(job.id)
                } label: {
                    Label("Resume", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)

            case .preparingMedia, .transcribing, .translating, .exportingVideo:
                Button {
                    coordinator.pause(job.id)
                } label: {
                    Label("Pause", systemImage: "pause.fill")
                }
                .buttonStyle(.bordered)

            case .waitingToResume:
                Button {
                    coordinator.resume(job.id)
                } label: {
                    Label("Resume", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)

            case .failed:
                if !job.requiresTranscription, isLanguagePairUnsupported(job) {
                    Menu {
                        ForEach(supportedTargetLanguages(for: job)) { language in
                            Button(language.menuTitle) {
                                coordinator.changeTargetLanguage(jobID: job.id, to: language)
                            }
                        }
                    } label: {
                        Label("Change Target Language", systemImage: "globe")
                    }
                    .buttonStyle(.borderedProminent)

                    if job.hasTranscript {
                        Button {
                            coordinator.completeAsTranscriptOnly(jobID: job.id)
                        } label: {
                            Label("Keep Transcript Only", systemImage: "doc.text")
                        }
                        .buttonStyle(.bordered)
                    }
                } else {
                    Button {
                        coordinator.retry(job.id)
                    } label: {
                        Label("Retry", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderedProminent)

                    if job.hasTranscript {
                        Button {
                            coordinator.completeAsTranscriptOnly(jobID: job.id)
                        } label: {
                            Label("Keep Transcript Only", systemImage: "doc.text")
                        }
                        .buttonStyle(.bordered)
                    }
                }

            case .needsMossModel, .needsHyMTModel:
                if coordinator.downloadingJobIDs.contains(job.id) {
                    ProgressView("Downloading model…")
                } else if let model = job.stage.requiredDownload(translation: coordinator.translationModel, speech: coordinator.speechModel(for: job)) {
                    Button {
                        Task { await coordinator.downloadAndRetry(job.id) }
                    } label: {
                        Label("Download & Retry · \(model.size)", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.borderedProminent)
                }

                if job.hasTranscript {
                    Button {
                        coordinator.completeAsTranscriptOnly(jobID: job.id)
                    } label: {
                        Label("Keep Transcript Only", systemImage: "doc.text")
                    }
                    .buttonStyle(.bordered)
                }

            default:
                EmptyView()
            }
        }
    }

    private func isLanguagePairUnsupported(_ job: MediaTranscriptionJob) -> Bool {
        guard let sourceCode = job.sourceLanguageCode, !sourceCode.isEmpty else {
            return false
        }
        return !EngineCapabilityMatrix.supportsMLXTranslation(modelRepo: coordinator.translationModel.repo, sourceCode: sourceCode, targetCode: job.targetLanguageCode)
    }

    private func supportedTargetLanguages(for job: MediaTranscriptionJob) -> [AppLanguage] {
        guard let sourceCode = job.sourceLanguageCode, !sourceCode.isEmpty else {
            return settings.commonLanguages
        }
        return settings.commonLanguages.filter {
            EngineCapabilityMatrix.supportsMLXTranslation(modelRepo: coordinator.translationModel.repo, sourceCode: sourceCode, targetCode: $0.code)
        }
    }

    private func stageColor(_ stage: MediaTranscriptionJobStage) -> Color {
        switch stage {
        case .ready:
            return RTTheme.success
        case .failed, .cancelled:
            return RTTheme.danger
        case .needsMossModel, .needsHyMTModel, .waitingToResume, .paused:
            return RTTheme.warning
        default:
            return RTTheme.accent
        }
    }

    private static func timestamp(_ time: TimeInterval) -> String {
        let total = Int(max(0, time).rounded(.down))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

private struct MediaSubtitleFullScreenPlayer: View {
    let player: AVPlayer
    let paragraphs: [MediaTranscriptionParagraph]
    let subtitleMode: MediaSubtitleMode
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoPlayer(player: player)
                .ignoresSafeArea()

            VStack {
                Spacer()
                MediaPlaybackSubtitle(
                    player: player, paragraphs: paragraphs, mode: subtitleMode, isFullScreen: true
                )
            }
            .allowsHitTesting(false)

            VStack {
                HStack {
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(RTIconButtonStyle(tint: .white))
                    .background(.black.opacity(0.55), in: Circle())
                    .accessibilityLabel("Close full screen preview")
                }
                Spacer()
            }
            .padding()
        }
        .onAppear {
            player.play()
        }
    }
}

private struct MediaVideoExportControls: View {
    let subtitleMode: MediaSubtitleMode
    let hasExportedVideo: Bool
    let isSavingToPhotos: Bool
    let onSelectMode: (MediaSubtitleMode) -> Void
    let onGenerate: () -> Void
    let onPlay: () -> Void
    let onSaveToPhotos: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()

            Text("Video Export")
                .font(.subheadline.weight(.semibold))

            Menu {
                ForEach(MediaSubtitleMode.allCases, id: \.rawValue) { mode in
                    Button(mode.title) {
                        onSelectMode(mode)
                    }
                }
            } label: {
                HStack(spacing: 10) {
                    Label("Subtitle Style", systemImage: "captions.bubble")
                        .foregroundStyle(.primary)
                    Spacer(minLength: 12)
                    Text(subtitleMode.title)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .font(.subheadline)
                .padding(.horizontal, 14)
                .frame(minHeight: 48)
                .contentShape(Rectangle())
                .background(
                    RTTheme.subtleBackground,
                    in: RoundedRectangle(cornerRadius: RTTheme.compactCornerRadius, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Subtitle style")
            .accessibilityValue(subtitleMode.title)

            if hasExportedVideo {
                playButton

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        saveButton
                        regenerateButton
                    }
                    VStack(spacing: 10) {
                        saveButton
                        regenerateButton
                    }
                }

                Button(role: .destructive, action: onDelete) {
                    Label("Delete Rendered Video", systemImage: "trash")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.plain)
            } else {
                generateButton
            }
        }
    }

    private var generateButton: some View {
        Button(action: onGenerate) {
            Label("Create Video", systemImage: "film.stack")
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .buttonStyle(RTPrimaryButtonStyle())
    }

    private var playButton: some View {
        Button(action: onPlay) {
            Label("Play Video", systemImage: "play.fill")
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .buttonStyle(RTPrimaryButtonStyle())
    }

    private var regenerateButton: some View {
        Button(action: onGenerate) {
            Label("Regenerate", systemImage: "arrow.clockwise")
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .buttonStyle(RTSecondaryButtonStyle())
    }

    private var saveButton: some View {
        Button(action: onSaveToPhotos) {
            HStack(spacing: 8) {
                if isSavingToPhotos {
                    ProgressView()
                        .tint(.white)
                } else {
                    Image(systemName: "photo.badge.arrow.down")
                }
                Text("Save to Photos")
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .buttonStyle(RTPrimaryButtonStyle())
        .disabled(isSavingToPhotos)
    }
}

private struct MediaExportedVideoPlayer: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                VideoPlayer(player: player)
                    .ignoresSafeArea(edges: .bottom)
            }
            .navigationTitle("Rendered Video")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: url) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("Share rendered video")
                }
            }
        }
        .onAppear {
            let player = AVPlayer(url: url)
            self.player = player
            player.play()
        }
        .onDisappear {
            player?.pause()
            player = nil
        }
    }
}

struct MediaSubtitleOverlay: View {
    let text: String
    var isFullScreen = false

    var body: some View {
        Text(text)
            .font(isFullScreen ? .title3.weight(.semibold) : .subheadline.weight(.semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .lineLimit(4)
            .minimumScaleFactor(0.78)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, isFullScreen ? 18 : 12)
            .padding(.vertical, isFullScreen ? 11 : 8)
            .background(
                .black.opacity(0.68),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .shadow(color: .black.opacity(0.24), radius: 3, y: 1)
            .padding(.horizontal, isFullScreen ? 24 : 12)
            .padding(.bottom, isFullScreen ? 36 : 12)
    }
}

private struct MediaParagraphEditor: View {
    let paragraph: MediaTranscriptionParagraph
    let onSave: (String) -> Void
    let onDismiss: () -> Void
    @State private var sourceText: String

    init(
        paragraph: MediaTranscriptionParagraph,
        onSave: @escaping (String) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.paragraph = paragraph
        self.onSave = onSave
        self.onDismiss = onDismiss
        _sourceText = State(initialValue: paragraph.sourceText)
    }

    var body: some View {
        NavigationStack {
            TextEditor(text: $sourceText)
                .padding()
                .navigationTitle("Edit Transcript")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", action: onDismiss)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Retranslate") {
                            onSave(sourceText)
                        }
                        .disabled(sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
        }
    }
}

private struct ExportedMediaURL: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct MediaExportShareSheet: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Image(systemName: "doc.badge.arrow.up")
                    .font(.system(size: 40))
                    .foregroundStyle(RTTheme.accent)
                Text(url.lastPathComponent)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                ShareLink(item: url) {
                    Label("Share Export", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderedProminent)
            }
            .padding()
            .navigationTitle("Export Ready")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
    }
}

struct MediaPendingImportInfo: Identifiable {
    let id = UUID()
    let url: URL
    let source: MediaTranscriptionImportSource
    let displayName: String
    let mediaType: MediaTranscriptionMediaType
    let fileSizeString: String
}

struct MediaImportConfirmationSheet: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var modelManager: ModelManager
    let info: MediaPendingImportInfo
    let onConfirm: (MediaSubtitleMode, AppLanguage, String?) -> Void
    let onCancel: () -> Void

    @State private var selectedMode: MediaSubtitleMode = .bilingual
    @State private var selectedTargetCode: String
    @State private var selectedSourceCode: String = ""

    init(
        settings: AppSettings,
        modelManager: ModelManager,
        info: MediaPendingImportInfo,
        initialTargetCode: String,
        onConfirm: @escaping (MediaSubtitleMode, AppLanguage, String?) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.settings = settings
        self.modelManager = modelManager
        self.info = info
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        _selectedTargetCode = State(initialValue: initialTargetCode)
    }

    private var targetLanguage: AppLanguage {
        LanguageCatalog.language(for: selectedTargetCode, includeLowQuality: settings.snapshot.enableLowQualityLanguages)
    }

    private var isLanguagePairUnsupported: Bool {
        guard selectedMode != .source, !selectedSourceCode.isEmpty else { return false }
        return !EngineCapabilityMatrix.supportsMLXTranslation(modelRepo: modelManager.selectedTranslationModel.repo, sourceCode: selectedSourceCode, targetCode: selectedTargetCode)
    }

    var body: some View {
        NavigationStack {
            RTAppBackground {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        RTSectionSurface {
                            HStack(spacing: 12) {
                                Image(systemName: info.mediaType == .video ? "video.fill" : "waveform")
                                    .font(.title2)
                                    .foregroundStyle(RTTheme.accent)
                                    .frame(width: 44, height: 44)
                                    .background(RTTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(info.displayName)
                                        .font(.headline)
                                        .lineLimit(1)
                                    let typeLabel = info.mediaType == .video ? "Video" : "Audio"
                                    Text("\(typeLabel) • \(info.fileSizeString)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        RTSectionSurface {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("Processing Option")
                                    .font(.subheadline.weight(.semibold))

                                Picker("Mode", selection: $selectedMode) {
                                    Text("Transcribe & Translate").tag(MediaSubtitleMode.bilingual)
                                    Text("Transcribe Only").tag(MediaSubtitleMode.source)
                                }
                                .pickerStyle(.segmented)
                            }
                        }

                        let speech = ModelManager.resolvedMediaSpeechModel(
                            preferredRepo: modelManager.selectedWhisperModel.repo,
                            source: selectedSourceCode,
                            isReady: { modelManager.downloadedModels.contains($0.repo) }
                        )
                        let missing = selectedMode.missingModels(downloaded: modelManager.downloadedModels,
                                                                 translation: modelManager.selectedTranslationModel, speech: speech)
                        if !missing.isEmpty {
                            RTSectionSurface {
                                VStack(alignment: .leading, spacing: 8) {
                                    Label("Models needed", systemImage: "arrow.down.circle")
                                        .font(.subheadline.weight(.semibold))
                                    ForEach(missing) { model in
                                        Text("\(model.name) · \(model.size)")
                                            .font(.subheadline)
                                    }
                                    Text("You can import now. The task will wait for you to download each missing model.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        RTSectionSurface {
                            VStack(alignment: .leading, spacing: 14) {
                                Text("Language Settings")
                                    .font(.subheadline.weight(.semibold))

                                HStack {
                                    Text("Source Language")
                                        .font(.subheadline)
                                    Spacer()
                                    Picker("Source", selection: $selectedSourceCode) {
                                        Text("Auto Detect").tag("")
                                        ForEach(settings.commonLanguages) { lang in
                                            Text(lang.menuTitle).tag(lang.code)
                                        }
                                    }
                                }

                                if selectedMode != .source {
                                    Divider()

                                    HStack {
                                        Text("Target Language")
                                            .font(.subheadline)
                                        Spacer()
                                        Picker("Target", selection: $selectedTargetCode) {
                                            ForEach(settings.commonLanguages) { lang in
                                                Text(lang.menuTitle).tag(lang.code)
                                            }
                                        }
                                    }

                                    if isLanguagePairUnsupported {
                                        RTStatusBadge(
                                            "The selected model does not support this pair. Change languages or choose Transcribe Only.",
                                            systemImage: "exclamationmark.triangle.fill",
                                            tone: .danger
                                        )
                                    } else if selectedSourceCode.isEmpty {
                                        HStack(alignment: .top, spacing: 6) {
                                            Image(systemName: "info.circle")
                                                .font(.caption)
                                                .foregroundStyle(RTTheme.secondaryText)
                                            Text("Language will be auto-detected during transcription. If the detected pair is outside local translation boundaries, you can keep the transcript or change target language.")
                                                .font(.caption)
                                                .foregroundStyle(RTTheme.secondaryText)
                                        }
                                    }
                                }
                            }
                        }

                        VStack(spacing: 10) {
                            Button {
                                onConfirm(
                                    selectedMode,
                                    targetLanguage,
                                    selectedSourceCode.isEmpty ? nil : selectedSourceCode
                                )
                            } label: {
                                Text("Start Processing")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(isLanguagePairUnsupported)

                            Button("Cancel", role: .cancel) {
                                onCancel()
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .padding(.top, 8)
                    }
                    .padding(RTTheme.pagePadding)
                }
            }
            .navigationTitle("Import Media")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }
}
