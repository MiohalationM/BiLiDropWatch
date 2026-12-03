import AppKit
import SwiftUI

/// Limits the input that reaches AppKit's rubber band while leaving its rebound animation in place.
struct ScrollEdgeBounce: NSViewRepresentable {
    func makeNSView(context: Context) -> ScrollEdgeBounceMonitor { ScrollEdgeBounceMonitor() }

    func updateNSView(_ nsView: ScrollEdgeBounceMonitor, context: Context) {}

    static func dismantleNSView(_ nsView: ScrollEdgeBounceMonitor, coordinator: Void) {
        nsView.removeMonitor()
    }
}

final class ScrollEdgeBounceMonitor: NSView {
    private let bounce = ScrollEdgeBounceController()
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeMonitor()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, let scrollView = self.enclosingScrollView,
                  let window = self.window, event.window === window,
                  let content = window.contentView else { return event }

            let location = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
            let hit = content.hitTest(location)
            guard hit === scrollView || hit?.enclosingScrollView === scrollView else { return event }
            return self.bounce.handle(event, in: scrollView)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        bounce.reset()
    }
}

@MainActor
final class ScrollEdgeBounceController {
    private enum Edge {
        case lower, upper

        func limit(in range: ClosedRange<CGFloat>) -> CGFloat {
            self == .lower ? range.lowerBound : range.upperBound
        }
    }

    private let pullLimit: CGFloat = 28
    private var edge: Edge?
    private var pull: CGFloat = 0

    func reset() {
        edge = nil
        pull = 0
    }

    func handle(_ event: NSEvent, in scrollView: NSScrollView) -> NSEvent? {
        let clip = scrollView.contentView
        guard event.hasPreciseScrollingDeltas, event.scrollingDeltaY != 0,
              !event.phase.contains(.ended), !event.phase.contains(.cancelled),
              !event.momentumPhase.contains(.ended), let document = scrollView.documentView else { return event }

        let insets = scrollView.contentInsets
        let lower = document.frame.minY - (clip.isFlipped ? insets.top : insets.bottom)
        let upper = max(lower, document.frame.maxY - clip.bounds.height + (clip.isFlipped ? insets.bottom : insets.top))
        let range = lower...upper
        let delta = clip.isFlipped ? -event.scrollingDeltaY : event.scrollingDeltaY
        let direction: Edge = delta < 0 ? .lower : .upper
        var position = clip.bounds.minY
        let reversing = edge.map { $0 != direction && distance(from: position, to: $0, in: range) < 0.5 } ?? false

        if reversing && event.momentumPhase.isEmpty, let edge,
           let cancelled = replacement(for: event, verticalDelta: 0, phase: 8) {
            // End the outward stream before its rubber band can absorb the first inward delta.
            scrollView.scrollWheel(with: cancelled)
            position = edge.limit(in: range)
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: position))
            scrollView.reflectScrolledClipView(clip)
            reset()
        } else if event.phase.contains(.began) && range.contains(position) {
            reset()
        }

        let room = distance(from: position, to: direction, in: range)
        let excess = abs(delta) - room
        var allowed = abs(delta)
        if excess > 0 {
            if edge != direction { pull = 0 }
            edge = direction
            let extra = min(pullLimit - pull, excess)
            pull += extra
            allowed = room + extra
        } else {
            reset()
        }

        let restart = reversing && event.momentumPhase.isEmpty
        guard restart || allowed < abs(delta) else { return event }
        let limitedDelta = event.scrollingDeltaY * (allowed / abs(delta))
        guard let limited = replacement(for: event, verticalDelta: limitedDelta, phase: restart ? 1 : nil) else {
            return event
        }
        if allowed > 0 || restart || event.phase.contains(.began) || event.momentumPhase.contains(.began) {
            scrollView.scrollWheel(with: limited)
        }
        return nil
    }

    private func distance(from position: CGFloat, to edge: Edge, in range: ClosedRange<CGFloat>) -> CGFloat {
        max(0, edge == .lower ? position - range.lowerBound : range.upperBound - position)
    }

    private func replacement(for event: NSEvent, verticalDelta: CGFloat, phase: Int64?) -> NSEvent? {
        guard let copy = event.cgEvent?.copy() else { return nil }
        let scale = verticalDelta / event.scrollingDeltaY
        for field in [CGEventField.scrollWheelEventDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventPointDeltaAxis1] {
            copy.setIntegerValueField(field, value: Int64((Double(copy.getIntegerValueField(field)) * scale).rounded(.towardZero)))
        }
        if let phase { copy.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase) }
        return NSEvent(cgEvent: copy)
    }
}
