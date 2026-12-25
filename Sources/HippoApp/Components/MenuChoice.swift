import SwiftUI

/// One of several choices in a menu, with the system's checkmark in front of the current one.
/// (A drawn checkmark symbol does not show: macOS hides the pictures of menu entries.)
struct MenuChoice: View {
    let title: String
    let isOn: Bool
    let choose: () -> Void

    init(_ title: String, isOn: Bool, choose: @escaping () -> Void) {
        (self.title, self.isOn, self.choose) = (title, isOn, choose)
    }

    var body: some View {
        Toggle(isOn: Binding(get: { isOn }, set: { _ in choose() })) { Text(verbatim: title) }
    }
}
