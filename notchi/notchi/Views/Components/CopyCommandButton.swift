import SwiftUI

/// Puts a terminal command on the clipboard, and says so.
struct CopyCommandButton: View {
    let command: String
    @State private var copied = false

    var body: some View {
        Button(copied ? "Copied" : "Copy Command") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
            copied = true
        }
        .buttonStyle(SetupButtonStyle())
    }
}
