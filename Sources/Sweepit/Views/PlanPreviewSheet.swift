import AppKit
import SweepitCore
import SwiftUI

/// Read-only preview of the exact paths selected in the Clean tab.
/// Milestone 3 connects this confirmation sheet to the single validated delete path & Trash engine.
struct PlanPreviewSheet: View {
    let items: [ScanItem]
    let onClose: () -> Void

    @State private var copied = false

    private var totalBytes: Int64 {
        items.reduce(0) { $0 + $1.bytes }
    }

    private var reviewBytes: Int64 {
        items.filter { $0.risk == .review }.reduce(0) { $0 + $1.bytes }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Preview plan · \(ByteFormatting.string(from: totalBytes))")
                    .font(.system(size: 15, weight: .semibold))
                Text(subtitleText)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            Divider()
                                .padding(.leading, 10)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(item.title)
                                    .font(.system(size: 12.5, weight: .medium))
                                Text(item.risk == .review ? "Trash" : "Safe")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(item.risk == .review ? SweepitColor.review : SweepitColor.safe)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(
                                        Capsule().fill((item.risk == .review ? SweepitColor.review : SweepitColor.safe).opacity(0.15))
                                    )
                                Spacer()
                                Text(ByteFormatting.string(from: item.bytes))
                                    .font(.system(size: 12, weight: .medium))
                                    .monospacedDigit()
                            }

                            ForEach(item.targetPaths.prefix(3), id: \.self) { path in
                                Text(abbreviatedPath(path))
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            if item.targetPaths.count > 3 {
                                Text("+\(item.targetPaths.count - 3) more files")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                    }
                }
            }
            .frame(maxHeight: 260)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(SweepitColor.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(SweepitColor.hairline, lineWidth: 0.5)
            )

            HStack(spacing: 6) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 11))
                    .foregroundStyle(SweepitColor.safe)
                Text("Dry-run preview — safe deletion & Trash engine land in Milestone 3.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            HStack {
                Button(copied ? "Copied!" : "Copy paths") {
                    copyPlanToPasteboard()
                }
                .buttonStyle(.link)
                .font(.system(size: 12, weight: .medium))

                Spacer()

                Button("Done", action: onClose)
                    .buttonStyle(.borderedProminent)
                    .tint(SweepitColor.safeButton)
                    .controlSize(.regular)
            }
        }
        .padding(16)
        .frame(width: 400)
    }

    private var subtitleText: String {
        if reviewBytes > 0 {
            return "Exact locations discovered on disk. Review items (\(ByteFormatting.string(from: reviewBytes))) will move to Trash; safe caches rebuild automatically."
        }
        return "Exact locations discovered on disk. All selected caches rebuild automatically."
    }

    private func abbreviatedPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    private func copyPlanToPasteboard() {
        let lines = items.flatMap { item in
            ["# \(item.title) (\(ByteFormatting.string(from: item.bytes)) · \(item.risk.title))"]
                + item.targetPaths.map { "  \($0)" }
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}
