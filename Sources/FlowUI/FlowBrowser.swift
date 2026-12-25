import HippoCore
import SwiftUI

// MARK: - Wrapping Layout

/// Simple wrapping layout for chips and pill bars.
public struct FlowLayout: Layout {
  public var spacing: CGFloat

  public init(spacing: CGFloat = 6) {
    self.spacing = spacing
  }

  public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let maxWidth = proposal.width ?? .infinity
    var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, width: CGFloat = 0
    for v in subviews {
      let s = v.sizeThatFits(.unspecified)
      if x + s.width > maxWidth, x > 0 {
        y += rowHeight + spacing
        x = 0
        rowHeight = 0
      }
      x += s.width + spacing
      rowHeight = max(rowHeight, s.height)
      width = max(width, x - spacing)
    }
    return CGSize(width: width, height: y + rowHeight)
  }

  public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
    for v in subviews {
      let s = v.sizeThatFits(.unspecified)
      if x + s.width > bounds.maxX, x > bounds.minX {
        y += rowHeight + spacing
        x = bounds.minX
        rowHeight = 0
      }
      v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
      x += s.width + spacing
      rowHeight = max(rowHeight, s.height)
    }
  }
}

// MARK: - Shared pieces

/// One-line row of selectable pills (categories).
public struct FlowPillBar<Value: Hashable>: View {
  @Binding public var selection: Value
  public let options: [FlowOption<Value>]
  @Environment(\.flowTheme) private var theme

  public init(selection: Binding<Value>, options: [FlowOption<Value>]) {
    self._selection = selection
    self.options = options
  }

  public var body: some View {
    FlowLayout(spacing: 6) {
      ForEach(options) { option in
        let selected = option.value == selection
        Button {
          withAnimation(theme.animation(.smooth(duration: 0.2))) { selection = option.value }
        } label: {
          Text(flow: option.title)
            .flowFont(.caption, weight: selected ? .semibold : .regular)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(selected ? AnyShapeStyle(theme.accent) : AnyShapeStyle(Color.primary.opacity(0.06)), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(selected ? 0 : 0.08), lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
      }
    }
  }
}

/// Compact menu chip: "Memory: Any ▾".
public struct FlowFilterChip<Value: Hashable>: View {
  public let title: String
  @Binding public var selection: Value
  public let options: [FlowOption<Value>]
  public let defaultValue: Value
  @Environment(\.flowTheme) private var theme

  public init(title: String, selection: Binding<Value>, options: [FlowOption<Value>], defaultValue: Value) {
    self.title = title
    self._selection = selection
    self.options = options
    self.defaultValue = defaultValue
  }

  public var body: some View {
    let active = selection != defaultValue
    Menu {
      Picker(title, selection: $selection) {
        ForEach(options) { Text(flow: $0.title).tag($0.value) }
      }
      .pickerStyle(.inline)
      .labelsHidden()
    } label: {
      HStack(spacing: 4) {
        Text(verbatim: "\(title.flowLocalized): \((options.first { $0.value == selection }?.title ?? "").flowLocalized)")
        Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
      }
      .flowFont(.caption, weight: active ? .semibold : .regular)
      .padding(.horizontal, 10)
      .padding(.vertical, 5)
      .foregroundStyle(active ? theme.accentText : Color.primary)
      .background((active ? theme.accent.opacity(0.12) : Color.primary.opacity(0.06)), in: Capsule())
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
  }
}

/// Collapsible "Browse all … (N)" header used by both model pages.
public struct FlowBrowseSection<Filters: View, Results: View>: View {
  public let title: String
  public let count: Int
  /// Snapshot tests only; the section starts collapsed in the app.
  public var initiallyExpanded: Bool
  @ViewBuilder public var filters: Filters
  @ViewBuilder public var results: Results
  @State private var expandedState: Bool?
  @Environment(\.flowTheme) private var theme

  public init(
    title: String,
    count: Int,
    initiallyExpanded: Bool = false,
    @ViewBuilder filters: () -> Filters,
    @ViewBuilder results: () -> Results
  ) {
    self.title = title
    self.count = count
    self.initiallyExpanded = initiallyExpanded
    self.filters = filters()
    self.results = results()
  }

  private var isExpanded: Bool { expandedState ?? initiallyExpanded }

  public var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Button {
        withAnimation(theme.animation(.smooth(duration: 0.24))) { expandedState = !isExpanded }
      } label: {
        HStack(spacing: 12) {
          Image(systemName: "square.grid.2x2")
            .flowFont(size: 13, weight: .semibold)
            .foregroundStyle(isExpanded ? theme.accentText : .secondary)
            .frame(width: 20)
          Text("\(title) (\(count))").flowFont(.body, weight: .medium).foregroundStyle(.primary)
          Spacer(minLength: 8)
          Image(systemName: "chevron.right")
            .flowFont(.caption, weight: .semibold)
            .foregroundStyle(.tertiary)
            .rotationEffect(.degrees(isExpanded ? 90 : 0))
        }
        .padding(FlowMetrics.rowInsets)
        .frame(minHeight: FlowMetrics.rowMinHeight)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .flowCard()
      if isExpanded {
        VStack(alignment: .leading, spacing: 10) {
          filters
          results
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
      }
    }
  }
}

public struct FlowSearchField: View {
  @Binding public var text: String
  public var prompt: String

  public init(text: Binding<String>, prompt: String = "Search") {
    self._text = text
    self.prompt = prompt
  }

  public var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
      TextField(prompt.flowLocalized, text: $text).textFieldStyle(.plain)
      if !text.isEmpty {
        Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
          .buttonStyle(.plain)
          .accessibilityLabel("Suche leeren".flowLocalized)
      }
    }
    .flowFont(.callout)
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .background(Color.primary.opacity(0.05), in: Capsule())
    .frame(maxWidth: 220)
  }
}

// MARK: - Empty state

public struct FlowBrowseEmptyState: View {
  public let reset: () -> Void

  public init(reset: @escaping () -> Void) {
    self.reset = reset
  }

  public var body: some View {
    VStack(spacing: 8) {
      Text("Kein Modell passt zu diesen Filtern.").flowFont(.callout).foregroundStyle(.secondary)
      Button("Filter zurücksetzen", action: reset).buttonStyle(.flowCompact)
    }
    .frame(maxWidth: .infinity)
    .padding(20)
    .flowCard()
  }
}
