import HippoCore
import FlowUI
import SwiftUI

/// Shows one settings page in the main window; every page uses the Flow layout.
struct SettingsPageHost: View {
    @Bindable var vm: AppViewModel
    let page: SettingsPage

    var body: some View {
        switch page {
        case .appearance:
            AppearancePage(vm: vm)
        case .models:
            ModelsPage(vm: vm)
        case .agents:
            SettingsFlowPage(page: .agents) { AgentsView(vm: vm, embedded: true) }
        case .general:
            GeneralPage(vm: vm)
        case .energy:
            EnergyPage(vm: vm)
        case .search:
            SearchPage(vm: vm)
        case .indexing:
            IndexingPage(vm: vm)
        case .lab:
            LabPage(vm: vm)
        case .answers:
            AnswersPage(vm: vm)
        }
    }
}

/// Page header with the small category line above the Flow orb, title and subtitle.
struct SettingsPageHeader: View {
    let page: SettingsPage

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: page.group.flowLocalized.uppercased())
                .flowFont(size: 10.5, weight: .semibold)
                .foregroundStyle(.tertiary)
                .padding(.leading, 52)
            PageHeader(title: page.title, subtitle: page.subtitle, symbol: page.symbol)
        }
        .frame(maxWidth: FlowMetrics.contentWidth, alignment: .leading)
    }
}

/// A `FlowPage` that carries a settings page's category line, title, subtitle and symbol.
struct SettingsFlowPage<Content: View>: View {
    let page: SettingsPage
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FlowMetrics.groupSpacing) {
                SettingsPageHeader(page: page)
                content
            }
            .frame(maxWidth: FlowMetrics.contentWidth, alignment: .leading)
            .padding(.horizontal, FlowMetrics.pagePadding)
            .padding(.top, 26)
            .padding(.bottom, FlowMetrics.pagePadding + 8)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
    }
}

// MARK: - Appearance

/// Theme, text size, accent colour, glass, colour field and motion.
struct AppearancePage: View {
    @Bindable var vm: AppViewModel
    @Environment(\.flowTheme) private var theme

    private var appearance: Binding<AppearanceSettings> { $vm.settings.appearance }

    var body: some View {
        SettingsFlowPage(page: .appearance) {
            livePreview
            FlowGroup("Darstellung", footer: "Die Akzentfarbe gilt für Auswahl, Schalter, Fortschritt und das Farbfeld hinter den Fenstern.") {
                FlowSegmented(selection: appearance.colorScheme, options: [
                    FlowOption(.system, "System", systemImage: "circle.lefthalf.filled"),
                    FlowOption(.light, "Hell", systemImage: "sun.max"),
                    FlowOption(.dark, "Dunkel", systemImage: "moon"),
                ])
                .flowRow("Erscheinungsbild", caption: "„System“ folgt der Einstellung deines Macs.")

                FlowPicker(selection: appearance.textSize, options: AppearanceTextSize.allCases.map {
                    FlowOption($0, $0 == .system ? "System (macOS)" : $0.displayName)
                })
                .flowRow("Textgröße", caption: "Symbole und Zeilen wachsen mit dem Text.")

                FlowRow("Akzentfarbe", caption: vm.settings.appearance.accent.germanName) {
                    accentPicker
                }
            }

            FlowGroup("Flächen") {
                FlowSegmented(selection: appearance.glass, options: [
                    FlowOption(.clear, "Klar"), FlowOption(.frosted, "Matt"), FlowOption(.solid, "Deckend"),
                ])
                .flowRow("Glas", caption: "Wie stark Flächen durchscheinen. „Transparenz reduzieren“ in macOS hat Vorrang.")

                FlowSegmented(selection: appearance.background, options: [
                    FlowOption(.vivid, "Lebhaft"), FlowOption(.subtle, "Dezent"), FlowOption(.off, "Aus"),
                ])
                .flowRow("Farbfeld", caption: "Der weiche Farbverlauf hinter dem Fenster.")

                FlowSegmented(selection: appearance.motion, options: [
                    FlowOption(.fluid, "Flüssig"), FlowOption(.reduced, "Reduziert"), FlowOption(.off, "Aus"),
                ])
                .flowRow("Bewegung", caption: "Gleitende Auswahl und fließende Farben. „Bewegung reduzieren“ in macOS hat Vorrang.")
            }

            FlowGroup("Nachfragen", footer: "So stellst du in der Suche eine Frage zur Antwort. Zeile und Pille bleiben stehen, solange eine Antwort offen ist. ⇧⌘N setzt den Cursor hinein.") {
                FlowSegmented(selection: appearance.followUp, options: [
                    FlowOption(.button, "Knopf"), FlowOption(.line, "Zeile"), FlowOption(.pill, "Pille"),
                ])
                .flowRow("Eingabefeld", caption: followUpCaption)
            }
        }
    }

    private var followUpCaption: String {
        switch vm.settings.appearance.followUp {
        case .button: "Kleiner Knopf unten rechts, klappt beim Klick auf"
        case .line: "Schmales Feld am unteren Rand, überdeckt keinen Text"
        case .pill: "Großes schwebendes Feld unten in der Mitte"
        }
    }

    private var livePreview: some View {
        FlowGroup("Vorschau", grouped: false) {
            AppearanceLiveAppPreview(
                activeModelName: ModelCatalog.model(id: vm.models.activeEmbeddingID)?.name ?? "Nemotron 3.5 Embed",
                ragEngineName: vm.settings.ragStoreEngine.displayName.flowLocalized,
                documentCount: vm.documents.count,
                followUp: vm.settings.appearance.followUp
            )
        }
        .accessibilityHidden(true)
    }

    private var accentPicker: some View {
        HStack(spacing: 7) {
            ForEach(AppearanceAccent.allCases, id: \.self) { accent in
                let colors = FlowTheme.colors(for: accent)
                let selected = vm.settings.appearance.accent == accent
                Button { vm.settings.appearance.accent = accent } label: {
                    Circle()
                        .fill(LinearGradient(colors: [colors.accent, colors.companion], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 18 * theme.textScale, height: 18 * theme.textScale)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(selected ? 0.75 : 0), lineWidth: 2).padding(-3))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(accent.germanName)
                .accessibilityLabel(accent.germanName)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

/// Live non-interactive miniature preview of the Hippo window & floating status pills,
/// responding in real time to light/dark mode, accent colour, glass strength, colour field, text size and motion.
private struct AppearanceLiveAppPreview: View {
    let activeModelName: String
    let ragEngineName: String
    let documentCount: Int
    let followUp: AppearanceFollowUp
    @Environment(\.flowTheme) private var theme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        VStack(spacing: 10) {
            // Mini macOS Flow window
            VStack(spacing: 0) {
                // Window title bar
                HStack(spacing: 6) {
                    ForEach(0..<3, id: \.self) { _ in
                        Circle()
                            .fill(Color.primary.opacity(dark ? 0.16 : 0.14))
                            .frame(width: 8, height: 8)
                    }
                    Spacer()
                    HStack(spacing: 5) {
                        Image(systemName: "magnifyingglass.circle.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(theme.accentText)
                        Text("Hippo")
                            .flowFont(.caption2, weight: .semibold)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Color.clear.frame(width: 36, height: 8)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                HStack(alignment: .top, spacing: 10) {
                    // Mini Flow sidebar
                    VStack(alignment: .leading, spacing: 4) {
                        sidebarRow(WorkspaceTab.ask.title.flowLocalized, symbol: "magnifyingglass.circle", active: true)
                        sidebarRow(WorkspaceTab.reader.title, symbol: "book.pages", active: false)
                        sidebarRow("Lernen".flowLocalized, symbol: "graduationcap", active: false)
                        sidebarRow("Bibliothek".flowLocalized, symbol: "books.vertical", active: false)
                        sidebarRow("Agenten".flowLocalized, symbol: "apple.terminal", active: false)
                    }
                    .padding(6)
                    .frame(width: 116)
                    .flowSurface(RoundedRectangle(cornerRadius: 11, style: .continuous))

                    // Mini content column
                    VStack(spacing: 8) {
                        // Compact search depth strip
                        HStack(spacing: 6) {
                            miniModeChip("Schnell".flowLocalized, symbol: "bolt.fill", active: true)
                            miniModeChip("Gründlich".flowLocalized, symbol: "text.magnifyingglass", active: false)
                            miniModeChip("Tiefe".flowLocalized, symbol: "sparkles", active: false)
                        }
                        .padding(4)
                        .flowSurface(RoundedRectangle(cornerRadius: 11, style: .continuous))

                        // Grouped card with active accent toggle, energy pill & primary button
                        VStack(spacing: 0) {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(verbatim: activeModelName)
                                        .flowFont(.caption, weight: .semibold)
                                        .lineLimit(1)
                                    Text(flow: "Lokal · Bereit")
                                        .flowFont(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 4)
                                Capsule()
                                    .fill(theme.accent)
                                    .frame(width: 28, height: 16)
                                    .overlay(alignment: .trailing) {
                                        Circle()
                                            .fill(.white)
                                            .frame(width: 12, height: 12)
                                            .padding(2)
                                    }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)

                            Divider().opacity(0.5)

                            HStack(spacing: 8) {
                                HStack(spacing: 2) {
                                    Text(flow: "Sparsam")
                                        .flowFont(.caption2, weight: .medium)
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                    Text(flow: "Auto")
                                        .flowFont(.caption2, weight: .semibold)
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(theme.accent, in: Capsule())
                                    Text(flow: "Max")
                                        .flowFont(.caption2, weight: .medium)
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                }
                                .padding(2)
                                .background(Color.primary.opacity(dark ? 0.08 : 0.06), in: Capsule())

                                Spacer(minLength: 4)

                                HStack(spacing: 4) {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 9, weight: .bold))
                                    Text(flow: "Fragen")
                                        .flowFont(.caption2, weight: .semibold)
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(theme.accent, in: Capsule())
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                        }
                        .flowCard()

                        miniFollowUp
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }
            .background { FlowBackdrop(variant: 0) }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(dark ? 0.14 : 0.10), lineWidth: 1)
            )

            // Bottom strip: Mini Quick-Search Pill & Active RAG/Library HUD Pill
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Circle()
                        .fill(theme.accent)
                        .frame(width: 7, height: 7)
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.accentText)
                    Text(verbatim: "⌥⌘Space")
                        .flowFont(.caption2, weight: .medium, monospacedDigit: true)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .flowSurface(Capsule())

                HStack(spacing: 7) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.accentText)
                    Text(verbatim: ragEngineName)
                        .flowFont(.caption2, weight: .semibold)
                    Rectangle()
                        .fill(Color.primary.opacity(0.18))
                        .frame(width: 1, height: 10)
                    Text(verbatim: documentCount > 0
                         ? String.documentCount(documentCount)
                         : activeModelName)
                        .flowFont(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .flowSurface(Capsule())

                Spacer(minLength: 0)
            }
        }
        .allowsHitTesting(false)
    }

    /// The chosen way to ask a follow-up question.
    @ViewBuilder
    private var miniFollowUp: some View {
        switch followUp {
        case .button:
            HStack(spacing: 4) {
                Image(systemName: "bubble.left.and.text.bubble.right.fill").font(.system(size: 9))
                Text(flow: "Nachfragen").flowFont(.caption2, weight: .semibold)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(theme.accent, in: Capsule())
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .trailing)
        case .line: miniField(height: 22, send: 14).frame(minHeight: 32)
        case .pill: miniField(height: 30, send: 20).shadow(color: .black.opacity(0.14), radius: 6, y: 2).padding(.horizontal, 34).frame(minHeight: 32)
        }
    }

    private func miniField(height: CGFloat, send: CGFloat) -> some View {
        HStack(spacing: 6) {
            Text(flow: "Nachfrage zur Antwort stellen …").flowFont(.caption2).foregroundStyle(.tertiary).lineLimit(1)
            Spacer(minLength: 4)
            Circle().fill(theme.accent).frame(width: send, height: send)
                .overlay { Image(systemName: "arrow.up").font(.system(size: send * 0.5, weight: .bold)).foregroundStyle(.white) }
        }
        .padding(.leading, 10)
        .padding(.trailing, 5)
        .frame(height: height)
        .flowSurface(Capsule())
    }

    private func sidebarRow(_ title: String, symbol: String, active: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(active ? theme.accentText : .secondary)
                .frame(width: 13)
            Text(verbatim: title)
                .flowFont(.caption2, weight: active ? .semibold : .regular)
                .foregroundStyle(active ? .primary : .secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(active ? theme.accent.opacity(0.16) : .clear, in: Capsule())
    }

    private func miniModeChip(_ title: String, symbol: String, active: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
            Text(verbatim: title)
                .flowFont(.caption2, weight: active ? .semibold : .medium)
                .lineLimit(1)
        }
        .foregroundStyle(active ? .white : .secondary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 5)
        .background(active ? theme.accent : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

extension AppearanceAccent {
    var germanName: String {
        switch self {
        case .system: return "System"
        case .indigo: return "Indigo"
        case .ocean: return "Ozean"
        case .slate: return "Schiefer"
        case .teal: return "Petrol"
        case .sage: return "Salbei"
        case .amber: return "Bernstein"
        case .coral: return "Terrakotta"
        case .rose: return "Beere"
        case .violet: return "Pflaume"
        case .graphite: return "Graphit"
        }
    }
}

// MARK: - Models

/// Overview of the models in use.

