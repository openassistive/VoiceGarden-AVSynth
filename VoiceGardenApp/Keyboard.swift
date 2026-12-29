import SwiftUI

/// Puts a "Done" button above the keyboard, so a text field can be left.
///
/// iOS has no way out of a text field otherwise, and the Mac has its own.
struct DoneAboveKeyboard: ViewModifier {
    let focused: FocusState<Bool>.Binding

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focused.wrappedValue = false }
                }
            }
            .scrollDismissesKeyboard(.interactively)
        #else
        content
        #endif
    }
}

extension View {
    /// Adds a "Done" button above the keyboard on iOS.
    func doneAboveKeyboard(_ focused: FocusState<Bool>.Binding) -> some View {
        modifier(DoneAboveKeyboard(focused: focused))
    }
}
