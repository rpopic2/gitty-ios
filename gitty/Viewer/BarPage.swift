import SwiftUI

/// A screen with the bar at the bottom. The bar hides as the content is scrolled down, and shows again
/// each time the screen appears; while its menu is out, the rest blurs.
struct BarPage<Content: View, Bar: View>: View {
    /// SwiftUI lists are followed here. The code's UIKit ones set it themselves.
    /// Not set in an animation: it would run through the scrolling list and stop a fling.
    @Binding var isHidden: Bool
    let content: Content
    /// With whether its menu is out.
    let bar: (Binding<Bool>) -> Bar
    @State private var isMenuOpen = false
    @State private var scroll = BarScroll()

    init(isHidden: Binding<Bool>, @ViewBuilder content: () -> Content,
         @ViewBuilder bar: @escaping (_ isMenuOpen: Binding<Bool>) -> Bar) {
        _isHidden = isHidden
        self.content = content()
        self.bar = bar
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            content
                .onScrollPhaseChange { _, phase, context in
                    if phase == .interacting { scroll.tracker.beginDrag(at: context.geometry.contentOffset.y) }
                    scroll.phase = phase
                }
                .onScrollGeometryChange(for: ScrollGeometry.self, of: { $0 }) { _, place in scrolled(place) }
            StatusBarBackground()
            if isMenuOpen {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea()
                    .onTapGesture { isMenuOpen = false }
                    .transition(.opacity)
            }
            // Only the bar animates: the list keeps scrolling undisturbed.
            bar($isMenuOpen)
                .padding(.horizontal, 24)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity)
                .modifier(SlidesAway(isHidden: $isHidden))
                // The keyboard covers it, or it'd cover what's typed in.
                .frame(maxHeight: .infinity, alignment: .bottom)
                .ignoresSafeArea(.keyboard)
        }
        .animation(.smooth(duration: 0.25), value: isMenuOpen)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { isHidden = false }
    }

    private func scrolled(_ place: ScrollGeometry) {
        scroll.tracker.isCollapsed = isHidden
        let change = scroll.tracker.moved(
            to: place.contentOffset.y, top: -place.contentInsets.top,
            bottom: place.contentSize.height + place.contentInsets.bottom - place.containerSize.height,
            isUserScrolling: scroll.phase == .interacting || scroll.phase == .decelerating,
            isCoasting: scroll.phase == .decelerating, contentHeight: place.contentSize.height
        )
        if let change { isHidden = change }
    }
}

/// Only this reads whether the bar is hidden: read in the page, all of it was made again each time, and the
/// scrolling stuttered.
private struct SlidesAway: ViewModifier {
    @Binding var isHidden: Bool

    func body(content: Content) -> some View {
        content
            .offset(y: isHidden ? 120 : 0)
            .opacity(isHidden ? 0 : 1)
            .allowsHitTesting(!isHidden)
            .animation(.smooth(duration: 0.25), value: isHidden)
    }
}

/// Solid, in the same color on every page, so what's scrolled doesn't show behind the time and battery.
/// iOS only has this with a navigation bar.
struct StatusBarBackground: View {
    var body: some View {
        Color.clear
            .frame(height: 0)
            .background(Color(uiColor: .systemBackground), ignoresSafeAreaEdges: .top)
            .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// Not observed: it changes as the list scrolls.
@MainActor
private final class BarScroll {
    var tracker = BarCollapseTracker()
    var phase = ScrollPhase.idle
}
