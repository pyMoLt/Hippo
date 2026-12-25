import AppKit

/// Leaves the pointer alone while a page scrolls.
///
/// Selectable text, links and buttons each bring their own pointer. When they pass below a resting pointer, AppKit sets
/// the pointer anew in every frame; with a customised pointer (System Settings → Accessibility → Display) that alone
/// takes several milliseconds of a 8.3 ms frame. The pointer is updated once when the scrolling ends.
@MainActor
enum FlowScrollCursorPause {
  private static var observers: [NSObjectProtocol] = []
  private static var paused: [ObjectIdentifier: Entry] = [:]

  private struct Entry {
    weak var window: NSWindow?
    /// Trackpad gestures end with a notification, single mouse wheel events with a short pause.
    var gestureIsRunning: Bool
    var resume: DispatchWorkItem?
  }

  static func install() {
    guard observers.isEmpty else { return }
    let center = NotificationCenter.default
    observers = [
      center.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: nil, queue: .main) { note in
        nonisolated(unsafe) let scroll = note.object as? NSScrollView
        MainActor.assumeIsolated { if let window = scroll?.window { pause(window, gesture: true) } }
      },
      center.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: nil, queue: .main) { note in
        nonisolated(unsafe) let scroll = note.object as? NSScrollView
        MainActor.assumeIsolated { if let window = scroll?.window { resume(window) } }
      },
    ]
  }

  /// A mouse wheel sends no start or end: every event keeps the pause alive for a moment.
  static func wheelMoved(in window: NSWindow) {
    pause(window, gesture: false)
    let key = ObjectIdentifier(window)
    guard paused[key]?.gestureIsRunning == false else { return }
    paused[key]?.resume?.cancel()
    let work = DispatchWorkItem { [weak window] in
      MainActor.assumeIsolated { if let window { resume(window) } }
    }
    paused[key]?.resume = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
  }

  static func isPaused(_ window: NSWindow) -> Bool { paused[ObjectIdentifier(window)] != nil }

  private static func pause(_ window: NSWindow, gesture: Bool) {
    let key = ObjectIdentifier(window)
    if paused[key] == nil {
      window.disableCursorRects()
      paused[key] = Entry(window: window, gestureIsRunning: gesture)
    } else if gesture {
      paused[key]?.gestureIsRunning = true
      paused[key]?.resume?.cancel()
    }
  }

  private static func resume(_ window: NSWindow) {
    guard let entry = paused.removeValue(forKey: ObjectIdentifier(window)) else { return }
    entry.resume?.cancel()
    window.enableCursorRects()
    window.resetCursorRects()
  }
}
