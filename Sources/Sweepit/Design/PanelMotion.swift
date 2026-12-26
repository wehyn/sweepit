import SwiftUI

/// The panel's one animation: a soft spring without bounce. Everything turns off with Reduce Motion.
enum PanelMotion {
    static let smooth = Animation.smooth(duration: 0.32)
    /// Hover and press feedback, which has to feel immediate.
    static let quick = Animation.easeOut(duration: 0.12)
    /// Controls that appear under the pointer. A spring, so leaving halfway turns around without a jump.
    static let reveal = Animation.smooth(duration: 0.24)
}

private struct SmoothAnimation<Value: Equatable>: ViewModifier {
    let animation: Animation
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}

extension View {
    /// Animates this view's changes when `value` changes, unless Reduce Motion is on.
    func smoothly(_ value: some Equatable, _ animation: Animation = PanelMotion.smooth) -> some View {
        modifier(SmoothAnimation(animation: animation, value: value))
    }

    /// Rolls the digits of a number that changes in place.
    func rollingNumber(_ text: String) -> some View {
        contentTransition(.numericText()).smoothly(text)
    }
}

/// Opening a page slides it in from the right, going back slides it in from the left.
struct PageSlide: Transition {
    /// Read while the transition runs, because the page that leaves was drawn before the direction
    /// of this change was known.
    let model: AppModel

    func body(content: Content, phase: TransitionPhase) -> some View {
        let direction: CGFloat = model.isGoingBack ? -1 : 1
        content
            // The leaving page is gone before the arriving one is readable, so their text never mixes.
            .animation(phase == .didDisappear ? PanelMotion.quick : PanelMotion.smooth.delay(0.06)) {
                $0.opacity(phase.isIdentity ? 1 : 0)
            }
            .offset(x: phase == .willAppear ? 36 * direction : phase == .didDisappear ? -36 * direction : 0)
    }
}

extension AnyTransition {
    /// Cards that appear between others, such as the result of a clean.
    static var card: AnyTransition { .opacity.combined(with: .scale(scale: 0.96)) }
}
