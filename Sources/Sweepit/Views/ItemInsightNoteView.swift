import SweepitCore
import SwiftUI

/// Small note about a scan item. Shown only for items that grew notably or came back.
struct ItemInsightNoteView: View {
    let note: ItemInsightNote

    var body: some View {
        switch note {
        case .grew(let bytes):
            label("+\(ByteFormatting.string(from: bytes)) this week", systemImage: "arrow.up.right")
                .foregroundStyle(SweepitColor.warningText)
                .help("Grew by \(ByteFormatting.string(from: bytes)) over its typical size in this week's scans")
        case .backAfterCleaning(let cleanedAt):
            label("Back after cleaning on \(cleanedAt.formatted(.dateTime.month(.abbreviated).day()))", systemImage: "arrow.counterclockwise")
                .foregroundStyle(SweepitColor.muted)
                .help("This was cleaned on \(cleanedAt.formatted(date: .long, time: .shortened)) and has grown back")
        }
    }

    private func label(_ text: String, systemImage: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: systemImage)
                .font(.caption2.weight(.semibold))
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline.weight(.medium))
                .monospacedDigit()
                .lineLimit(1)
        }
    }
}
