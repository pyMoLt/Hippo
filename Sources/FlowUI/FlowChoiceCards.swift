import SwiftUI

/// One large choice as a card with icon, title and description: the main decision of a page.
public struct FlowChoice<Value: Hashable>: Identifiable {
  public let value: Value
  public let title: String
  public let caption: String
  public let symbol: String
  public var id: Value { value }

  public init(_ value: Value, _ title: String, caption: String, symbol: String) {
    self.value = value
    self.title = title
    self.caption = caption
    self.symbol = symbol
  }
}

/// Two to four large cards side by side; the selected one is highlighted with the accent. When the cards do not fit in
/// one row without breaking a title, they move into a two-column grid. Cards of one row are always equally tall.
public struct FlowChoiceCards<Value: Hashable>: View {
  @Binding public var selection: Value
  public let choices: [FlowChoice<Value>]
  @Environment(\.flowTheme) private var theme

  public init(selection: Binding<Value>, choices: [FlowChoice<Value>]) {
    self._selection = selection
    self.choices = choices
  }

  public var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 10) {
        ForEach(choices) { card($0) }
      }
      .fixedSize(horizontal: false, vertical: true)
      Grid(horizontalSpacing: 10, verticalSpacing: 10) {
        ForEach(Array(stride(from: 0, to: choices.count, by: 2)), id: \.self) { i in
          GridRow {
            if i + 1 < choices.count {
              card(choices[i])
              card(choices[i + 1])
            } else {
              // An odd last card spans both columns instead of leaving a hole.
              card(choices[i]).gridCellColumns(2)
            }
          }
        }
      }
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func card(_ choice: FlowChoice<Value>) -> some View {
    let selected = choice.value == selection
    return Button {
      withAnimation(theme.animation(.smooth(duration: 0.24))) { selection = choice.value }
    } label: {
      HStack(alignment: .top, spacing: 10) {
        Image(systemName: choice.symbol)
          .flowFont(size: 15, weight: .semibold)
          .foregroundStyle(selected ? Color.white : theme.accentText)
          .frame(width: 32 * theme.textScale, height: 32 * theme.textScale)
          .background(selected ? AnyShapeStyle(theme.accent) : AnyShapeStyle(theme.accent.opacity(0.14)),
                      in: .rect(cornerRadius: 9, style: .continuous))
        VStack(alignment: .leading, spacing: 2) {
          // A title never wraps inside a word: it keeps its width, and the row falls back to the grid.
          Text(flow: choice.title)
            .flowFont(.headline)
            .foregroundStyle(.primary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
          // Captions wrap; their ideal width only decides whether the row fits.
          Text(flow: choice.caption)
            .flowFont(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.leading)
            .frame(idealWidth: 96 * theme.textScale, alignment: .leading)
        }
        Spacer(minLength: 0)
      }
      .padding(12)
      // Fill the row's height: every card in a row is as tall as the tallest.
      .frame(maxWidth: .infinity, minHeight: 56 * theme.textScale, maxHeight: .infinity, alignment: .topLeading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .flowCard(highlighted: selected)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
  }
}

/// Single-row horizontal pill selector for primary mode choices across Settings.
/// Fills the card evenly when all labels fit side by side, and falls back to a
/// smooth horizontal scroll bar on narrow windows or large text scales so labels
/// never truncate or wrap into uneven rows.
public struct FlowModeStrip<Value: Hashable>: View {
  @Binding public var selection: Value
  public let choices: [FlowChoice<Value>]
  @Namespace private var selectionNamespace
  @Environment(\.flowTheme) private var theme
  @Environment(\.isEnabled) private var isEnabled

  public init(selection: Binding<Value>, choices: [FlowChoice<Value>]) {
    self._selection = selection
    self.choices = choices
  }

  public var body: some View {
    ViewThatFits(in: .horizontal) {
      stripTrack(equalWidth: true)
      ScrollView(.horizontal, showsIndicators: false) {
        stripTrack(equalWidth: false)
      }
      .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .opacity(isEnabled ? 1 : 0.5)
  }

  private func stripTrack(equalWidth: Bool) -> some View {
    let scale = max(1, theme.textScale)
    return HStack(spacing: 3) {
      ForEach(choices) { choice in
        let isSelected = (choice.value == selection)
        Button {
          withAnimation(theme.animation(.smooth(duration: 0.24))) {
            selection = choice.value
          }
        } label: {
          HStack(spacing: 6) {
            Image(systemName: choice.symbol)
              .flowFont(.callout, weight: .semibold)
              .foregroundStyle(isSelected ? Color.white : theme.accentText)
            Text(flow: choice.title)
              .flowFont(.callout, weight: isSelected ? .semibold : .medium)
              .foregroundStyle(isSelected ? Color.white : Color.primary)
              .lineLimit(1)
              .fixedSize(horizontal: true, vertical: false)
          }
          .padding(.horizontal, 12)
          .frame(maxWidth: equalWidth ? .infinity : nil)
          .frame(height: 34 * scale)
          .background {
            if isSelected {
              Capsule()
                .fill(theme.accent)
                .matchedGeometryEffect(id: "flowModeStripSelection", in: selectionNamespace)
            }
          }
          .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(choice.caption.flowLocalized)
        .accessibilityLabel(choice.title.flowLocalized)
        .accessibilityValue(choice.caption.flowLocalized)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
      }
    }
    .padding(3)
    .background(Color.primary.opacity(0.06), in: Capsule())
    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
  }
}
