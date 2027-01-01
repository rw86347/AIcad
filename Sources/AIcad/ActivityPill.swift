import SwiftUI

/// Live elapsed-time label, e.g. "23s" or "2m 05s".
func aicadElapsedText(since start: Date?, now: Date) -> String {
    guard let start else { return "0s" }
    let seconds = max(0, Int(now.timeIntervalSince(start)))
    if seconds < 60 { return "\(seconds)s" }
    return String(format: "%dm %02ds", seconds / 60, seconds % 60)
}

/// Prominent working indicator with stage label, ticking timer, and Cancel.
/// Uses a plain symbol instead of an indeterminate ProgressView, and a store clock
/// instead of TimelineView, so the thinking UI cannot drive a SwiftUI layout loop.
struct ActivityPill: View {
    @EnvironmentObject var store: CADStore
    var compact: Bool = false

    var body: some View {
        HStack(spacing: compact ? 6 : 10) {
            Image(systemName: "sparkles")
                .font(compact ? .caption.weight(.semibold) : .body.weight(.semibold))
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text(!store.backgroundProgress.isEmpty && !store.isSending && !store.isRendering ? store.backgroundProgress : (store.activeStage.isEmpty ? "Working…" : store.activeStage))
                    .font(compact ? .caption.weight(.semibold) : .headline)
                    .lineLimit(1)
                if !compact {
                    Text(store.isSending
                         ? "Working for \(aicadElapsedText(since: store.activityStartDate, now: store.activityClock)). AI can take a few minutes on detailed models."
                         : "Working in the background for \(aicadElapsedText(since: store.activityStartDate, now: store.activityClock)). You can continue using AIcad.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if compact {
                Text(aicadElapsedText(since: store.activityStartDate, now: store.activityClock))
                    .font(.caption.monospacedDigit().weight(.semibold))
            }
            Button {
                store.cancelCurrentOperation()
            } label: {
                Label("Stop", systemImage: "stop.fill")
            }
            .tint(.red)
            .buttonStyle(.borderedProminent)
            .controlSize(compact ? .small : .regular)
            .help("Stop the current AI request or render")
        }
        .padding(.horizontal, compact ? 8 : 14)
        .padding(.vertical, compact ? 4 : 10)
        .background(
            RoundedRectangle(cornerRadius: compact ? 8 : 12)
                .fill(Color.accentColor.opacity(compact ? 0.18 : 0.16))
        )
        .overlay(
            RoundedRectangle(cornerRadius: compact ? 8 : 12)
                .stroke(Color.accentColor.opacity(0.7), lineWidth: compact ? 1 : 1.5)
        )
    }
}
