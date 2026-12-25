import FlowUI
import HippoCore
import SwiftUI

// Rows for model parameters. Each one offers "server default": then Hippo sends nothing and the server decides.

/// Thinking: like somewhere else, server default, on, off.
struct ThinkingRow: View {
    @Binding var value: LLMChoice<Bool>?
    /// Name of the choice for nil; without it nil is not offered.
    var inherited: String?
    var caption: String?
    var width: CGFloat

    private enum Mode: Hashable { case inherited, server, on, off }

    var body: some View {
        FlowRow("Denken", caption: caption) {
            FlowPicker(selection: Binding(get: {
                switch value {
                case nil: return inherited == nil ? .server : .inherited
                case .server: return .server
                case .own(let isOn): return isOn ? .on : .off
                }
            }, set: { mode in
                switch mode {
                case .inherited: value = nil
                case .server: value = .server
                case .on: value = true
                case .off: value = false
                }
            }), options: (inherited.map { [FlowOption(Mode.inherited, $0)] } ?? []) + [FlowOption(.server, "Server-Standard"), FlowOption(.on, "An"), FlowOption(.off, "Aus")], width: width)
        }
    }
}

/// A number: like somewhere else, server default, or an own value with its slider or stepper below.
struct NumberRow<Value: Codable & Equatable & Sendable, Editor: View>: View {
    let title: String
    var caption: String?
    @Binding var value: LLMChoice<Value>?
    var inherited: String?
    /// Where an own value starts.
    let start: Value
    var width: CGFloat
    @ViewBuilder let editor: (Binding<Value>) -> Editor

    private enum Mode: Hashable { case inherited, server, own }

    var body: some View {
        FlowRow(title, caption: caption) {
            FlowPicker(selection: Binding(get: {
                switch value {
                case nil: return inherited == nil ? .server : .inherited
                case .server: return .server
                case .own: return .own
                }
            }, set: { mode in
                switch mode {
                case .inherited: value = nil
                case .server: value = .server
                case .own: value = .own(value?.value ?? start)
                }
            }), options: (inherited.map { [FlowOption(Mode.inherited, $0)] } ?? []) + [FlowOption(.server, "Server-Standard"), FlowOption(.own, "Eigener Wert")], width: width)
        }
        if case .own(let own) = value {
            editor(Binding(get: { own }, set: { value = .own($0) }))
        }
    }
}

struct TemperatureRow: View {
    @Binding var value: LLMChoice<Double>?
    var inherited: String?
    var width: CGFloat

    var body: some View {
        NumberRow(title: "Temperatur", caption: "Niedrig = sachlich und wiederholbar", value: $value, inherited: inherited, start: 0.3, width: width) { own in
            FlowSliderRow(title: "Wert", valueText: String(format: "%.2f", own.wrappedValue), value: own, range: 0...2, step: 0.05)
        }
    }
}

struct LengthRow: View {
    @Binding var value: LLMChoice<Int>?
    var inherited: String?
    var caption = "Höchstens so viele Token je Antwort"
    var width: CGFloat

    var body: some View {
        NumberRow(title: "Maximale Länge", caption: caption, value: $value, inherited: inherited, start: 4096, width: width) { own in
            FlowStepperRow(title: "Token", valueText: "\(own.wrappedValue)", value: own, range: 256...32_768, step: 256)
        }
    }
}

/// Room for thinking on top of the length.
struct ThinkingReserveRow: View {
    @Binding var tokens: Int

    var body: some View {
        FlowStepperRow(title: "Reserve fürs Denken", caption: "Token zusätzlich zur Länge, sobald das Modell denken darf",
                       valueText: tokens == 0 ? "Keine".flowLocalized : "\(tokens)", value: $tokens, range: 0...65_536, step: 2048)
    }
}

extension Binding {
    /// A parameter that is always set, for rows that also know "like somewhere else".
    func optional() -> Binding<Value?> {
        Binding<Value?>(get: { wrappedValue }, set: { if let new = $0 { wrappedValue = new } })
    }

    /// A value that is not sent when it is nil.
    func choice<Number: Codable & Equatable & Sendable>() -> Binding<LLMChoice<Number>?> where Value == Number? {
        Binding<LLMChoice<Number>?>(get: { wrappedValue.map { .own($0) } ?? .server }, set: { wrappedValue = $0?.value })
    }
}
