import SwiftUI

/// Live elapsed-time label, e.g. "23s" or "2m 05s".
func aicadElapsedText(since start: Date?, now: Date) -> String {
    guard let start else { return "0s" }
    let seconds = max(0, Int(now.timeIntervalSince(start)))
    if seconds < 60 { return "\(seconds)s" }
    return String(format: "%dm %02ds", seconds / 60, seconds % 60)
}

/// Prominent working indicator with spinner, stage label, ticking timer, and Cancel.
struct ActivityPill: View {
    @EnvironmentObject var store: CADStore
    var compact: Bool = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { context in
            HStack(spacing: compact ? 6 : 10) {
                ProgressView()
                    .controlSize(compact ? .small : .regular)
                    .progressViewStyle(.circular)
                VStack(alignment: .leading, spacing: 1) {
                    Text(store.activeStage.isEmpty ? "Working…" : store.activeStage)
                        .font(compact ? .caption.weight(.semibold) : .headline)
                        .lineLimit(1)
                    if !compact {
                        Text("Working for \(aicadElapsedText(since: store.activityStartDate, now: context.date)). Grok can take a few minutes on detailed models.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if compact {
                    Text(aicadElapsedText(since: store.activityStartDate, now: context.date))
                        .font(.caption.monospacedDigit().weight(.semibold))
                }
                Button("Cancel") {
                    store.cancelCurrentOperation()
                }
                .controlSize(compact ? .small : .regular)
                .help("Stop the current Grok request or render")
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
}
