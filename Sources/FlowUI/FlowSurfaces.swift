import HippoCore
import SwiftUI

// MARK: - Colour field

/// Soft mesh-gradient colour field behind a whole window. Each `variant`
/// (page) moves the colour points a little; changing it lets the colours flow
/// into the new arrangement. Nothing animates while the variant stays the
/// same, so an open window costs no energy at rest.
public struct FlowBackdrop: View {
  public var variant: Int
  @Environment(\.flowTheme) private var theme
  @Environment(\.colorScheme) private var scheme

  public init(variant: Int = 0) {
    self.variant = variant
  }

  public var body: some View {
    let dark = scheme == .dark
    let base = dark ? Color(red: 0.085, green: 0.088, blue: 0.105) : Color(red: 0.962, green: 0.964, blue: 0.976)
    let strength: Double = switch theme.background {
    case .vivid: dark ? 0.28 : 0.22
    case .subtle: dark ? 0.15 : 0.12
    case .off: 0
    }
    let layout = Self.layouts[abs(variant) % Self.layouts.count]
    let a = base.mix(with: theme.accent, by: strength)
    let b = base.mix(with: theme.companion, by: strength)
    let soft = base.mix(with: theme.accent, by: strength * 0.45)
    let colors: [Color] = layout.colors.map { slot in
      switch slot {
      case 0: base
      case 1: a
      case 2: b
      default: soft
      }
    }
    MeshGradient(width: 3, height: 3, points: layout.points, colors: colors, background: base)
      .background(base)
      .ignoresSafeArea()
      .animation(theme.animation(.smooth(duration: 1.1)), value: variant)
      .animation(theme.animation(.smooth(duration: 0.6)), value: theme)
      .accessibilityHidden(true)
  }

  private struct Layout {
    let points: [SIMD2<Float>]
    /// 0 = base, 1 = accent, 2 = companion, 3 = soft accent
    let colors: [Int]
  }

  private static let layouts: [Layout] = [
    Layout(points: [[0, 0], [0.55, 0], [1, 0], [0, 0.45], [0.40, 0.55], [1, 0.38], [0, 1], [0.62, 1], [1, 1]],
           colors: [1, 0, 2, 0, 3, 0, 2, 0, 1]),
    Layout(points: [[0, 0], [0.40, 0], [1, 0], [0, 0.60], [0.62, 0.42], [1, 0.55], [0, 1], [0.38, 1], [1, 1]],
           colors: [0, 2, 1, 3, 0, 0, 1, 0, 2]),
    Layout(points: [[0, 0], [0.60, 0], [1, 0], [0, 0.35], [0.50, 0.65], [1, 0.50], [0, 1], [0.55, 1], [1, 1]],
           colors: [2, 0, 0, 1, 0, 3, 0, 2, 1]),
    Layout(points: [[0, 0], [0.50, 0], [1, 0], [0, 0.52], [0.35, 0.40], [1, 0.62], [0, 1], [0.70, 1], [1, 1]],
           colors: [0, 1, 2, 0, 3, 0, 2, 1, 0]),
  ]
}

// MARK: - Glass surfaces

private struct FlowLightSurfacesKey: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  /// Surfaces below this view use a plain tinted fill instead of live glass. Set for cards in long scrolling lists:
  /// every glass shape samples and blurs its backdrop again in each frame of a scroll.
  public var flowLightSurfaces: Bool {
    get { self[FlowLightSurfacesKey.self] }
    set { self[FlowLightSurfacesKey.self] = newValue }
  }
}

private struct FlowSurface<S: InsettableShape>: ViewModifier {
  let shape: S
  var interactive = false
  var highlighted = false
  @Environment(\.flowTheme) private var theme
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.flowLightSurfaces) private var light

  func body(content: Content) -> some View {
    let dark = scheme == .dark
    let tint = highlighted ? theme.accent.opacity(dark ? 0.20 : 0.13) : nil
    let outline = contrast == .increased
      ? Color.primary.opacity(0.35)
      : Color.primary.opacity(dark ? 0.10 : 0.08)
    let highlightedOutline = highlighted ? theme.accent.opacity(dark ? 0.45 : 0.38) : outline
    // Same tone as the glass over the colour field, but without sampling what lies behind it.
    let plain = dark ? Color(red: 0.150, green: 0.154, blue: 0.178) : Color(red: 0.984, green: 0.985, blue: 0.992)
    switch theme.glass {
    case .clear, .frosted where light:
      content
        .background {
          shape.fill(plain.opacity(theme.glass == .clear ? 0.78 : 0.90))
          if let tint { shape.fill(tint) }
        }
        .overlay(shape.strokeBorder(highlightedOutline, lineWidth: highlighted ? 1 : 0.5))
    case .clear:
      content
        .glassEffect(interactive ? Glass.regular.tint(tint).interactive() : Glass.regular.tint(tint), in: shape)
        .overlay(shape.strokeBorder(highlightedOutline, lineWidth: highlighted ? 1 : 0.5))
    case .frosted:
      content
        .background((dark ? Color.white.opacity(0.055) : Color.white.opacity(0.62)), in: shape)
        .glassEffect(interactive ? Glass.regular.tint(tint).interactive() : Glass.regular.tint(tint), in: shape)
        .overlay(shape.strokeBorder(highlightedOutline, lineWidth: highlighted ? 1 : 0.5))
    case .solid:
      content
        .background(dark ? Color(red: 0.145, green: 0.148, blue: 0.168) : Color(red: 0.992, green: 0.992, blue: 0.996), in: shape)
        .background(tint ?? .clear, in: shape)
        .overlay(shape.strokeBorder(highlightedOutline, lineWidth: highlighted ? 1 : 0.5))
    }
  }
}

extension View {
  /// The one surface of the Flow design: glass, frosted glass or solid,
  /// as chosen under Appearance.
  public func flowSurface<S: InsettableShape>(_ shape: S, interactive: Bool = false, highlighted: Bool = false) -> some View {
    modifier(FlowSurface(shape: shape, interactive: interactive, highlighted: highlighted))
  }

  /// Card in a long scrolling list: a light, tinted fill for the card and for every surface inside it.
  public func flowListCard(cornerRadius: CGFloat = FlowMetrics.cardRadius, highlighted: Bool = false) -> some View {
    flowSurface(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous), highlighted: highlighted)
      .environment(\.flowLightSurfaces, true)
  }

  /// Card surface for grouped settings rows and model cards.
  public func flowCard(highlighted: Bool = false) -> some View {
    flowSurface(RoundedRectangle(cornerRadius: FlowMetrics.cardRadius, style: .continuous), highlighted: highlighted)
  }

  /// Rounded surface for single-row fields and standalone rows.
  public func flowPill(highlighted: Bool = false) -> some View {
    flowSurface(RoundedRectangle(cornerRadius: FlowMetrics.pillRadius, style: .continuous), highlighted: highlighted)
  }

  /// Large surface for lists, editors and tables.
  public func flowPanel() -> some View {
    flowSurface(RoundedRectangle(cornerRadius: FlowMetrics.panelRadius, style: .continuous))
  }
}

public enum FlowMetrics {
  public static let cardRadius: CGFloat = 14
  public static let pillRadius: CGFloat = 14
  public static let panelRadius: CGFloat = 16
  public static let sidebarRadius: CGFloat = 22
  public static let contentWidth: CGFloat = 680
  public static let pagePadding: CGFloat = 28
  public static let groupSpacing: CGFloat = 22
  public static let pillSpacing: CGFloat = 8
  public static let rowMinHeight: CGFloat = 44
  public static let rowInsets = EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 14)
  public static let controlWidth: CGFloat = 252
  public static let controlHeight: CGFloat = 28
  public static let valueWidth: CGFloat = 52
  public static let sliderWidth: CGFloat = controlWidth - valueWidth - 10
}
