import AppKit
import FlowUI
import HippoCore
import SwiftUI

// MARK: - Settings pages

/// Settings pages in the main window, grouped by topic in the settings sidebar.
public enum SettingsPage: String, CaseIterable, Identifiable, Hashable, Sendable {
    case models, answers, search
    case indexing, energy
    case general, appearance, agents, lab

    public var id: String { rawValue }

    var title: String {
        switch self {
        case .models: return "Modelle"
        case .answers: return "KI-Antworten"
        case .search: return "Suche"
        case .indexing: return "Indizierung"
        case .energy: return "Energie & Leistung"
        case .general: return "Allgemein"
        case .appearance: return "Erscheinungsbild"
        case .agents: return "Agenten (CLI & MCP)"
        case .lab: return "Labor"
        }
    }

    var subtitle: String {
        switch self {
        case .models: return "Embedding, Nachsortierung, Antworten und Transkription – alles auf diesem Mac"
        case .answers: return "KI-Server, Profile, Antwortstil und System-Prompt"
        case .search: return "Treffer, Nachsortierung und Gewichtung der Suche"
        case .indexing: return "Abschnitte, Abbildungen, Ordner und Neuindizierung"
        case .energy: return "Tempo, Akku und Speicher je Modus"
        case .general: return "Sprache, Schnellsuche, Menüleiste, Dock und Speicherort"
        case .appearance: return "Hell oder dunkel, Textgröße, Akzentfarbe, Glas, Bewegung und Nachfragen"
        case .agents: return "Zugriff für Coding-Agenten über CLI und MCP"
        case .lab: return "Engines auf diesem Mac messen und vergleichen"
        }
    }

    var symbol: String {
        switch self {
        case .models: return "cpu"
        case .answers: return "sparkles"
        case .search: return "magnifyingglass"
        case .indexing: return "doc.viewfinder"
        case .energy: return "bolt.badge.clock"
        case .general: return "gearshape"
        case .appearance: return "paintpalette"
        case .agents: return "terminal"
        case .lab: return "flask"
        }
    }

    /// Small category line above the page title.
    var group: String {
        switch self {
        case .models, .answers, .search: return "KI & Suche"
        case .indexing, .energy: return "Bibliothek"
        case .general, .appearance, .agents, .lab: return "App"
        }
    }

    /// Extra words the settings search matches.
    var keywords: String {
        switch self {
        case .models: return "embedding reranker nachsortierung transkription whisper parakeet cohere clipstral nemotron gemma jina katalog download hugging face matryoshka vektordimension vorlesen stimme podcast sprachausgabe"
        case .answers: return "llm omlx lm studio ollama openai server profil modellprofile vorlagen prompt temperatur denken reasoning länge token server-standard aufgaben erstellen parameter apple intelligence chat_template_kwargs api key schlüssel privat cloud quellenliste belege"
        case .search: return "treffer kontext gewichtung bm25 vektor relevanz abbildungen bilder teilwort rag store hybrid graph baum tree vernetzt tiefenrecherche nachsortierung reranker inhalt"
        case .indexing: return "chunk abschnitt überlappung vision abbildung ordner überwachen intervall duplikate neu indizieren dpi import office powerpoint word excel aufnahme anreicherung abschnittskontext libreoffice"
        case .energy: return "akku netzteil desktop hardware apple silicon profil turbo ausgewogen minimal max leerlauf entladen ram speicher watt wattgrenze limit omlx dauerlast worker strom batterie energiesparen leistung neural engine core ml tempo temperatur"
        case .general: return "sprache dock menüleiste speicherort ordner schnellsuche kurzbefehl hotkey dienste shortcuts url verlauf archiv papierkorb löschen aufräumen prüfung lernen artefakte autostart anmeldeobjekt sicherung"
        case .appearance: return "dunkel hell farbe akzent glas textgröße bewegung schrift theme design animation vorschau transparenz"
        case .agents: return "cli mcp socket cursor claude agent terminal codex schnittstelle"
        case .lab: return "benchmark engine test llama mlx core ml geschwindigkeit"
        }
    }

    static let groups: [(String, [SettingsPage])] = [
        ("KI & Suche", [.models, .answers, .search]),
        ("Bibliothek", [.indexing, .energy]),
        ("App", [.general, .appearance, .agents, .lab]),
    ]
}

// MARK: - Main window

/// Main window in the Flow design: colour field over the whole window, a floating glass sidebar with a gliding
/// selection pill, pages on the field. Settings live in the same window (the sidebar switches to their list).
struct MainWorkspaceView: View {
    @Bindable var vm: AppViewModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.flowTheme) private var theme
    @AppStorage("hippoSidebarWidth") private var sidebarWidth: Double = 268

    private var variant: Int {
        if let page = vm.settingsPage { return 3 + (SettingsPage.allCases.firstIndex(of: page) ?? 0) }
        return WorkspaceTab.allCases.firstIndex(of: vm.activeTab) ?? 0
    }

    private var effectiveSidebarWidth: CGFloat {
        let clamped = max(210, min(440, sidebarWidth))
        return CGFloat(clamped) * max(1, theme.textScale * 0.95)
    }

    var body: some View {
        ZStack {
            FlowBackdrop(variant: variant)
            HStack(spacing: 0) {
                if vm.sidebarVisible {
                    HippoSidebar(vm: vm, width: effectiveSidebarWidth)
                        .padding(.leading, 10)
                        .padding(.vertical, 10)
                        .padding(.trailing, 2)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                    SidebarResizeHandle(
                        width: $sidebarWidth,
                        isVisible: $vm.sidebarVisible,
                        minWidth: 210,
                        maxWidth: 440,
                        collapseThreshold: 140,
                        defaultWidth: 268
                    )
                }
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .animation(theme.animation(.smooth(duration: 0.24)), value: vm.sidebarVisible)
        }
        .overlay(alignment: .leading) {
            if !vm.sidebarVisible {
                SidebarEdgePullZone(
                    width: $sidebarWidth,
                    isVisible: $vm.sidebarVisible,
                    minWidth: 210,
                    maxWidth: 440,
                    defaultWidth: 268
                )
            }
        }
        .overlay(alignment: .topLeading) {
            if !vm.sidebarVisible {
                Button {
                    withAnimation(theme.animation(.smooth(duration: 0.24))) {
                        vm.sidebarVisible = true
                    }
                } label: {
                    Image(systemName: "sidebar.left")
                        .flowFont(size: 13, weight: .medium)
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .flowSurface(Circle(), interactive: true)
                }
                .buttonStyle(.plain)
                // Beside the window buttons, where no page has content of its own.
                .padding(.leading, 76)
                .padding(.top, 2)
                .help("Seitenleiste einblenden (⌥⌘S)")
                .accessibilityLabel("Seitenleiste einblenden")
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .ignoresSafeArea(.container, edges: .top)
            }
        }
        // At the bottom: at the top it would cover the search field.
        .overlay(alignment: .bottom) { errorBanner }
        .overlay(alignment: .bottom) { toast }
        .frame(minWidth: 900, minHeight: 600)
        .flowThemed(vm.settings.appearance)
        .onAppear {
            vm.openWindowAction = openWindow
            vm.startSystemIntegrations()
            HippoAppDelegate.drainPendingURLs(into: vm)
        }
        // The sheet does not inherit the theme set above: without it, it shows the default accent colour.
        .sheet(isPresented: $vm.showSetupAssistant, onDismiss: {
            if !vm.settings.hasCompletedOnboarding {
                vm.completeOnboarding()
            }
        }) {
            SetupAssistantView(vm: vm).flowThemed(vm.settings.appearance)
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let page = vm.settingsPage {
            SettingsPageHost(vm: vm, page: page)
                .id(page)
        } else {
            switch vm.activeTab {
            case .ask: AskView(vm: vm)
            case .reader: ReaderWorkspaceView(vm: vm, session: vm.mainReader).id(vm.mainReader.id)
            case .create: CreateView(vm: vm)
            case .library: LibraryView(vm: vm)
            case .agents: AgentsView(vm: vm)
            }
        }
    }

    /// Above the floating bar of the reader, which has its buttons at the bottom.
    private var noticeInset: CGFloat { vm.settingsPage == nil && vm.activeTab == .reader && vm.mainReader.target != nil ? 76 : 20 }

    @ViewBuilder
    private var errorBanner: some View {
        if let err = vm.errorBanner {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(FlowTheme.cautionText)
                Text(err).flowFont(.callout).lineLimit(3)
                Spacer()
                Button { withAnimation { vm.errorBanner = nil } } label: { Image(systemName: "xmark") }
                    .buttonStyle(.flowQuiet)
                    .accessibilityLabel("Hinweis schließen")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .flowPill()
            .frame(maxWidth: 720)
            .padding(.horizontal, 24)
            .padding(.bottom, noticeInset + (vm.toast == nil ? 0 : 48))
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private var toast: some View {
        if let text = vm.toast {
            Label(text, systemImage: "checkmark.circle.fill")
                .flowFont(.callout, weight: .medium)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .flowSurface(Capsule())
                .padding(.bottom, noticeInset)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

// MARK: - Sidebar

/// Floating glass sidebar. Workspace mode: brand, navigation, the collection tree (search scope) and a footer with
/// agent access and settings. Settings mode: back link, settings search and the grouped pages.
struct HippoSidebar: View {
    @Bindable var vm: AppViewModel
    var width: CGFloat? = nil
    @Namespace private var namespace
    @Environment(\.flowTheme) private var theme
    @State private var settingsQuery = ""

    static func width(for scale: CGFloat) -> CGFloat { 268 * max(1, scale * 0.95) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The panel starts below the window's traffic lights: only a small top inset.
            Color.clear.frame(height: 10)
            // Switch instantly between the two modes (no cross-fade of two different layouts).
            if vm.settingsPage == nil {
                workspace.transition(.identity)
            } else {
                settings.transition(.identity)
            }
        }
        .frame(width: width ?? Self.width(for: theme.textScale))
        .frame(maxHeight: .infinity, alignment: .top)
        .animation(theme.animation(), value: vm.activeTab)
        .animation(theme.animation(), value: vm.settingsPage)
        .flowSurface(RoundedRectangle(cornerRadius: FlowMetrics.sidebarRadius, style: .continuous))
    }

    // MARK: Workspace

    private var workspace: some View {
        VStack(alignment: .leading, spacing: 0) {
            brand
                .padding(.horizontal, 14)
                .padding(.bottom, 6)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(WorkspaceTab.allCases) { tab in
                    row(title: tab.title, symbol: tab.icon, selected: vm.activeTab == tab) {
                        vm.activeTab = tab
                    }
                }
            }
            .padding(.horizontal, 8)

            sectionTitle("Sammlungen")
                .padding(.horizontal, 8)
            LibrarySidebar(vm: vm)
                .frame(maxHeight: .infinity)

            Divider().opacity(0.4).padding(.horizontal, 12)
            footer
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
        }
    }

    private var brand: some View {
        HStack(spacing: 8) {
            HippoPrismSymbol(size: 24)
            Text("Hippo")
                .flowFont(.title3, weight: .semibold)
            Spacer(minLength: 0)
            sidebarToggleButton
        }
        .frame(minHeight: 26)
    }

    private var sidebarToggleButton: some View {
        Button {
            withAnimation(theme.animation(.smooth(duration: 0.24))) {
                vm.sidebarVisible = false
            }
        } label: {
            Image(systemName: "sidebar.left")
                .flowFont(size: 13, weight: .medium)
                .foregroundStyle(.primary.opacity(0.65))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Seitenleiste ausblenden (⌥⌘S)")
        .accessibilityLabel("Seitenleiste ausblenden")
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                vm.setAgentAccess(!vm.settings.agentAccessEnabled)
                vm.showToast(vm.settings.agentAccessEnabled ? "Agenten-Zugriff aktiviert" : "Agenten-Zugriff gesperrt")
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(vm.isDaemonActive ? Theme.success : Color.secondary.opacity(0.5))
                        .frame(width: 7, height: 7)
                    Text(vm.isDaemonActive ? "Agenten an" : "Agenten aus")
                        .flowFont(.caption, weight: .medium)
                }
            }
            .buttonStyle(.flowCompact)
            .help("CLI- & MCP-Zugriff für KI-Agenten ein- oder ausschalten (\(HippoPaths.socketPath))")
            Spacer(minLength: 0)
            Button {
                vm.openSettings(.general)
            } label: {
                Label("Einstellungen", systemImage: "gearshape")
                    .flowFont(.caption, weight: .medium)
            }
            .buttonStyle(.flowCompact)
            .help("Einstellungen (⌘,)")
        }
    }

    // MARK: Settings

    private var filteredGroups: [(String, [SettingsPage])] {
        let q = settingsQuery.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return SettingsPage.groups }
        return SettingsPage.groups.compactMap { group, pages in
            // German and the interface language: both the visible texts and the extra words.
            let hits = pages.filter { page in
                [page.title, page.subtitle, page.keywords].flatMap { [$0, $0.flowLocalized] }.joined(separator: " ").lowercased().contains(q)
            }
            return hits.isEmpty ? nil : (group, hits)
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button {
                    vm.settingsPage = nil
                } label: {
                    Label("Zurück zu Hippo", systemImage: "chevron.left")
                        .flowFont(.callout, weight: .medium)
                        .foregroundStyle(theme.accentText)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.escape, modifiers: [])
                Spacer(minLength: 0)
                sidebarToggleButton
            }
            .padding(.leading, 16)
            .padding(.trailing, 10)
            .padding(.bottom, 8)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Einstellungen durchsuchen".flowLocalized, text: $settingsQuery)
                    .textFieldStyle(.plain)
            }
            .flowFont(.callout)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.06), in: Capsule())
            .padding(.horizontal, 10)
            .padding(.bottom, 4)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(filteredGroups, id: \.0) { group, pages in
                        sectionTitle(group)
                        ForEach(pages) { page in
                            row(title: page.title, symbol: page.symbol, selected: vm.settingsPage == page) {
                                vm.settingsPage = page
                            }
                        }
                    }
                    if filteredGroups.isEmpty {
                        Text("Keine passende Einstellung")
                            .flowFont(.callout)
                            .foregroundStyle(.secondary)
                            .padding(12)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.never)
        }
    }

    // MARK: Shared rows

    private func sectionTitle(_ title: String) -> some View {
        Text(flow: title)
            .flowFont(size: 11, weight: .semibold)
            .foregroundStyle(.tertiary)
            .padding(.leading, 12)
            .padding(.top, 12)
            .padding(.bottom, 3)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(title: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .flowFont(size: 13, weight: .medium)
                    .foregroundStyle(selected ? theme.accentText : .secondary)
                    .frame(width: 20 * theme.textScale)
                Text(flow: title)
                    .flowFont(size: 13, weight: selected ? .semibold : .regular)
                    .foregroundStyle(selected ? .primary : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.88)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 28 * theme.textScale)
            .background {
                if selected {
                    Capsule()
                        .fill(theme.accent.opacity(0.16))
                        .matchedGeometryEffect(id: "sidebar-selection", in: namespace)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension WorkspaceTab {
    var title: String {
        switch self {
        case .ask: return "Suche".flowLocalized == "Search" ? "Find" : "Suche"
        // "Lesen" is also a verb in the interface ("Read"); the tab is the place.
        case .reader: return "Lesen".flowLocalized == "Read" ? "Reader" : "Lesen"
        case .create: return "Lernen"
        case .library: return "Bibliothek"
        case .agents: return "Agenten"
        }
    }
}

// MARK: - Sidebar Drag-to-Resize & Collapse Handle (inspired by thin floating edge handles)

private struct SidebarResizeHandle: View {
    @Binding var width: Double
    @Binding var isVisible: Bool
    let minWidth: Double
    let maxWidth: Double
    let collapseThreshold: Double
    let defaultWidth: Double

    @Environment(\.flowTheme) private var theme
    @State private var isHovered = false
    @State private var isDragging = false
    @State private var dragStartWidth: Double?

    var body: some View {
        ZStack {
            Rectangle()
                .fill(Color.clear)
                .frame(width: 8)
            Capsule()
                .fill(
                    isDragging || isHovered
                        ? theme.accent.opacity(0.45)
                        : Color.primary.opacity(0.08)
                )
                .frame(width: isDragging || isHovered ? 2.5 : 1)
                .padding(.vertical, 22)
        }
        .frame(width: 8)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .flowCursor(.resizeLeftRight)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if dragStartWidth == nil {
                        dragStartWidth = width
                        isDragging = true
                    }
                    let proposed = (dragStartWidth ?? width) + Double(value.translation.width)
                    if proposed < collapseThreshold {
                        dragStartWidth = nil
                        isDragging = false
                        withAnimation(theme.animation(.smooth(duration: 0.22))) {
                            isVisible = false
                        }
                    } else {
                        let clamped = max(minWidth, min(maxWidth, proposed))
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) {
                            width = clamped
                        }
                    }
                }
                .onEnded { _ in
                    dragStartWidth = nil
                    isDragging = false
                }
        )
        .onTapGesture(count: 2) {
            withAnimation(theme.animation(.smooth(duration: 0.22))) {
                width = defaultWidth
            }
        }
        .help("Ziehen zum Ändern der Breite · Nach links ziehen zum Einklappen · Doppelklick setzt zurück")
        .accessibilityLabel("Seitenleisten-Trenner")
    }
}

private struct SidebarEdgePullZone: View {
    @Binding var width: Double
    @Binding var isVisible: Bool
    let minWidth: Double
    let maxWidth: Double
    let defaultWidth: Double

    @Environment(\.flowTheme) private var theme
    @State private var isHovered = false
    @State private var isDragging = false

    var body: some View {
        ZStack(alignment: .leading) {
            Rectangle()
                .fill(Color.clear)
                .frame(width: 12)
            if isHovered || isDragging {
                Capsule()
                    .fill(theme.accent.opacity(0.55))
                    .frame(width: 3, height: 52)
                    .padding(.leading, 3)
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
            }
        }
        .frame(width: 12)
        .frame(maxHeight: .infinity)
        .padding(.top, 72)
        .padding(.bottom, 20)
        .contentShape(Rectangle())
        .flowCursor(.resizeRight)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
        .gesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .global)
                .onChanged { value in
                    isDragging = true
                    if value.translation.width > 36 {
                        isDragging = false
                        let target = max(minWidth, min(maxWidth, width < minWidth ? defaultWidth : width))
                        withAnimation(theme.animation(.smooth(duration: 0.24))) {
                            width = target
                            isVisible = true
                        }
                    }
                }
                .onEnded { _ in
                    isDragging = false
                }
        )
        .onTapGesture {
            let target = max(minWidth, min(maxWidth, width < minWidth ? defaultWidth : width))
            withAnimation(theme.animation(.smooth(duration: 0.24))) {
                width = target
                isVisible = true
            }
        }
        .help("Seitenleiste herausziehen oder klicken zum Einblenden (⌥⌘S)")
        .accessibilityLabel("Seitenleiste herausziehen")
    }
}
