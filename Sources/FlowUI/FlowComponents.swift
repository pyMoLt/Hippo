import AppKit
import HippoCore
import SwiftUI

// MARK: - Card context

private struct FlowInsideCardKey: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  public var flowInsideCard: Bool {
    get { self[FlowInsideCardKey.self] }
    set { self[FlowInsideCardKey.self] = newValue }
  }
}

// MARK: - Page

/// The one page layout: header, fixed content width, same spacing everywhere.
public struct FlowPage<Content: View>: View {
  public let title: String
  public let subtitle: String
  public let symbol: String
  public var accessory: AnyView?
  @ViewBuilder public var content: Content

  public init(_ title: String, subtitle: String, symbol: String, accessory: AnyView? = nil, @ViewBuilder content: () -> Content) {
    self.title = title
    self.subtitle = subtitle
    self.symbol = symbol
    self.accessory = accessory
    self.content = content()
  }

  public var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: FlowMetrics.groupSpacing) {
        PageHeader(title: title, subtitle: subtitle, symbol: symbol, accessory: accessory)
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

/// Page title with a refined accent symbol badge.
public struct PageHeader: View {
  public let title: String
  public let subtitle: String
  public let symbol: String
  public var accessory: AnyView?

  public init(title: String, subtitle: String, symbol: String, accessory: AnyView? = nil) {
    self.title = title
    self.subtitle = subtitle
    self.symbol = symbol
    self.accessory = accessory
  }

  public var body: some View {
    HStack(alignment: .center, spacing: 14) {
      FlowOrb(symbol: symbol, size: 38)
      VStack(alignment: .leading, spacing: 2) {
        Text(flow: title).flowFont(size: 22, weight: .semibold)
        Text(flow: subtitle).flowFont(.callout).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
      if let accessory { accessory }
    }
    .padding(.bottom, 2)
  }
}

/// Refined rounded symbol badge in the accent tint (page headers, onboarding).
public struct FlowOrb: View {
  public let symbol: String
  public var size: CGFloat
  @Environment(\.flowTheme) private var theme

  public init(symbol: String, size: CGFloat = 38) {
    self.symbol = symbol
    self.size = size
  }

  public var body: some View {
    let scaled = size * theme.textScale
    return Image(systemName: symbol)
      .font(.system(size: scaled * 0.44, weight: .semibold))
      .foregroundStyle(.white)
      .frame(width: scaled, height: scaled)
      .background(
        LinearGradient(
          colors: [theme.accent, theme.accent.opacity(0.84)],
          startPoint: .topLeading,
          endPoint: .bottomTrailing
        ),
        in: .rect(cornerRadius: scaled * 0.26, style: .continuous)
      )
      .shadow(color: theme.accent.opacity(0.18), radius: scaled * 0.14, y: scaled * 0.06)
      .accessibilityHidden(true)
  }
}

// MARK: - Groups and rows

/// A group of settings with a small heading and optional explanation below.
/// When `grouped` is true (default), rows sit inside one unified macOS-style card
/// separated by hairline dividers. Set `grouped: false` for groups of standalone cards.
public struct FlowGroup<Content: View>: View {
  public var title: String?
  public var footer: String?
  public var grouped: Bool
  @ViewBuilder public var content: Content

  public init(_ title: String? = nil, footer: String? = nil, grouped: Bool = true, @ViewBuilder content: () -> Content) {
    self.title = title
    self.footer = footer
    self.grouped = grouped
    self.content = content()
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      if let title {
        Text(flow: title)
          .flowFont(size: 12, weight: .semibold)
          .foregroundStyle(.secondary)
          .padding(.leading, 4)
          .accessibilityAddTraits(.isHeader)
      }
      if grouped {
        VStack(alignment: .leading, spacing: 0) {
          Group(subviews: content) { subviews in
            ForEach(Array(subviews.enumerated()), id: \.offset) { index, subview in
              if index > 0 {
                Divider()
                  .opacity(0.45)
                  .padding(.leading, FlowMetrics.rowInsets.leading)
              }
              subview
            }
          }
        }
        .environment(\.flowInsideCard, true)
        .toggleStyle(FlowToggleStyle())
        .flowCard()
      } else {
        VStack(alignment: .leading, spacing: 10) {
          content
        }
        .environment(\.flowInsideCard, false)
        .toggleStyle(FlowToggleStyle())
      }
      if let footer, !footer.isEmpty {
        FlowNote(footer)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Collapsible "Advanced" section placed consistently at the bottom of settings pages.
public struct FlowAdvancedSection<Content: View>: View {
  public var title: String
  public var subtitle: String?
  @State private var isExpanded = false
  @ViewBuilder public var content: Content
  @Environment(\.flowTheme) private var theme

  public init(_ title: String = "Advanced", subtitle: String? = nil, @ViewBuilder content: () -> Content) {
    self.title = title
    self.subtitle = subtitle
    self.content = content()
  }

  /// Developer automation: `advanced-open` expands every advanced section.
  private var debugOpen: some View {
    Color.clear.frame(width: 0, height: 0)
      .onReceive(NotificationCenter.default.publisher(for: .init("HippoDebug"))) { note in
        if let msg = note.object as? String, msg.hasPrefix("advanced-open") { isExpanded = true }
      }
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      debugOpen
      Button {
        withAnimation(theme.animation(.smooth(duration: 0.24))) {
          isExpanded.toggle()
        }
      } label: {
        HStack(spacing: 12) {
          Image(systemName: "slider.horizontal.3")
            .flowFont(size: 13, weight: .semibold)
            .foregroundStyle(isExpanded ? theme.accentText : .secondary)
            .frame(width: 20)
          VStack(alignment: .leading, spacing: 1) {
            Text(flow: title)
              .flowFont(.body, weight: .medium)
              .foregroundStyle(.primary)
            if let subtitle, !subtitle.isEmpty {
              Text(flow: subtitle)
                .flowFont(.caption)
                .foregroundStyle(.secondary)
            }
          }
          Spacer(minLength: 8)
          Image(systemName: "chevron.right")
            .flowFont(.caption, weight: .semibold)
            .foregroundStyle(.tertiary)
            .rotationEffect(.degrees(isExpanded ? 90 : 0))
        }
        .padding(FlowMetrics.rowInsets)
        .frame(minHeight: FlowMetrics.rowMinHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .flowCard()
      .accessibilityAddTraits(.isButton)
      .accessibilityLabel(isExpanded ? "Hide \(title)" : "Show \(title)")

      if isExpanded {
        VStack(alignment: .leading, spacing: FlowMetrics.groupSpacing - 4) {
          content
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// One setting: text (and optional explanation) left, control right.
public struct FlowRow<Control: View>: View {
  public let title: String
  public var caption: String?
  public var systemImage: String?
  @ViewBuilder public var control: Control

  public init(_ title: String, caption: String? = nil, systemImage: String? = nil, @ViewBuilder control: () -> Control) {
    self.title = title
    self.caption = caption
    self.systemImage = systemImage
    self.control = control()
  }

  public var body: some View {
    FlowRowLayout(title: title, caption: caption, systemImage: systemImage) {
      control
        .labelsHidden()
    }
  }
}

/// Standardized slider setting row: matches `FlowMetrics.controlWidth` exactly.
public struct FlowSliderRow: View {
  public let title: String
  public var caption: String?
  public let valueText: String
  @Binding public var value: Double
  public let range: ClosedRange<Double>
  public var step: Double?
  @Environment(\.flowTheme) private var theme

  public init(title: String, caption: String? = nil, valueText: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double? = nil) {
    self.title = title
    self.caption = caption
    self.valueText = valueText
    self._value = value
    self.range = range
    self.step = step
  }

  public var body: some View {
    let scale = max(1, theme.textScale)
    FlowRow(title, caption: caption) {
      HStack(spacing: 10) {
        if let step {
          Slider(value: $value, in: range, step: step)
            .frame(maxWidth: .infinity)
        } else {
          Slider(value: $value, in: range)
            .frame(maxWidth: .infinity)
        }
        Text(valueText)
          .flowFont(.callout, monospacedDigit: true)
          .foregroundStyle(.secondary)
          .frame(width: FlowMetrics.valueWidth * scale, alignment: .trailing)
      }
      .frame(width: FlowMetrics.controlWidth * scale)
    }
  }
}

/// Standardized stepper setting row: clear title left, monospaced value + stepper right.
public struct FlowStepperRow: View {
  public let title: String
  public var caption: String?
  public let valueText: String
  @Binding public var value: Int
  public let range: ClosedRange<Int>
  public var step: Int

  public init(title: String, caption: String? = nil, valueText: String, value: Binding<Int>, range: ClosedRange<Int>, step: Int = 1) {
    self.title = title
    self.caption = caption
    self.valueText = valueText
    self._value = value
    self.range = range
    self.step = step
  }

  public var body: some View {
    FlowRow(title, caption: caption) {
      HStack(spacing: 8) {
        Text(valueText)
          .flowFont(.callout, monospacedDigit: true)
          .foregroundStyle(.secondary)
          .frame(minWidth: 44, alignment: .trailing)
        Stepper("", value: $value, in: range, step: step)
          .labelsHidden()
      }
    }
  }
}

/// Row container used by `FlowRow` and the toggle style.
public struct FlowRowLayout<Trailing: View>: View {
  public let title: String
  public var caption: String?
  public var systemImage: String?
  @ViewBuilder public var trailing: Trailing
  @Environment(\.flowTheme) private var theme
  @Environment(\.flowInsideCard) private var insideCard

  public init(title: String, caption: String? = nil, systemImage: String? = nil, @ViewBuilder trailing: () -> Trailing) {
    self.title = title
    self.caption = caption
    self.systemImage = systemImage
    self.trailing = trailing()
  }

  public var body: some View {
    let row = HStack(alignment: .center, spacing: 14) {
      if let systemImage {
        Image(systemName: systemImage)
          .flowFont(size: 13, weight: .medium)
          .foregroundStyle(theme.accentText)
          .frame(width: 20)
      }
      VStack(alignment: .leading, spacing: 2) {
        Text(flow: title)
          .fixedSize(horizontal: false, vertical: true)
        if let caption, !caption.isEmpty {
          Text(flow: caption).flowFont(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      trailing
        .layoutPriority(1)
    }
    .padding(FlowMetrics.rowInsets)
    .frame(minHeight: FlowMetrics.rowMinHeight)
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .contain)

    if insideCard {
      row
    } else {
      row.flowCard()
    }
  }
}

extension View {
  /// Puts a picker, stepper, slider or button into a Flow row.
  public func flowRow(_ title: String, caption: String? = nil, systemImage: String? = nil) -> some View {
    FlowRow(title, caption: caption, systemImage: systemImage) { self }
  }
}

/// Content that is not a single setting (status, previews, lists) on a card surface.
public struct FlowBlock<Content: View>: View {
  public var padding: CGFloat
  @ViewBuilder public var content: Content
  @Environment(\.flowInsideCard) private var insideCard

  public init(padding: CGFloat = 16, @ViewBuilder content: () -> Content) {
    self.padding = padding
    self.content = content()
  }

  public var body: some View {
    let block = VStack(alignment: .leading, spacing: 10) { content }
      .padding(padding)
      .frame(maxWidth: .infinity, alignment: .leading)
    if insideCard {
      block
    } else {
      block.flowCard()
    }
  }
}

/// Toggle as a Flow row: label left, switch right.
public struct FlowToggleStyle: ToggleStyle {
  public init() {}

  public func makeBody(configuration: Configuration) -> some View {
    FlowToggleBody(configuration: configuration)
  }
}

private struct FlowToggleBody: View {
  let configuration: ToggleStyleConfiguration
  @Environment(\.flowInsideCard) private var insideCard

  var body: some View {
    let row = HStack(alignment: .center, spacing: 14) {
      configuration.label
        .frame(maxWidth: .infinity, alignment: .leading)
      Toggle("", isOn: configuration.$isOn)
        .toggleStyle(.switch)
        .labelsHidden()
    }
    .padding(FlowMetrics.rowInsets)
    .frame(minHeight: FlowMetrics.rowMinHeight)
    .frame(maxWidth: .infinity, alignment: .leading)

    if insideCard {
      row
    } else {
      row.flowCard()
    }
  }
}

/// Toggle label with an explanation line.
public struct FlowLabel: View {
  public let title: String
  public var caption: String?

  public init(_ title: String, caption: String? = nil) {
    self.title = title
    self.caption = caption
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(flow: title)
        .fixedSize(horizontal: false, vertical: true)
      if let caption, !caption.isEmpty {
        Text(flow: caption).flowFont(.caption).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

/// Explanation text under a group or row.
public struct FlowNote: View {
  public let text: String
  public var systemImage: String?
  public var tone: Tone

  public enum Tone { case secondary, warning }

  public init(_ text: String, systemImage: String? = nil, tone: Tone = .secondary) {
    self.text = text
    self.systemImage = systemImage
    self.tone = tone
  }

  public var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      if let systemImage { Image(systemName: systemImage) }
      Text(flow: text).fixedSize(horizontal: false, vertical: true)
    }
    .flowFont(.caption)
    .foregroundStyle(tone == .warning ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary))
    .padding(.horizontal, 4)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

// MARK: - Segments

public struct FlowOption<Value: Hashable>: Identifiable {
  public let value: Value
  public let title: String
  public var systemImage: String?
  public var id: Value { value }

  public init(_ value: Value, _ title: String, systemImage: String? = nil) {
    self.value = value
    self.title = title
    self.systemImage = systemImage
  }
}

/// Segmented pill control with uniform width and equal-sized segments so every
/// stacked control aligns along the exact same vertical grid line.
public struct FlowSegmented<Value: Hashable>: View {
  @Binding public var selection: Value
  public let options: [FlowOption<Value>]
  public var compact: Bool
  public var width: CGFloat?
  /// false: symbols only (the titles stay as accessibility labels and tooltips).
  public var showsTitles: Bool
  @Namespace private var namespace
  @Environment(\.flowTheme) private var theme
  @Environment(\.isEnabled) private var isEnabled

  public init(
    selection: Binding<Value>,
    options: [FlowOption<Value>],
    compact: Bool = false,
    width: CGFloat? = FlowMetrics.controlWidth,
    showsTitles: Bool = true
  ) {
    self._selection = selection
    self.options = options
    self.compact = compact
    self.width = width
    self.showsTitles = showsTitles
  }

  public var body: some View {
    let scale = max(1, theme.textScale)
    let targetHeight = (compact ? 24 : FlowMetrics.controlHeight) * scale
    let track = HStack(spacing: 2) {
      ForEach(options) { option in
        let selected = option.value == selection
        Button {
          withAnimation(theme.animation(.smooth(duration: 0.24))) { selection = option.value }
        } label: {
          HStack(spacing: 4) {
            if let symbol = option.systemImage {
              Image(systemName: symbol)
                .flowFont(compact ? .caption2 : .caption, weight: .medium)
            }
            if showsTitles || option.systemImage == nil {
              Text(flow: option.title)
                .lineLimit(1)
                .truncationMode(.tail)
            }
          }
          .flowFont(compact ? .caption : .callout, weight: selected ? .semibold : .regular)
          .padding(.horizontal, compact ? 6 : 8)
          .frame(maxWidth: width != nil ? .infinity : nil, maxHeight: .infinity)
          .foregroundStyle(selected ? Color.white : Color.primary)
          .background {
            if selected {
              Capsule()
                .fill(theme.accent)
                .matchedGeometryEffect(id: "selection", in: namespace)
            }
          }
          .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(option.title.flowLocalized)
        .accessibilityLabel(option.title.flowLocalized)
        .accessibilityAddTraits(selected ? .isSelected : [])
      }
    }
    .padding(2.5)
    .frame(height: targetHeight)
    .background(Color.primary.opacity(0.06), in: Capsule())
    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    .opacity(isEnabled ? 1 : 0.5)

    if let width {
      track.frame(width: width * scale)
    } else {
      track
    }
  }
}

/// Uniform capsule dropdown picker matching `FlowSegmented` in exact width,
/// height and surface styling so Pickers and Segmented controls align pixel-for-pixel.
public struct FlowPicker<Value: Hashable>: View {
  @Binding public var selection: Value
  public let options: [FlowOption<Value>]
  public var fallbackTitle: String?
  public var width: CGFloat
  @Environment(\.flowTheme) private var theme
  @Environment(\.isEnabled) private var isEnabled

  public init(
    selection: Binding<Value>,
    options: [FlowOption<Value>],
    fallbackTitle: String? = nil,
    width: CGFloat = FlowMetrics.controlWidth
  ) {
    self._selection = selection
    self.options = options
    self.fallbackTitle = fallbackTitle
    self.width = width
  }

  private var selectedOption: FlowOption<Value>? {
    options.first { $0.value == selection }
  }

  public var body: some View {
    let scale = max(1, theme.textScale)
    Menu {
      ForEach(options) { option in
        Button {
          selection = option.value
        } label: {
          HStack {
            if let symbol = option.systemImage {
              Image(systemName: symbol)
            }
            Text(flow: option.title)
            if option.value == selection {
              Spacer()
              Image(systemName: "checkmark")
            }
          }
        }
      }
    } label: {
      HStack(spacing: 6) {
        if let symbol = selectedOption?.systemImage {
          Image(systemName: symbol)
            .flowFont(.caption, weight: .medium)
            .foregroundStyle(theme.accentText)
        }
        Text(flow: selectedOption?.title ?? fallbackTitle ?? "—")
          .flowFont(.callout, weight: .medium)
          .foregroundStyle(.primary)
          .lineLimit(1)
          .truncationMode(.tail)
        Spacer(minLength: 4)
        Image(systemName: "chevron.up.chevron.down")
          .flowFont(.caption2, weight: .semibold)
          .foregroundStyle(.secondary)
      }
      .padding(.horizontal, 12)
      .frame(width: width * scale, height: FlowMetrics.controlHeight * scale)
      .background(Color.primary.opacity(0.06), in: Capsule())
      .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
      .contentShape(Capsule())
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .opacity(isEnabled ? 1 : 0.5)
  }
}

// MARK: - Buttons and fields

public struct FlowButtonStyle: ButtonStyle {
  public enum Kind { case primary, secondary, destructive, quiet }
  public var kind: Kind
  public var compact: Bool

  public init(kind: Kind = .secondary, compact: Bool = false) {
    self.kind = kind
    self.compact = compact
  }

  public func makeBody(configuration: Configuration) -> some View {
    FlowButtonBody(configuration: configuration, kind: kind, compact: compact)
  }
}

private struct FlowButtonBody: View {
  let configuration: ButtonStyleConfiguration
  let kind: FlowButtonStyle.Kind
  let compact: Bool
  @Environment(\.flowTheme) private var theme
  @Environment(\.isEnabled) private var isEnabled

  var body: some View {
    let horizontalPad: CGFloat = kind == .quiet ? (compact ? 4 : 6) : (compact ? 10 : 13)
    let label = configuration.label
      .flowFont(compact ? .caption : .callout, weight: .medium)
      .lineLimit(1)
      .padding(.horizontal, horizontalPad)
      .padding(.vertical, compact ? 4 : 6)
      .frame(minHeight: (compact ? 24 : 28) * theme.textScale)
    Group {
      switch kind {
      case .primary:
        label
          .foregroundStyle(.white)
          .background(theme.accent, in: Capsule())
      case .secondary:
        label.foregroundStyle(.primary).flowSurface(Capsule(), interactive: true)
      case .destructive:
        label.foregroundStyle(.red).flowSurface(Capsule(), interactive: true)
      case .quiet:
        label.foregroundStyle(.secondary).contentShape(Capsule())
      }
    }
    .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1) : 0.45)
    .scaleEffect(configuration.isPressed ? 0.98 : 1)
    .animation(theme.animation(.snappy(duration: 0.14)), value: configuration.isPressed)
  }
}

extension ButtonStyle where Self == FlowButtonStyle {
  public static var flow: FlowButtonStyle { FlowButtonStyle() }
  public static var flowPrimary: FlowButtonStyle { FlowButtonStyle(kind: .primary) }
  public static var flowDestructive: FlowButtonStyle { FlowButtonStyle(kind: .destructive) }
  public static var flowQuiet: FlowButtonStyle { FlowButtonStyle(kind: .quiet) }
  public static var flowCompact: FlowButtonStyle { FlowButtonStyle(compact: true) }
}

extension View {
  /// Text field with clean rounded background.
  public func flowField() -> some View {
    self
      .textFieldStyle(.plain)
      .padding(.horizontal, 12)
      .padding(.vertical, 7)
      .flowSurface(RoundedRectangle(cornerRadius: 10, style: .continuous))
  }

  /// Pushes the given AppKit cursor while hovered and pops cleanly on exit/disappear.
  public func flowCursor(_ cursor: NSCursor) -> some View {
    modifier(FlowCursorModifier(cursor: cursor))
  }
}

private struct FlowCursorModifier: ViewModifier {
  let cursor: NSCursor
  @State private var active = false

  func body(content: Content) -> some View {
    content
      .onHover { inside in
        if inside && !active {
          cursor.push()
          active = true
        } else if !inside && active {
          NSCursor.pop()
          active = false
        }
      }
      .onDisappear {
        if active {
          NSCursor.pop()
          active = false
        }
      }
  }
}

// MARK: - Empty state

public struct FlowEmptyState: View {
  public let symbol: String
  public let title: String
  public var message: String?

  public init(symbol: String, title: String, message: String? = nil) {
    self.symbol = symbol
    self.title = title
    self.message = message
  }

  public var body: some View {
    VStack(spacing: 8) {
      Image(systemName: symbol)
        .flowFont(size: 26, weight: .light)
        .foregroundStyle(.secondary)
      Text(flow: title).flowFont(.headline)
      if let message {
        Text(flow: message).flowFont(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
      }
    }
    .frame(maxWidth: .infinity)
    .padding(24)
  }
}
