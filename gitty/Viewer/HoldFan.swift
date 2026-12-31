import SwiftUI

struct FanItem: Identifiable {
    let id: String
    let title: String
    let symbolImage: String
    /// Cards, after the title (a stack's).
    var count: Int? = nil
    /// A blue dot after the title.
    var isNew = false
    var isDestructive = false
    /// A flick up on the capsule chooses it (one item of a fan).
    var isFlicked = false
    /// Ticked or not: choosing it leaves the chips out (`nil`: nothing to tick).
    var isTicked: Bool? = nil
    /// The page on screen, or the one chosen of a few.
    var isCurrent = false
    /// A page gone back from.
    var isFaded = false
    let action: () -> Void
    /// Slide its chip off to the left, then let go, to close it (`nil`: it can't be).
    var onClose: (() -> Void)? = nil

    static func info(_ action: @escaping () -> Void) -> FanItem {
        FanItem(id: "info", title: String(localized: "Show Info"), symbolImage: "info.circle", action: action)
    }
}

/// A capsule whose chips fan out upwards, like an iOS menu: tap it, or hold it (or slide up), slide to
/// one and let go to choose it. Let go back on the capsule and they stay out; anywhere else, they fold. A
/// flick up chooses the flicked item, one with a tick leaves them out, and sliding off a closable chip to the left closes it.
struct HoldFan<Base: View>: View {
    /// Nearest the capsule first, with a line between them.
    let sections: [[FanItem]]
    /// Where the chips line up with the capsule.
    var edge = HorizontalAlignment.center
    @Binding var isOpen: Bool
    @ViewBuilder let base: () -> Base

    @State private var highlighted: String?
    /// The chip slid off to the left: letting go closes it.
    @State private var closing: String?
    /// The finger on it now.
    @State private var touch: Touch?
    @State private var holdTask: Task<Void, Never>?
    /// The finger's place is measured from it, so the chips coming out never move it.
    @State private var baseFrame: CGRect = .zero
    /// A finger beside a chip isn't on it.
    @State private var chipWidths: [String: CGFloat] = [:]
    /// While the finger is down they all lean a little its way.
    @State private var lean: CGSize = .zero
    /// How much of the finger's move they follow.
    private static var leaning: CGFloat { 0.06 }

    private struct Touch {
        /// Fanned out when the finger came down.
        let wasOpen: Bool
        /// Not a tap.
        var hasMoved = false
        /// Held long enough to fan them out: not a tap.
        var isHeld = false
    }

    /// In points a second.
    private static var flickSpeed: CGFloat { 800 }

    /// From one chip to the next.
    private static var step: CGFloat { FanChip.height + 8 }
    /// The chips get smaller when they'd reach over the top of the screen.
    private var scale: CGFloat {
        let room = baseFrame.minY - 60 - CGFloat(lines.count) * Self.lineRoom
        return min(1, max(0.4, room / (CGFloat(max(1, items.count)) * Self.step)))
    }
    private var items: [FanItem] { sections.flatMap { $0 } }
    /// Each before this place.
    private var lines: [Int] {
        var count = 0
        return sections.filter { !$0.isEmpty }.dropLast().map { section in
            count += section.count
            return count
        }
    }
    private static var lineRoom: CGFloat { 12 }

    /// How far beside a chip the finger still chooses it.
    private static var chipMargin: CGFloat { 4 }
    /// A long chip closes this far left of the screen's middle, before the finger is off it.
    private static var closeReach: CGFloat { 100 }
    /// How far a chip about to close moves aside.
    private static var closeShift: CGFloat { 48 }
    /// A quadratic ease out.
    private static var closeSlide: Animation { .timingCurve(0.25, 0.46, 0.45, 0.94, duration: 0.7) }

    var body: some View {
        base()
            // Lifted, as a held item is under a menu.
            .scaleEffect(isOpen ? 1.08 : 1)
            .shadow(color: .black.opacity(isOpen ? 0.25 : 0), radius: isOpen ? 12 : 0, y: isOpen ? 4 : 0)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { baseFrame = $0 }
            .gesture(press)
            // While they're out, they and the capsule take the touches.
            .overlay(alignment: Alignment(horizontal: edge, vertical: .bottom)) {
                ZStack(alignment: Alignment(horizontal: edge, vertical: .bottom)) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { place, item in
                        chip(item, place: place)
                    }
                    ForEach(lines, id: \.self) { line in
                        Capsule()
                            .fill(.secondary)
                            .frame(width: 160, height: 1)
                            .offset(y: isOpen ? -(baseFrame.height + height(of: line) - Self.lineRoom / 2 + 4) : 0)
                            .opacity(isOpen ? 0.5 : 0)
                    }
                }
                .frame(width: max(baseFrame.width, 260), height: fanHeight,
                       alignment: Alignment(horizontal: edge, vertical: .bottom))
                .contentShape(Rectangle())
                .gesture(press)
                .allowsHitTesting(isOpen)
                .accessibilityHidden(true)
            }
            .offset(lean)
            .animation(.smooth(duration: 0.25), value: isOpen)
            .sensoryFeedback(.selection, trigger: highlighted) { _, new in new != nil }
            .sensoryFeedback(.impact(weight: .medium), trigger: closing) { _, new in new != nil }
            // As a menu under a hold.
            .sensoryFeedback(.impact(weight: .heavy, intensity: 1), trigger: isOpen) { old, new in new && !old }
            .onChange(of: items.isEmpty) { _, empty in if empty { isOpen = false } }
            .accessibilityActions {
                ForEach(items) { item in
                    Button(item.isTicked == true || item.isCurrent ? "\(item.title), on" : item.title) {
                        isOpen = false
                        item.action()
                    }
                }
            }
    }

    private var fanHeight: CGFloat {
        baseFrame.height + 8 + height(of: items.count)
    }

    /// Over the nearest chip's place.
    private func height(of place: Int) -> CGFloat {
        CGFloat(place) * Self.step * scale + CGFloat(lines.filter { place >= $0 }.count) * Self.lineRoom
    }

    /// By rows. Each starts a little under its chip: the capsule keeps its whole height.
    private func place(at point: CGPoint) -> Int? {
        let aboveBase = baseFrame.minY - point.y - 4
        return items.indices.first { height(of: $0) <= aboveBase && aboveBase < height(of: $0) + Self.step * scale }
    }

    /// That many steps over the capsule when out, behind it when folded.
    private func chip(_ item: FanItem, place: Int) -> some View {
        let y: CGFloat = isOpen ? -(baseFrame.height + 8 + height(of: place)) : 0
        let isClosing = item.id == closing
        return FanChip(title: item.title, symbolImage: item.symbolImage, count: item.count, isNew: item.isNew,
                       isDestructive: item.isDestructive || isClosing, isTicked: item.isTicked,
                       isCurrent: item.isCurrent, isFaded: item.isFaded, isHighlighted: item.id == highlighted)
            // Its own width, before the frame (which spans the fan).
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chipWidths[item.id] = $0 }
            .scaleEffect(scale, anchor: UnitPoint(x: edge == .leading ? 0 : edge == .trailing ? 1 : 0.5, y: 1))
            .frame(maxWidth: 260, alignment: Alignment(horizontal: edge, vertical: .center))
            .offset(x: isClosing ? -Self.closeShift : 0, y: y)
            .opacity(isClosing ? 0.6 : 1)
            .animation(Self.closeSlide, value: isClosing)
            .transition(.move(edge: .leading).combined(with: .opacity))
            .opacity(isOpen ? 1 : 0)
    }

    /// One touch does it all (see the type): hold or slide up, move, let go.
    private var press: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                if touch == nil {
                    touch = Touch(wasOpen: isOpen)
                    holdTask = Task {
                        try? await Task.sleep(for: .milliseconds(300))
                        guard !Task.isCancelled, touch?.hasMoved == false else { return }
                        touch?.isHeld = true
                        open()
                    }
                }
                let t = value.translation
                if abs(t.width) > 6 || abs(t.height) > 6 { touch?.hasMoved = true }
                if !isOpen, t.height < -12 { open() }  // slid up: no need to wait for the hold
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
                // Let go off a chip to the left: it closes, and the others stay out.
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
                    open()
                }
                // Let go back on the capsule: they stay out.
            }
    }

    /// In its row, on its own width and a little more each side.
    private func item(at point: CGPoint) -> FanItem? {
        guard isOpen, let index = self.place(at: point) else { return nil }
        let item = items[index]
        let halfWidth = (chipWidths[item.id] ?? 260) * scale / 2
        let middle = switch edge {
        case .leading: baseFrame.minX + halfWidth
        case .trailing: baseFrame.maxX - halfWidth
        default: baseFrame.midX
        }
        return abs(point.x - middle) <= halfWidth + Self.chipMargin ? item : nil
    }

    /// The chip the finger slid off to the left: past its edge, or `closeReach`. It stays that one,
    /// however far the finger goes up or down, until it's back to the right.
    private func closableItem(at point: CGPoint) -> FanItem? {
        guard let id = closing ?? highlighted, let item = items.first(where: { $0.id == id }), item.onClose != nil
        else { return nil }
        let offChip = baseFrame.midX - (chipWidths[id] ?? 260) * scale / 2 - Self.chipMargin
        let reach = baseFrame.midX - Self.closeReach
        return point.x < max(offChip, reach) ? item : nil
    }

    private func open() {
        isOpen = !items.isEmpty
    }

    private func choose(_ item: FanItem) {
        isOpen = item.isTicked != nil
        item.action()
    }
}

struct NewDot: View {
    var body: some View {
        Circle()
            .fill(.blue)
            .frame(width: 8, height: 8)
            .accessibilityElement()
            .accessibilityLabel("New")
    }
}

/// An icon, a title, and a count or a blue dot.
struct FanChip: View {
    let title: String
    let symbolImage: String
    var count: Int? = nil
    var isNew = false
    var isDestructive = false
    var isTicked: Bool? = nil
    var isCurrent = false
    var isFaded = false
    /// Under the finger.
    var isHighlighted = false

    static let height: CGFloat = 36

    var body: some View {
        let label = HStack(spacing: 6) {
            Image(systemName: symbolImage)
                .foregroundStyle(isDestructive ? AnyShapeStyle(.red) : AnyShapeStyle(.tint))
            Text(title)
                .foregroundStyle(isDestructive ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                .lineLimit(1)
                .truncationMode(.middle)
            if let count {
                HStack(spacing: 2) {
                    Image(systemName: "square.stack")
                    Text(count, format: .number)
                        .monospacedDigit()
                }
                .foregroundStyle(.secondary)
            }
            if isNew { NewDot() }
            if let isTicked {
                Image(systemName: isTicked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isTicked ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            }
        }
        .opacity(isFaded ? 0.5 : 1)
        .font(.subheadline)
        .padding(.horizontal, 14)
        .frame(height: Self.height)
        .background(isHighlighted || isCurrent ? Color.accentColor.opacity(0.18) : .clear, in: Capsule())

        Group {
            if #available(iOS 26.0, *) {
                label.glassEffect(.regular, in: Capsule())
            } else {
                label.background(.bar, in: Capsule())
            }
        }
        .scaleEffect(isHighlighted ? 1.06 : 1)
        .animation(.smooth(duration: 0.15), value: isHighlighted)
    }
}
