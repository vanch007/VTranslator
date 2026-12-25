import SwiftUI

#if os(iOS)
import UIKit
#endif

public struct TranslationHistoryView: View {
    @ObservedObject private var settings: AppSettings
    @StateObject private var historyStore = TranslationHistoryStore.shared
    @State private var showClearConfirmation = false
    @State private var copiedRecordID: UUID?

    private var ui: AppUIText { settings.uiText }

    public init(settings: AppSettings) {
        self.settings = settings
    }

    public var body: some View {
        Group {
            if historyStore.records.isEmpty {
                ContentUnavailableView {
                    Label(ui.noTranslationHistory, systemImage: "clock.arrow.circlepath")
                } description: {
                    Text(ui.noTranslationHistoryDescription)
                }
            } else {
                List {
                    Section {
                        Text(ui.translationHistorySubtitle)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    ForEach(historyStore.records) { record in
                        recordRow(record)
                            .contextMenu {
                                Button {
                                    copy(record)
                                } label: {
                                    Label(ui.copyTranslation, systemImage: "doc.on.doc")
                                }
                                Button(role: .destructive) {
                                    historyStore.remove(id: record.id)
                                } label: {
                                    Label(ui.delete, systemImage: "trash")
                                }
                            }
                    }
                    .onDelete { offsets in
                        let ids = Set(offsets.map { historyStore.records[$0].id })
                        historyStore.remove(ids: ids)
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .onAppear { historyStore.reload() }
        .navigationTitle(ui.translationHistory)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.large)
        #endif
        .toolbar {
            if !historyStore.records.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(ui.clearAllHistory, role: .destructive) {
                        showClearConfirmation = true
                    }
                }
            }
        }
        .confirmationDialog(ui.clearAllHistory, isPresented: $showClearConfirmation, titleVisibility: .visible) {
            Button(ui.clearAllHistory, role: .destructive) {
                historyStore.clear()
            }
        } message: {
            Text(ui.clearHistoryMessage)
        }
        .sensoryFeedback(.success, trigger: copiedRecordID)
    }

    private func recordRow(_ record: TranslationHistoryRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(localizedModeTitle(record.mode), systemImage: modeSymbol(record.mode))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RTTheme.accent)
                Spacer()
                Text(record.timestamp, format: .dateTime.month().day().hour().minute())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text(record.translatedText)
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            Text(record.sourceText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            Text("\(localizedLanguage(record.sourceLanguageCode)) → \(localizedLanguage(record.targetLanguageCode))")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityHint(settings.snapshot.appLanguageCode == "zh" ? "轻扫删除，长按显示更多操作。" : "Swipe to delete. Long press for actions.")
    }

    private func copy(_ record: TranslationHistoryRecord) {
        #if os(iOS)
        UIPasteboard.general.string = record.translatedText
        #endif
        copiedRecordID = record.id
    }

    private func localizedLanguage(_ code: String) -> String {
        ui.localizedLanguageName(code: code, fallback: code)
    }

    private func localizedModeTitle(_ mode: TranslationMode) -> String {
        guard settings.snapshot.appLanguageCode == "zh" else { return mode.title }
        switch mode {
        case .textTranslation: return "文字翻译"
        case .liveTranslate: return "实时翻译"
        case .walkieTalkie: return "面对面翻译"
        case .conversation: return "双设备对话"
        case .copyIsland: return "剪贴板翻译"
        case .voiceReply: return "语音回复"
        }
    }

    private func modeSymbol(_ mode: TranslationMode) -> String {
        switch mode {
        case .textTranslation: return "text.bubble"
        case .liveTranslate: return "waveform"
        case .walkieTalkie: return "mic.and.signal.meter"
        case .conversation: return "person.2"
        case .copyIsland: return "doc.on.clipboard"
        case .voiceReply: return "mic"
        }
    }
}
