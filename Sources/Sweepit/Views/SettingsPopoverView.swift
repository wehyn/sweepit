import AppKit
import SweepitCore
import SwiftUI

struct SettingsPopoverView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Menu bar readout")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)

                ForEach(MenuBarMetric.allCases) { metric in
                    Button {
                        model.menuBarMetric = metric
                    } label: {
                        HStack {
                            Text(metric.title)
                                .font(.system(size: 12.5))
                            Spacer()
                            Text(previewValue(for: metric))
                                .font(.system(size: 12))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            Image(systemName: "checkmark")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(SweepitColor.live)
                                .opacity(model.menuBarMetric == metric ? 1 : 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(model.menuBarMetric == metric ? SweepitColor.live.opacity(0.14) : .clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Full Disk Access")
                        .font(.system(size: 12.5))
                    Spacer()
                    fdaStatusBadge
                }

                if model.fdaStatus != .granted {
                    Button("Open Privacy Settings…") {
                        model.openFullDiskAccessSettings()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11.5))
                }

                Toggle(isOn: Binding(
                    get: { model.launchAtLoginState == .enabled },
                    set: { model.setLaunchAtLogin($0) }
                )) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Launch at login")
                            .font(.system(size: 12.5))
                        if model.launchAtLoginState == .unavailable {
                            Text("Available when run as Sweepit.app")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .disabled(model.launchAtLoginState == .unavailable)

                Toggle("Trash review items", isOn: $model.trashReviewItems)
                    .font(.system(size: 12.5))
                    .toggleStyle(.switch)
                    .controlSize(.mini)

                if let error = model.launchAtLoginError {
                    Text(error)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.red)
                }
            }
            .padding(.horizontal, 6)

            Divider()

            SettingsInsightsSection(model: model)

            Divider()

            Button {
                model.openOperationLog()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Text("Operation log…")
                        .font(.system(size: 12.5))
                    Spacer()
                    if !model.operationHistory.isEmpty {
                        Text("\(model.operationHistory.count)")
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(SweepitColor.controlFill))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4.5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Divider()

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                HStack {
                    Text("Quit Sweepit")
                        .font(.system(size: 12.5))
                    Spacer()
                    Text("⌘Q")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("q", modifiers: .command)
        }
        .padding(10)
        .frame(width: 248)
    }

    @ViewBuilder
    private var fdaStatusBadge: some View {
        switch model.fdaStatus {
        case .granted:
            HStack(spacing: 4) {
                Circle().fill(SweepitColor.safe).frame(width: 6, height: 6)
                Text("Granted")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(SweepitColor.safe)
            }
        case .denied:
            HStack(spacing: 4) {
                Circle().fill(SweepitColor.review).frame(width: 6, height: 6)
                Text("Not granted")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(SweepitColor.review)
            }
        case .unknown:
            Text("Unknown")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
    }

    private func previewValue(for metric: MenuBarMetric) -> String {
        switch metric {
        case .freeSpace:
            ByteFormatting.compactMenuBar(from: model.volume.availableBytes)
        case .reclaimable:
            model.totalReclaimableBytes > 0
                ? ByteFormatting.compactMenuBar(from: model.totalReclaimableBytes)
                : "—"
        case .cpuLoad:
            if let cpu = model.liveCPUPercent {
                "\(Int(cpu.rounded()))%"
            } else {
                "—%"
            }
        }
    }
}
