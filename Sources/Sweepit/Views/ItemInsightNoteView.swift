import SweepitCore
import SwiftUI

/// Small inline note beside a Clean row title. Shown only for rows that grew notably or came back.
struct ItemInsightNoteView: View {
    let note: ItemInsightNote

    var body: some View {
        switch note {
        case .grew(let bytes):
            Text("+\(ByteFormatting.string(from: bytes)) this week")
                .font(.system(size: 10.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(SweepitColor.review)
                .lineLimit(1)
                .help("Grew by \(ByteFormatting.string(from: bytes)) over its typical size in this week's scans")
        case .backAfterCleaning(let cleanedAt):
            HStack(spacing: 2) {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 8.5, weight: .semibold))
                Text("Back after cleaning on \(cleanedAt.formatted(.dateTime.month(.abbreviated).day()))")
                    .lineLimit(1)
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
            .help("This was cleaned on \(cleanedAt.formatted(date: .long, time: .shortened)) and has grown back")
        }
    }
}
