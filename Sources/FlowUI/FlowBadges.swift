import HippoCore
import SwiftUI

/// Small status capsule matching the Flow design language.
public struct Badge: View {
  public enum Style { case positive, caution, neutral, accent }
  public let text: String
  public var systemImage: String?
  public var style: Style
  @Environment(\.flowTheme) private var theme

  public init(text: String, systemImage: String? = nil, style: Style = .neutral) {
    self.text = text
    self.systemImage = systemImage
    self.style = style
  }

  private var tint: Color {
    switch style {
    case .positive: .green
    case .caution: .orange
    case .neutral: .secondary
    case .accent: theme.accent
    }
  }

  private var textColor: Color {
    switch style {
    case .positive: FlowTheme.positiveText
    case .caution: FlowTheme.cautionText
    case .neutral: .secondary
    case .accent: theme.accentText
    }
  }

  public var body: some View {
    HStack(spacing: 4) {
      if let systemImage { Image(systemName: systemImage) }
      Text(flow: text)
    }
    .flowFont(.caption, weight: .medium)
    .lineLimit(1)
    .fixedSize()
    .padding(.horizontal, 8)
    .padding(.vertical, 3)
    .foregroundStyle(textColor)
    .background(tint.opacity(style == .neutral ? 0.12 : 0.15), in: Capsule())
  }
}
