import AppKit
import HippoCore
import QuartzCore

/// Developer-only measurements for `DebugAutomation` (active only with `HIPPO_DEBUG_DIR`):
/// a synthetic conversation, a simulated token stream, and frame pacing while a page scrolls.
@MainActor
enum DebugChatBenchmark {
    /// Conversation with headings, lists, tables, code and `[n]` references. Uses the current hits as sources.
    static func loadConversation(rounds: Int, vm: AppViewModel) {
        vm.settings.enableAISynthesis = true
        if vm.lastSubmittedQuery.isEmpty { vm.lastSubmittedQuery = "Präeklampsie und HELLP-Syndrom" }
        if vm.conversationSources.isEmpty { vm.conversationSources = Array(vm.searchResults.prefix(6)) }
        func state(_ round: Int) -> AISynthesisStreamState {
            var st = AISynthesisStreamState()
            st.answerText = answer(round: round)
            st.modelUsed = "Demo"
            st.latencyMs = 1800
            return st
        }
        let questions = ["Präeklampsie und HELLP-Syndrom", "Welche Laborwerte sind entscheidend?", "Wie sieht die Akuttherapie aus?",
                         "Und bei früher Schwangerschaftswoche?", "Welche Differenzialdiagnosen gibt es?", "Fasse alles für die Prüfung zusammen"]
        vm.previousTurns = (0..<max(0, rounds - 1)).map {
            ConversationTurn(question: questions[$0 % questions.count], state: state($0), addedSources: $0 == 0 ? nil : 1, strategyNote: "eigene Suche")
        }
        vm.currentQuestion = questions[(rounds - 1) % questions.count]
        vm.currentStrategyNote = rounds > 1 ? "eigene Suche" : nil
        vm.currentAddedSources = rounds > 1 ? 2 : nil
        vm.synthesisState = state(rounds)
    }

    static func answer(round: Int) -> String {
        """
        ## Überblick (Runde \(round + 1))
        Die **Präeklampsie** ist eine Multisystemerkrankung ab der 20. Schwangerschaftswoche: Hypertonie ≥ 140/90 mmHg plus \
        Proteinurie oder Organbeteiligung [1]. Das **HELLP-Syndrom** ist die schwere Verlaufsform mit Hämolyse, erhöhten \
        Leberwerten und Thrombozytopenie [2, 3].

        ### Leitsymptome
        - Rechtsseitiger **Oberbauchschmerz** und Übelkeit [2]
        - Kopfschmerzen, Augenflimmern, Hyperreflexie als Vorboten der *Eklampsie* [4]
          - Krampfanfall: Magnesiumsulfat 4–6 g i. v. über 15–20 min [1]
        - Rasche Gewichtszunahme durch Ödeme

        | Parameter | Präeklampsie | HELLP | Beleg |
        |---|---|---|---|
        | Thrombozyten | meist normal | < 100 000/µl | [2] |
        | LDH | normal bis leicht erhöht | > 600 U/l | [3] |
        | Haptoglobin | normal | erniedrigt | [3] |
        | GOT / GPT | selten erhöht | > 2-fach erhöht | [1, 2] |

        ### Vorgehen
        1. Stationäre Aufnahme und engmaschige Kontrolle von Blutdruck und Labor [1]
        2. Antihypertensive Therapie ab ≥ 160/110 mmHg: Nifedipin oder Urapidil [4]
        3. Entbindung als einzige kausale Therapie; vor 34+0 SSW Lungenreife mit 2 × 12 mg Betamethason [1]

        ```
        Magnesiumsulfat: Bolus 4 g i. v. -> Erhaltung 1 g/h -> Kontrolle: Patellarsehnenreflex, Atemfrequenz > 12/min, Diurese > 25 ml/h
        ```

        > Merke: Ein normaler Blutdruck schließt ein HELLP-Syndrom nicht aus [2].
        """
    }

    // MARK: Streaming

    /// Writes one more answer word by word (~100 tokens per second), as a fast local model does.
    static func streamAnswer(vm: AppViewModel, finished: @escaping @MainActor () -> Void = {}) {
        let words = answer(round: 6).split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        Task { @MainActor in
            var text = ""
            for (i, word) in words.enumerated() {
                text += (i == 0 ? "" : " ") + word
                var st = AISynthesisStreamState()
                st.isGenerating = i < words.count - 1
                st.answerText = text
                st.modelUsed = "Demo"
                vm.debugApplyStreamedState(st)
                try? await Task.sleep(for: .milliseconds(10))
            }
            finished()
        }
    }

    // MARK: Scrolling

    /// Moves the main window so that the pointer rests on its content: AppKit then updates the cursor while content
    /// passes below it, as in everyday use. The pointer itself is never moved.
    static func placeWindowUnderPointer() {
        guard let scroll = DebugAutomation.largestScrollView(), let window = scroll.window else { return }
        let center = window.convertPoint(toScreen: scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil))
        let mouse = NSEvent.mouseLocation
        window.setFrameOrigin(NSPoint(x: window.frame.minX + mouse.x - center.x, y: window.frame.minY + mouse.y - center.y))
        window.makeKeyAndOrderFront(nil)
    }

    private static var running: ScrollRun?

    /// Scrolls the largest scroll view of the front window up and down for `seconds` and writes frame statistics as JSON.
    /// `asGesture: false` leaves out the notifications of a trackpad gesture (what plain programmatic scrolling costs).
    static func measureScrolling(seconds: Double, output: String, asGesture: Bool = true) {
        guard let scroll = DebugAutomation.largestScrollView(), scroll.window != nil else { return }
        if asGesture { NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll) }
        running = ScrollRun(scroll: scroll, seconds: seconds) { result in
            if asGesture { NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll) }
            if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: output))
            }
            running = nil
        }
        running?.start()
    }

    @MainActor
    private final class ScrollRun: NSObject {
        let scroll: NSScrollView
        let seconds: Double
        let completion: ([String: Any]) -> Void
        private var link: CADisplayLink?
        private var observer: CFRunLoopObserver?
        private var timestamps: [Double] = []
        private var busyStart: Double?
        private var busy = 0.0
        private var longestBusy = 0.0
        private var direction: CGFloat = 1
        private var refreshPeriod = 1.0 / 120

        init(scroll: NSScrollView, seconds: Double, completion: @escaping ([String: Any]) -> Void) {
            self.scroll = scroll
            self.seconds = seconds
            self.completion = completion
        }

        func start() {
            // Main-thread work = time between waking up and going back to sleep.
            let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
            observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, 0) { [weak self] _, activity in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let now = CACurrentMediaTime()
                    if activity == .afterWaiting {
                        self.busyStart = now
                    } else if let start = self.busyStart {
                        self.busy += now - start
                        self.longestBusy = max(self.longestBusy, now - start)
                        self.busyStart = nil
                    }
                }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            let link = scroll.displayLink(target: self, selector: #selector(step(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        @objc private func step(_ link: CADisplayLink) {
            refreshPeriod = link.duration
            timestamps.append(link.timestamp)
            guard let document = scroll.documentView, timestamps[timestamps.count - 1] - timestamps[0] < seconds else { return finish() }
            let maxY = max(0, document.frame.height - scroll.contentView.bounds.height)
            var y = scroll.contentView.bounds.minY + direction * 22
            if y >= maxY { y = maxY; direction = -1 }
            if y <= 0 { y = 0; direction = 1 }
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
        }

        private static func pointerIsOver(_ scroll: NSScrollView) -> Bool {
            guard let window = scroll.window else { return false }
            let point = scroll.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
            return scroll.bounds.contains(point)
        }

        private func finish() {
            link?.invalidate()
            if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
            let intervals = zip(timestamps.dropFirst(), timestamps).map { ($0 - $1) * 1000 }.sorted()
            guard !intervals.isEmpty, let first = timestamps.first, let last = timestamps.last else { return completion([:]) }
            let period = refreshPeriod * 1000
            completion([
                "seconds": last - first,
                "frames": intervals.count,
                "fps": Double(intervals.count) / (last - first),
                "refreshPeriodMs": period,
                "frameIntervalP50Ms": intervals[intervals.count / 2],
                "frameIntervalP95Ms": intervals[Int(Double(intervals.count - 1) * 0.95)],
                "frameIntervalMaxMs": intervals[intervals.count - 1],
                "hitches": intervals.filter { $0 > period * 1.6 }.count,
                "mainThreadMsPerFrame": busy * 1000 / Double(intervals.count),
                "mainThreadLoad": busy / (last - first),
                "longestMainThreadBlockMs": longestBusy * 1000,
                "documentHeight": Double(scroll.documentView?.frame.height ?? 0),
                "pointerOverContent": Self.pointerIsOver(scroll),
            ])
        }
    }
}
