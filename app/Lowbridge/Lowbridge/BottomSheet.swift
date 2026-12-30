import LowbridgeGuidance
import SwiftUI
import UIKit

/// interface-next: the one sheet at the bottom of the map. It has three heights: the low one shows the head and the
/// footer, the half one adds `peek`, and the full one takes the room there is. One finger moves the sheet and then the
/// list, or the list and then the sheet. Where it goes is worked out in `SheetPhysics` (app/Guidance, tested there).
struct BottomSheet<Head: View, Peek: View, Rest: View, Foot: View>: View {
    @Binding var detent: SheetDetent
    /// From the bottom of the safe area to the top of it: less than the screen while the keyboard is up.
    var room: CGFloat
    /// What is showing: a new page starts at its top.
    var page = ""
    /// A row the list should bring into view (the result picked on the map).
    var scrollTo: Int? = nil
    /// The height the sheet has come to rest at below full, so the map can keep what matters above it.
    var onRest: (CGFloat) -> Void = { _ in }
    @ViewBuilder var head: Head
    @ViewBuilder var peek: Peek
    @ViewBuilder var rest: Rest
    @ViewBuilder var foot: Foot

    @State private var headHeight: CGFloat = 0
    @State private var peekHeight: CGFloat = 0
    @State private var footHeight: CGFloat = 0
    @State private var held: CGFloat?  // the height under the finger
    @State private var dragged: CGFloat = 0  // how far the drag on the head had come at its last change
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var stops: SheetStops {
        let low = headHeight + footHeight
        return SheetStops(low: Double(low), mid: peekHeight > 0 ? Double(low + peekHeight) : nil, full: Double(max(room - 12, 0)))
    }
    private var height: CGFloat { held ?? CGFloat(stops[detent]) }
    private var spring: Animation? { reduceMotion ? nil : .interpolatingSpring(stiffness: 420, damping: 41) }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                handle
                head
            }
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(.rect)
            .gesture(headDrag)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headHeight = $0 }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        VStack(spacing: 0) { peek }
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { peekHeight = $0 }
                        rest
                    }
                    .background(SheetScrollLink(move: { up, atTop in move(up, listAtTop: atTop) }, end: { release($0) }))
                }
                .scrollBounceBehavior(.always)
                .scrollDismissesKeyboard(.immediately)
                // below full height the list stops at the sheet's own edge, not half a line further under the home indicator
                .mask { Rectangle().padding(.bottom, detent == .full ? -80 : 0) }
                .onChange(of: scrollTo, initial: true) { _, id in if let id { withAnimation(spring) { proxy.scrollTo(id, anchor: .center) } } }
            }
            .id(page)
            VStack(spacing: 0) { foot }
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footHeight = $0 }
        }
        .frame(height: height, alignment: .top)
        .sheetSurface()
        .animation(held == nil ? spring : nil, value: height)
        .onChange(of: stops[detent], initial: true) { _, h in if detent != .full { onRest(CGFloat(h)) } }
    }

    private var handle: some View {
        Button { detent = SheetPhysics.next(after: detent, stops: stops) } label: {
            Capsule().fill(Color.secondary.opacity(0.5)).frame(width: 44, height: 5)
                .frame(maxWidth: .infinity, minHeight: 22)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(detent == .full ? "Show less" : "Show more")
        .accessibilityIdentifier("sheet-handle")
    }

    private var headDrag: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { v in
                let up = dragged - v.translation.height
                dragged = v.translation.height
                _ = move(up, listAtTop: true)
            }
            .onEnded { v in
                dragged = 0
                release(-v.velocity.height)
            }
    }

    /// Takes the sheet `up` points with the finger. True when the sheet used them, so the list must not scroll.
    private func move(_ up: CGFloat, listAtTop: Bool) -> Bool {
        let from = held ?? height
        let next = SheetPhysics.move(Double(from), up: Double(up), listAtTop: listAtTop, stops: stops)
        if next.holdsList { held = CGFloat(next.height) }
        return next.holdsList
    }

    private func release(_ velocityUp: CGFloat) {
        guard let h = held else { return }
        detent = SheetPhysics.settle(Double(h), velocity: Double(velocityUp), stops: stops)
        held = nil
    }
}

/// Listens to the pan of the scroll view this sits in, so the same finger can move the sheet. While the sheet is
/// moving, the list is put back where it was.
private struct SheetScrollLink: UIViewRepresentable {
    var move: (_ up: CGFloat, _ listAtTop: Bool) -> Bool
    var end: (_ velocityUp: CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Finder {
        let v = Finder()
        v.isUserInteractionEnabled = false
        v.found = { [weak coordinator = context.coordinator] in coordinator?.attach($0) }
        return v
    }

    func updateUIView(_ view: Finder, context: Context) {
        context.coordinator.move = move
        context.coordinator.end = end
    }

    final class Finder: UIView {
        var found: ((UIScrollView) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            var v = superview
            while let s = v, !(s is UIScrollView) { v = s.superview }
            if let scroll = v as? UIScrollView { found?(scroll) }
        }
    }

    @MainActor final class Coordinator: NSObject {
        var move: (CGFloat, Bool) -> Bool = { _, _ in false }
        var end: (CGFloat) -> Void = { _ in }
        private weak var scroll: UIScrollView?
        private var last: CGFloat = 0
        private var pinned: CGFloat = 0  // where the list was before this movement
        private var held = false

        func attach(_ s: UIScrollView) {
            guard scroll !== s else { return }
            scroll?.panGestureRecognizer.removeTarget(self, action: #selector(pan(_:)))
            scroll = s
            pinned = s.contentOffset.y
            s.panGestureRecognizer.addTarget(self, action: #selector(pan(_:)))
        }

        @objc private func pan(_ g: UIPanGestureRecognizer) {
            guard let s = scroll else { return }
            let y = g.translation(in: s.window).y, top = -s.adjustedContentInset.top
            switch g.state {
            case .began:
                last = y
                pinned = max(s.contentOffset.y, top)
                held = false
            case .changed:
                let up = last - y
                last = y
                if move(up, pinned <= top + 0.5) {
                    held = true
                    s.contentOffset.y = pinned
                } else {
                    pinned = max(s.contentOffset.y, top)
                }
            case .ended, .cancelled, .failed:
                guard held else { return }
                held = false
                s.setContentOffset(CGPoint(x: s.contentOffset.x, y: pinned), animated: false)  // no glide: the flick was the sheet's
                end(-g.velocity(in: s.window).y)
            default:
                break
            }
        }
    }
}
