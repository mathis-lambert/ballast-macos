import BallastCore
import SwiftUI

// MARK: - Sign in

struct SignInView: View {
    @Bindable var model: AppModel
    @State private var server = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sign in with Ballast").font(.headline)
            Text("Enter the address of your Ballast. You approve this Mac in the browser; nothing else is shared.")
                .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("ballast.example.com", text: $server)
                .ballastField()
                .onSubmit(submit)
                .disabled(model.connection == .signingIn)
                .accessibilityLabel("Server address")
            if let error = model.signInError {
                Text(error).font(.subheadline).foregroundStyle(Theme.danger).fixedSize(
                    horizontal: false, vertical: true)
            }
            if model.connection == .signingIn {
                HStack {
                    Text("Waiting for your approval in the browser…").font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { model.cancelSignIn() }.buttonStyle(.ghost)
                }
            } else {
                Button(action: submit) {
                    Text("Continue in the browser").frame(maxWidth: .infinity)
                }
                .buttonStyle(.primary)
                .disabled(server.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .onAppear { if server.isEmpty, let current = model.account?.server { server = current.absoluteString } }
    }

    private func submit() { Task { await model.signIn(server) } }
}
