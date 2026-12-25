import AppKit

/// Hands scroll gestures over from an inner scroll area to the page around it.
///
/// An inner area (code block, reasoning, table) normally swallows a scroll gesture even when it cannot move any further
/// in that direction, so the page seems to be stuck under the pointer. The decision is made once per gesture, when it
/// starts: momentum is never redirected half-way, and an area that can still move keeps its gesture until the end.
@MainActor
public enum FlowScrollChaining {
  private static var monitor: Any?
  /// Scroll view that receives the running gesture instead of the innermost one.
  private static weak var redirectTarget: NSScrollView?
  /// The gesture has started, but its direction is not known yet.
  private static var isUndecided = false
  private static var lastWheelEvent: TimeInterval = 0

  /// Installs the monitor once for the whole app.
  public static func install() {
    guard monitor == nil else { return }
    FlowScrollCursorPause.install()
    monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
      nonisolated(unsafe) let event = event
      let wasRedirected = MainActor.assumeIsolated { redirect(event) }
      return wasRedirected ? nil : event
    }
  }

  /// Sends the event to an outer scroll view when the inner one cannot use the gesture.
  private static func redirect(_ event: NSEvent) -> Bool {
    if event.phase.isEmpty, event.momentumPhase.isEmpty, let window = event.window { FlowScrollCursorPause.wheelMoved(in: window) }
    if startsGesture(event) {
      redirectTarget = nil
      isUndecided = true
    }
    if isUndecided, event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 {
      isUndecided = false
      if let inner = innermostScrollView(for: event), inner.enclosingScrollView != nil,
         let target = receiver(startingAt: inner, deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY), target !== inner {
        redirectTarget = target
      }
    }
    guard let target = redirectTarget, target.window === event.window else { return false }
    target.scrollWheel(with: event)
    return true
  }

  /// Trackpads mark the start of a gesture. A mouse wheel sends single events: a pause starts a new gesture.
  private static func startsGesture(_ event: NSEvent) -> Bool {
    if event.phase.contains(.mayBegin) { return false }
    if event.phase.contains(.began) { return true }
    guard event.phase.isEmpty, event.momentumPhase.isEmpty else { return false }
    defer { lastWheelEvent = event.timestamp }
    return event.timestamp - lastWheelEvent > 0.12
  }

  private static func innermostScrollView(for event: NSEvent) -> NSScrollView? {
    guard let root = event.window?.contentView else { return nil }
    let point = root.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
    var view = root.hitTest(point)
    while let current = view {
      if let scroll = current as? NSScrollView { return scroll }
      view = current.superview
    }
    return nil
  }

  /// First scroll view from the inside out that can move in the direction of the gesture; nil when none can.
  static func receiver(startingAt inner: NSScrollView, deltaX: CGFloat, deltaY: CGFloat) -> NSScrollView? {
    var candidate: NSScrollView? = inner
    while let scroll = candidate {
      if canScroll(scroll, deltaX: deltaX, deltaY: deltaY) { return scroll }
      candidate = scroll.enclosingScrollView
    }
    return nil
  }

  /// Whether the scroll view can still move in the main direction of the gesture.
  public static func canScroll(_ scroll: NSScrollView, deltaX: CGFloat, deltaY: CGFloat) -> Bool {
    guard let document = scroll.documentView else { return false }
    let visible = scroll.contentView.bounds
    if abs(deltaX) > abs(deltaY) {
      return canMove(offset: visible.minX, visible: visible.width, content: document.frame.minX...document.frame.maxX,
                     delta: deltaX, flipped: true)
    }
    return canMove(offset: visible.minY, visible: visible.height, content: document.frame.minY...document.frame.maxY,
                   delta: deltaY, flipped: scroll.contentView.isFlipped)
  }

  /// One axis. A positive delta moves towards the beginning (top or left); in a view that is not flipped the beginning
  /// of the vertical axis has the largest coordinate.
  nonisolated static func canMove(offset: CGFloat, visible: CGFloat, content: ClosedRange<CGFloat>, delta: CGFloat, flipped: Bool) -> Bool {
    let slack: CGFloat = 0.5
    guard delta != 0, content.upperBound - content.lowerBound > visible + slack else { return false }
    let towardsLowerBound = (delta > 0) == flipped
    return towardsLowerBound
      ? offset > content.lowerBound + slack
      : offset + visible < content.upperBound - slack
  }
}
