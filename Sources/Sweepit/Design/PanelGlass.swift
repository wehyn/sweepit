import SwiftUI

/// The menu bar window is already Liquid Glass on macOS 26 and later, so only the controls that float
/// over its content add glass. macOS 15 gets system materials.
extension View {
    @ViewBuilder
    func barGlass(in shape: some InsettableShape) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
        }
    }

    /// Bar that content scrolls under. macOS 26 blurs the content beneath it.
    @ViewBuilder
    func panelBar(edge: VerticalEdge, @ViewBuilder content: () -> some View) -> some View {
        if #available(macOS 26.0, *) {
            safeAreaBar(edge: edge, spacing: 0, content: content)
        } else {
            safeAreaInset(edge: edge, spacing: 0) {
                content().background(edge == .top ? AnyShapeStyle(.bar) : AnyShapeStyle(.clear))
            }
        }
    }
}

/// Round toolbar button in the system's glass style.
struct ToolbarGlassButton: View {
    let title: String
    let systemImage: String
    /// Shows a spinner in place of the symbol.
    var isBusy = false
    let action: () -> Void

    var body: some View {
        styled(
            Button(action: action) {
                Label(title, systemImage: systemImage)
                    .labelStyle(.iconOnly)
                    .opacity(isBusy ? 0 : 1)
                    .overlay {
                        if isBusy { ProgressView().controlSize(.small) }
                    }
                    .frame(width: 20, height: 20)
            }
        )
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .help(title)
    }

    @ViewBuilder
    private func styled(_ button: some View) -> some View {
        if #available(macOS 26.0, *) {
            button.buttonStyle(.glass)
        } else {
            button.buttonStyle(.bordered)
        }
    }
}
