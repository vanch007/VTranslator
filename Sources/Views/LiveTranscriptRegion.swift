import SwiftUI

struct LiveTranscriptRegion: View {
    let title: String
    let text: String
    let placeholder: String
    let isPrimary: Bool
    let latestButtonTitle: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var followsLatest = true

    private var displayText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? placeholder : text
    }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(title)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(isPrimary ? Color.teal.opacity(0.72) : Color.white.opacity(0.36))
                    Spacer()
                    if !followsLatest {
                        Button(latestButtonTitle, systemImage: "arrow.down.to.line") {
                            followsLatest = true
                            scrollToLatest(proxy)
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.teal)
                        .padding(.vertical, 8)
                    }
                }
                ScrollView {
                    Text(displayText)
                        .font(isPrimary ? .title3.weight(.semibold) : .subheadline)
                        .foregroundStyle(isPrimary ? Color.teal : Color.white.opacity(0.58))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    Color.clear.frame(height: 1).id("latest")
                }
                .scrollIndicators(.hidden)
                .frame(maxHeight: .infinity)
                .clipped()
                .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { _ in
                    followsLatest = false
                })
                .onAppear { proxy.scrollTo("latest", anchor: .bottom) }
                .onChange(of: text) { _, newText in
                    if newText.isEmpty { followsLatest = true }
                    if followsLatest { scrollToLatest(proxy) }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isPrimary ? Color.teal.opacity(0.075) : Color.white.opacity(0.035))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(isPrimary ? Color.teal.opacity(0.14) : Color.white.opacity(0.06), lineWidth: 0.5)
        }
    }

    private func scrollToLatest(_ proxy: ScrollViewProxy) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.18)) {
            proxy.scrollTo("latest", anchor: .bottom)
        }
    }
}
