import SwiftUI

/// One of a fan's chips: a stack set aside, or an action.
struct FanItem: Identifiable {
    let id: String
    let title: String
    let symbolImage: String
    /// Cards, after the title (a stack's).
    var count: Int? = nil
    var isDestructive = false
    /// A flick up on the capsule chooses it (one item of a fan).
    var isFlicked = false
    /// Chosen.
    let action: @MainActor () -> Void
    /// Closes it (a stack set aside): slide off its chip to the left, then let go (`nil`: it
    /// can't be).
    var onClose: (@MainActor () -> Void)? = nil
}

/// A capsule (`base`) whose chips fan out upwards, like a menu in iOS: hold it (or slide up) and
/// they come out over a blur (`isOpen`, which the screen shows), the nearest first; slide to one
/// (it's highlighted) and let go to choose it. Let go back on the capsule and they stay out, as a
/// menu does; anywhere else, they fold. A tap does the capsule's own thing (`onTap`: search), or
/// folds them while they're out. A flick up (without holding) chooses its flicked one
/// (`FanItem.isFlicked`) straight away, like the home bar's flick. The set-aside
/// stacks' chip and every stack page's capsule (`StackCaption`) work this way.
struct HoldFan<Base: View>: View {
    /// Nearest the capsule first.
    let items: [FanItem]
    @Binding var isOpen: Bool
    /// A tap on the capsule, where it landed on screen (`nil`: the chips come out).
    var onTap: (@MainActor (CGPoint) -> Void)? = nil
    @ViewBuilder let base: () -> Base

    @State private var highlighted: String?
    /// Slid off to the left of a closable chip: letting go closes it (the fan stays out).
    @State private var closing: String?
    /// The finger on it now (`nil`: none).
    @State private var touch: Touch?
    @State private var holdTask: Task<Void, Never>?
    /// The capsule's frame on screen: the finger's place is measured from it, so the chips
    /// coming out never move it.
    @State private var baseFrame: CGRect = .zero
    /// Each chip's width (they're centered over the capsule): a finger beside one isn't on it.
    @State private var chipWidths: [String: CGFloat] = [:]
    /// While the finger is down with them out, they all lean a little its way, as a menu's
    /// preview does.
    @State private var lean: CGSize = .zero
    /// How much of the finger's move they follow.
    private static var leaning: CGFloat { 0.06 }

    private struct Touch {
        /// Fanned out when the finger came down.
        let wasOpen: Bool
        /// It's moved: not a tap.
        var hasMoved = false
        /// Held long enough to fan them out: not a tap.
        var isHeld = false
    }

    /// How fast up a flick goes, in points a second.
    private static var flickSpeed: CGFloat { 800 }

    /// From one chip to the next.
    private static var step: CGFloat { FanChip.height + 8 }

    /// How far beside a chip the finger still chooses it.
    private static var chipMargin: CGFloat { 4 }
    /// A long chip closes this far left of the screen's middle (where the chips are centred),
    /// before the finger is off it: a short one, as soon as the finger leaves it.
    private static var closeReach: CGFloat { 100 }
    /// How far a chip about to close moves aside (it slides there; it doesn't follow the finger).
    private static var closeShift: CGFloat { 48 }
    /// Its slide there and back: a quadratic ease out.
    private static var closeSlide: Animation { .timingCurve(0.25, 0.46, 0.45, 0.94, duration: 0.7) }

    var body: some View {
        base()
            // Fanned out, it's lifted, as a held item is under a menu.
            .scaleEffect(isOpen ? 1.08 : 1)
            .shadow(color: .black.opacity(isOpen ? 0.25 : 0), radius: isOpen ? 12 : 0, y: isOpen ? 4 : 0)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { baseFrame = $0 }
            .gesture(press)
            // The chips, above it; while they're out, they (and the capsule) take the touches.
            .overlay(alignment: .bottom) {
                ZStack(alignment: .bottom) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { place, item in
                        chip(item, place: place)
                    }
                }
                .frame(width: max(baseFrame.width, 260), height: fanHeight, alignment: .bottom)
                .contentShape(Rectangle())
                .gesture(press)
                .allowsHitTesting(isOpen)
                .accessibilityHidden(true)
            }
            .offset(lean)
            .animation(.smooth(duration: 0.25), value: isOpen)
            .sensoryFeedback(.selection, trigger: highlighted) { _, new in new != nil }
            .sensoryFeedback(.impact(weight: .medium), trigger: closing) { _, new in new != nil }
            // Coming out, as a menu does under a hold: a heavy impact (one below a rigid one).
            .sensoryFeedback(.impact(weight: .heavy, intensity: 1), trigger: isOpen) { old, new in new && !old }
            .onChange(of: items.isEmpty) { _, empty in if empty { isOpen = false } }
            .accessibilityActions {
                ForEach(items) { item in
                    Button(item.title) { choose(item) }
                }
            }
    }

    private var fanHeight: CGFloat {
        baseFrame.height + 8 + CGFloat(items.count) * Self.step
    }

    /// Item `place`'s chip: that many steps over the capsule when out (behind it, folded).
    private func chip(_ item: FanItem, place: Int) -> some View {
        let y: CGFloat = isOpen ? -(baseFrame.height + 8 + CGFloat(place) * Self.step) : 0
        let isClosing = item.id == closing
        return FanChip(title: item.title, symbolImage: item.symbolImage, count: item.count,
                       isDestructive: item.isDestructive || isClosing, isHighlighted: item.id == highlighted)
            // Its own width, before the frame (which spans the fan).
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chipWidths[item.id] = $0 }
            .frame(maxWidth: 260)
            .offset(x: isClosing ? -Self.closeShift : 0, y: y)
            .opacity(isClosing ? 0.6 : 1)
            .animation(Self.closeSlide, value: isClosing)
            .transition(.move(edge: .leading).combined(with: .opacity))
            .opacity(isOpen ? 1 : 0)
    }

    /// One touch does it all. Held (or slid up): out they come. Moving: the chip under the finger
    /// is highlighted, and they lean a little its way. Let go on one, it's chosen; back on the
    /// capsule, they stay out; anywhere else, they fold. A tap brings them out, or, while they're
    /// out, folds them (otherwise it's the capsule's `onTap`). Flicked up, without holding: the
    /// flicked one.
    private var press: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                if touch == nil {
                    touch = Touch(wasOpen: isOpen)
                    holdTask = Task {
                        try? await Task.sleep(for: .milliseconds(300))
                        guard !Task.isCancelled, touch?.hasMoved == false else { return }
                        touch?.isHeld = true
                        isOpen = true
                    }
                }
                let t = value.translation
                if abs(t.width) > 6 || abs(t.height) > 6 { touch?.hasMoved = true }
                if !isOpen, t.height < -12 { isOpen = true }  // slid up: no need to wait for the hold
                guard isOpen else { return }
                lean = CGSize(width: t.width * Self.leaning, height: t.height * Self.leaning)
                let closable = closableItem(at: value.location)?.id
                if closable != closing { closing = closable }
                // About to close: not chosen as well.
                let found = closable == nil ? item(at: value.location) : nil
                if found?.id != highlighted { highlighted = found?.id }
            }
            .onEnded { value in
                holdTask?.cancel()
                let ended = touch ?? Touch(wasOpen: isOpen)
                touch = nil
                defer {
                    highlighted = nil
                    closing = nil
                    withAnimation(.spring(duration: 0.3)) { lean = .zero }
                }
                // Let go off a stack's chip to the left: it closes, and the others stay out.
                if let id = closing, let item = items.first(where: { $0.id == id }), let close = item.onClose {
                    withAnimation(.smooth(duration: 0.25)) { close() }
                    return
                }
                let isTap = !ended.hasMoved && !ended.isHeld
                let isFlick = !ended.wasOpen && !ended.isHeld && value.velocity.height < -Self.flickSpeed
                if isFlick, let flicked = items.first(where: \.isFlicked) {
                    choose(flicked)
                } else if let found = item(at: value.location) {
                    choose(found)
                } else if ended.wasOpen || !baseFrame.insetBy(dx: -8, dy: -8).contains(value.location) {
                    isOpen = false  // let go off them, or a tap on the capsule while they're out
                } else if isTap {
                    if let onTap { onTap(value.location) } else { isOpen = true }
                }
                // Otherwise, let go back on the capsule after bringing them out: they stay out.
            }
    }

    /// The chip fanned out at a point on screen. Each one's band starts a little under it: the
    /// capsule keeps its whole height (a finger on its top half isn't on the chip above). Across,
    /// the chip's own width, and a little more each side.
    private func item(at point: CGPoint) -> FanItem? {
        guard isOpen else { return nil }
        let aboveBase = baseFrame.maxY - point.y - baseFrame.height - 4
        guard aboveBase >= 0 else { return nil }
        let place = Int((aboveBase / Self.step).rounded(.down))
        guard items.indices.contains(place) else { return nil }
        let item = items[place]
        let halfWidth = (chipWidths[item.id] ?? 260) / 2 + Self.chipMargin
        return abs(point.x - baseFrame.midX) <= halfWidth ? item : nil
    }

    /// A closable chip whose row the finger is on, once the finger has left it on the left, or
    /// gone `closeReach` left of the middle, whichever comes first (a long chip's edge is far).
    private func closableItem(at point: CGPoint) -> FanItem? {
        guard isOpen else { return nil }
        let aboveBase = baseFrame.maxY - point.y - baseFrame.height - 4
        guard aboveBase >= 0 else { return nil }
        let place = Int((aboveBase / Self.step).rounded(.down))
        guard items.indices.contains(place), items[place].onClose != nil else { return nil }
        let item = items[place]
        let offChip = baseFrame.midX - (chipWidths[item.id] ?? 260) / 2 - Self.chipMargin
        let reach = baseFrame.midX - Self.closeReach
        return point.x < max(offChip, reach) ? item : nil
    }

    private func choose(_ item: FanItem) {
        isOpen = false
        item.action()
    }
}

/// A chip: an icon, a title, and a count after it.
struct FanChip: View {
    let title: String
    let symbolImage: String
    /// A set-aside stack's cards: the chip is a small card (a folded corner, the count in a
    /// badge), not a menu item's pill.
    var count: Int? = nil
    var isDestructive = false
    /// Under the finger: letting go chooses it.
    var isHighlighted = false

    static let height: CGFloat = 36

    private var shape: AnyShape {
        count == nil ? AnyShape(Capsule()) : AnyShape(FoldedCard())
    }

    var body: some View {
        let label = HStack(spacing: 6) {
            Image(systemName: symbolImage)
                .foregroundStyle(isDestructive ? AnyShapeStyle(.red) : AnyShapeStyle(.tint))
            Text(title)
                .foregroundStyle(isDestructive ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.subheadline)
        .padding(.horizontal, 14)
        .frame(height: Self.height)
        .background(isHighlighted ? Color.accentColor.opacity(0.18) : .clear, in: shape)

        Group {
            if #available(iOS 26.0, *) {
                label.glassEffect(.regular, in: shape)
            } else {
                label.background(.bar, in: shape)
            }
        }
        // The fold's flap, and the count.
        .overlay(alignment: .topTrailing) {
            if count != nil {
                FoldFlap()
                    .fill(.secondary.opacity(0.35))
                    .frame(width: FoldedCard.fold, height: FoldedCard.fold)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topLeading) {
            if let count {
                Text(count, format: .number)
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 18, minHeight: 18)
                    .background(isDestructive ? Color.red : Color.accentColor, in: Capsule())
                    .offset(x: -6, y: -7)
                    .accessibilityLabel(Text("^[\(count) card](inflect: true)"))
            }
        }
        .scaleEffect(isHighlighted ? 1.06 : 1)
        .animation(.smooth(duration: 0.15), value: isHighlighted)
    }
}

/// A small card, its top right corner folded down (a set-aside stack's chip).
private struct FoldedCard: Shape {
    static let fold: CGFloat = 10
    private let radius: CGFloat = 8

    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + radius, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - Self.fold, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + Self.fold))
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.maxY), radius: radius)
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.minY), radius: radius)
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY), radius: radius)
        p.closeSubpath()
        return p
    }
}

/// The folded corner's flap, in its own square (top right of the card).
private struct FoldFlap: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}
