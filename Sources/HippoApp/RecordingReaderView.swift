import AppKit
import FlowUI
import AVFoundation
import AVKit
import HippoCore
import SwiftUI

/// Player and transcript of an audio or video recording. Belongs to the reader session, so it keeps playing when the
/// reader moves into its own window and the questions of the side panel know the current position.
@MainActor
@Observable
final class RecordingController {
    private(set) var player: AVPlayer?
    private(set) var isPlaying = false
    private(set) var currentTime = 0.0
    private(set) var duration = 0.0
    private(set) var transcript: RecordingTranscript?
    private(set) var segments: [TranscriptSegment] = []
    var playbackRate: Float = 1 {
        didSet { if isPlaying { player?.rate = playbackRate } }
    }

    /// Position and seconds actually listened to since the last call.
    @ObservationIgnored var onProgress: ((Double, Double) -> Void)?
    @ObservationIgnored var onDuration: ((Double) -> Void)?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var loadedPath: String?
    @ObservationIgnored private var listened = 0.0
    @ObservationIgnored private var lastTick: Double?

    func load(_ target: ReaderTarget, db: HippoDatabase, resumeAt: Double?) {
        if loadedPath != target.documentPath { prepare(target, db: db) }
        if let time = target.timestampSeconds { seek(to: time) } else if target.isExplicitPlace, let segment = segments.first(where: { $0.id == target.pageNumber }) {
            seek(to: segment.startSeconds)
        } else if let resumeAt, resumeAt > 1, duration <= 0 || resumeAt < duration - 5 {
            seek(to: resumeAt)
        }
    }

    private func prepare(_ target: ReaderTarget, db: HippoDatabase) {
        unload()
        loadedPath = target.documentPath
        transcript = target.documentID.flatMap { TranscriptStore.load(documentID: $0) }
        if let transcript, !transcript.segments.isEmpty {
            segments = transcript.segments
            duration = transcript.durationSeconds
        } else if let id = target.documentID, let chunks = try? db.listChunks(documentID: id) {
            segments = chunks.enumerated().map { i, chunk in
                TranscriptSegment(id: chunk.pageNumber, startSeconds: Double(i * 60), endSeconds: Double((i + 1) * 60), text: chunk.content)
            }
            duration = Double(segments.count * 60)
        }
        if duration > 0 { onDuration?(duration) }
        let url = URL(fileURLWithPath: target.documentPath)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let player = AVPlayer(url: url)
        self.player = player
        Task { [weak self] in
            guard let length = try? await player.currentItem?.asset.load(.duration), length.seconds.isFinite, length.seconds > 0 else { return }
            guard let self, self.player === player else { return }
            duration = length.seconds
            onDuration?(duration)
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
    }

    private func tick(_ seconds: Double) {
        guard let player, seconds.isFinite else { return }
        let time = max(0, seconds)
        if currentTime != time { currentTime = time }
        let playing = player.timeControlStatus == .playing
        // Jumps are not listening time.
        if playing, let lastTick, time > lastTick, time - lastTick < 2 { listened += time - lastTick }
        lastTick = time
        if isPlaying != playing {
            isPlaying = playing
            if !playing { report() }
        }
        if listened >= 5 { report() }
    }

    private func report() {
        guard loadedPath != nil else { return }
        onProgress?(currentTime, listened)
        listened = 0
    }

    func unload() {
        if let player {
            if currentTime > 0 { report() }
            if let timeObserver { player.removeTimeObserver(timeObserver) }
            player.pause()
        }
        timeObserver = nil
        player = nil
        loadedPath = nil
        isPlaying = false
        currentTime = 0
        duration = 0
        segments = []
        transcript = nil
        lastTick = nil
        listened = 0
    }

    func toggle() {
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
            report()
        } else {
            player.playImmediately(atRate: playbackRate)
            isPlaying = true
        }
    }

    func seek(by delta: Double) { seek(to: currentTime + delta) }

    func seek(to seconds: Double) {
        let time = max(0, duration > 0 ? min(duration, seconds) : seconds)
        currentTime = time
        lastTick = nil
        player?.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        report()
    }

    func segment(at time: Double) -> TranscriptSegment? {
        segments.first { time >= $0.startSeconds && time <= $0.endSeconds + 0.5 } ?? segments.last { time >= $0.startSeconds } ?? segments.first
    }
}

/// Player with synchronized transcript for audio and video recordings.
struct RecordingReaderView: View {
    @Bindable var vm: AppViewModel
    @Bindable var session: ReaderSession
    @State private var searchText = ""
    @State private var copied = false
    @State private var slideSyncEnabled = false
    @State private var syncedSlide: SearchResultItem?
    @State private var isSyncingSlide = false
    @State private var lastSyncedSegmentID: Int?
    @Environment(\.flowTheme) private var theme

    private var recording: RecordingController { session.recording }
    private var segments: [TranscriptSegment] { recording.segments }
    private var isVideo: Bool { DocumentFormats.isVideo(session.target?.documentPath ?? "") }
    private var activeSegmentID: Int? { recording.segment(at: recording.currentTime)?.id }

    private var filteredSegments: [TranscriptSegment] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return segments }
        return segments.filter { $0.text.localizedCaseInsensitiveContains(q) || $0.timeRangeLabel.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                playerPanel
                Divider().opacity(0.35)
                transcriptTools
                transcriptList
            }
            .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
            if slideSyncEnabled {
                Divider().opacity(0.35)
                audioSlideSyncPane
                    .frame(minWidth: 260, idealWidth: 380, maxWidth: 460, maxHeight: .infinity)
            }
        }
        .onChange(of: activeSegmentID) { _, _ in
            if slideSyncEnabled { syncSlideForActiveSegment(force: false) }
        }
    }

    private var transcriptTools: some View {
        HStack(spacing: 8) {
            FlowSearchField(text: $searchText, prompt: "Im Transkript suchen")
            Spacer(minLength: 0)
            Button {
                withAnimation(Theme.quick) { slideSyncEnabled.toggle() }
                if slideSyncEnabled { syncSlideForActiveSegment(force: true) }
            } label: {
                Label("Folien-Sync", systemImage: slideSyncEnabled ? "rectangle.split.2x1.fill" : "rectangle.split.2x1")
            }
            .buttonStyle(.flowCompact)
            .help("Passende PDF-Folie zum aktuellen Transkript-Abschnitt nebeneinander anzeigen")
            Button {
                NSPasteboard.copy(recording.transcript?.markdown ?? segments.map { "[\($0.timeRangeLabel)]\n\($0.text)" }.joined(separator: "\n\n"))
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
            } label: {
                Label(copied ? "Kopiert" : "Transkript kopieren", systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.flowCompact)
        }
        .padding(.horizontal, 22)
        .padding(.top, 10)
    }

    private var audioSlideSyncPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("Folien-Sync", systemImage: "doc.richtext")
                    .flowFont(.headline)
                Spacer()
                if isSyncingSlide {
                    ProgressView().controlSize(.small)
                }
                Button { syncSlideForActiveSegment(force: true) } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.flowQuiet)
                .help("Passende Folie erneut suchen")
                Button { slideSyncEnabled = false } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.flowQuiet)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)

            Divider().opacity(0.35)

            if let slide = syncedSlide {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(HippoTextSanitizer.displayTitle(slide.documentTitle))
                                    .flowFont(.callout, weight: .semibold)
                                    .lineLimit(2)
                                Text(verbatim: "\(HippoFormat.page(slide.pageNumber)) · \(slide.breadcrumb)")
                                    .flowFont(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button {
                                vm.openReader(result: slide)
                            } label: {
                                Label("Öffnen", systemImage: "text.viewfinder")
                            }
                            .buttonStyle(.flowCompact)
                        }
                        AssetImage(
                            path: slide.fullPageImagePath,
                            maxHeight: 420,
                            cornerRadius: 10,
                            documentPath: slide.documentPath,
                            pageNumber: slide.pageNumber
                        )
                        .frame(maxWidth: .infinity)
                        Text(HippoTextSanitizer.cleanText(slide.matchedContent))
                            .flowFont(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(14)
                }
            } else {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "doc.viewfinder")
                        .font(.system(size: 26))
                        .foregroundStyle(.tertiary)
                    Text(flow: isSyncingSlide ? "Passende Folie wird gesucht …" : "Keine passende Folie gefunden")
                        .flowFont(.callout, weight: .medium)
                        .foregroundStyle(.secondary)
                    Text(flow: "Spiele die Aufnahme ab oder klicke auf ein Transkript-Segment, um automatisch die passende PDF-Folie einzublenden.")
                        .flowFont(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            }
        }
        .background(Color.primary.opacity(0.02))
    }

    private func syncSlideForActiveSegment(force: Bool) {
        guard let segID = activeSegmentID,
              let seg = segments.first(where: { $0.id == segID }) else { return }
        if !force && lastSyncedSegmentID == segID { return }
        lastSyncedSegmentID = segID
        let excerpt = seg.text
        let docID = session.documentID ?? ""
        isSyncingSlide = true
        Task {
            let match = await vm.findMatchingSlide(forTranscriptExcerpt: excerpt, excludingDocumentID: docID)
            isSyncingSlide = false
            if let match { syncedSlide = match }
        }
    }

    // MARK: - Player panel

    private var playerPanel: some View {
        VStack(spacing: 12) {
            if isVideo, let player = recording.player {
                AVPlayerHostView(player: player)
                    .frame(maxWidth: .infinity)
                    .frame(height: 260)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    titleBlock.frame(minWidth: 190, maxWidth: .infinity, alignment: .leading)
                    transport
                    speedControl
                }
                VStack(spacing: 12) {
                    titleBlock.frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 14) {
                        transport
                        Spacer(minLength: 0)
                        speedControl
                    }
                }
            }

            HStack(spacing: 10) {
                Text(verbatim: TranscriptFormatting.timestamp(recording.currentTime))
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .trailing)
                Slider(
                    value: Binding(
                        get: { min(recording.currentTime, max(recording.duration, 1)) },
                        set: { recording.seek(to: $0) }
                    ),
                    in: 0...max(recording.duration, 1)
                )
                .tint(Theme.accent)
                Text(verbatim: TranscriptFormatting.timestamp(recording.duration))
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .leading)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
    }

    private var titleBlock: some View {
        HStack(spacing: 14) {
            if !isVideo { IconTile(systemName: "waveform", tint: Theme.accent, size: 36) }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: session.target?.title ?? "").flowFont(.headline).lineLimit(1).truncationMode(.middle)
                Text(verbatim: subtitleText).flowFont(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private var transport: some View {
        HStack(spacing: 8) {
            Button { recording.seek(by: -10) } label: { Image(systemName: "gobackward.10") }
                .glassButton()
                .help("10 Sekunden zurück")
            Button { recording.toggle() } label: { Image(systemName: recording.isPlaying ? "pause.fill" : "play.fill").frame(width: 24) }
                .glassButton(prominent: true)
                .keyboardShortcut(.space, modifiers: [])
                .help(recording.isPlaying ? "Pause" : "Abspielen")
            Button { recording.seek(by: 10) } label: { Image(systemName: "goforward.10") }
                .glassButton()
                .help("10 Sekunden vor")
        }
        .fixedSize()
    }

    private var speedControl: some View {
        FlowSegmented(
            selection: Binding(get: { recording.playbackRate }, set: { recording.playbackRate = $0 }),
            options: [FlowOption(Float(1), "1×"), FlowOption(Float(1.25), "1,25×"), FlowOption(Float(1.5), "1,5×"), FlowOption(Float(2), "2×")],
            compact: true, width: nil
        )
        .fixedSize()
    }

    private var subtitleText: String {
        var parts: [String] = []
        if recording.duration > 0 { parts.append(TranscriptFormatting.timestamp(recording.duration)) }
        if !segments.isEmpty { parts.append("\(segments.count) \("Abschnitte".flowLocalized)") }
        if let engine = recording.transcript?.engineUsed, !engine.isEmpty { parts.append(engine) }
        return parts.joined(separator: " · ")
    }

    // MARK: - Synchronized transcript

    private var transcriptList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if filteredSegments.isEmpty {
                        ContentUnavailableView(
                            "Kein Transkript gefunden",
                            systemImage: "waveform.slash",
                            description: Text("Für diese Aufnahme liegen keine passenden Transkript-Abschnitte vor.")
                        )
                        .padding(.top, 40)
                    } else {
                        ForEach(filteredSegments) { seg in
                            let isActive = seg.id == activeSegmentID
                            Button {
                                recording.seek(to: seg.startSeconds)
                                if !recording.isPlaying { recording.toggle() }
                            } label: {
                                HStack(alignment: .top, spacing: 14) {
                                    Text(verbatim: seg.timeRangeLabel)
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(isActive ? .white : Theme.accentText)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(isActive ? Theme.accent : Theme.accent.opacity(0.12), in: Capsule())
                                        .frame(width: 112, alignment: .leading)
                                    Text(verbatim: seg.text)
                                        .font(.system(size: 13.5))
                                        .lineSpacing(3.5)
                                        .foregroundStyle(.primary)
                                        .multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .textSelection(.enabled)
                                }
                                .padding(12)
                                .contentCard(cornerRadius: 12, highlighted: isActive)
                            }
                            .buttonStyle(.plain)
                            .id(seg.id)
                        }
                    }
                }
                .frame(maxWidth: 860)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
            }
            .onChange(of: activeSegmentID) { _, id in
                guard let id, recording.isPlaying else { return }
                withAnimation(Theme.quick) { proxy.scrollTo(id, anchor: .center) }
            }
            .onChange(of: session.target?.token, initial: true) { _, _ in
                guard let id = activeSegmentID else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    withAnimation(Theme.quick) { proxy.scrollTo(id, anchor: .top) }
                }
            }
        }
    }
}

private struct AVPlayerHostView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.player = player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player { nsView.player = player }
    }
}
