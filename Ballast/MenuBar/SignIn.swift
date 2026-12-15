import BallastCore
import SwiftUI

// MARK: - Sign in

/// Sign in to the hosted Ballast in one click; another server (development, testing) stays one discreet link away.
struct SignInView: View {
    @Bindable var model: AppModel
    @State private var server = ""
    @State private var otherServer = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sign in to Ballast").font(.headline)
            Text("You approve this Mac in the browser; nothing else is shared.")
                .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if otherServer {
                TextField("ballast.example.com", text: $server)
                    .ballastField()
                    .onSubmit(submit)
                    .disabled(model.connection == .signingIn)
                    .accessibilityLabel("Server address")
            }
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
                .disabled(otherServer && server.trimmingCharacters(in: .whitespaces).isEmpty)
                Button(otherServer ? "Use the Ballast service" : "Use another server") {
                    otherServer.toggle()
                    model.signInError = nil
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
            }
        }
        .onAppear {
            // Signed in elsewhere before: show that server, so "sign in again" goes back to it.
            if server.isEmpty, let current = model.account?.server, current != AppModel.defaultServer {
                server = current.absoluteString
                otherServer = true
            }
        }
    }

    private func submit() {
        Task {
            if otherServer {
                await model.signIn(server)
            } else {
                await model.signIn(AppModel.defaultServer.absoluteString)
            }
        }
    }
}

/// The tokens were refused (access revoked, account suspended): signed out, with what waits kept on this Mac.
struct ExpiredNotice: View {
    let model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "person.crop.circle.badge.exclamationmark").foregroundStyle(Theme.danger)
                VStack(alignment: .leading, spacing: 2) {
                    Text("You’re signed out").font(.headline)
                    Text(
                        model.pending > 0
                            ? String(localized: "\(model.pending) changes wait on this Mac until you sign in again.")
                            : String(localized: "Your sessions stay on this Mac until you sign in again.")
                    )
                    .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Button("Sign in again") { Task { await model.signIn() } }
                .buttonStyle(.outline)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .card(padding: 12)
    }
}

/// The workspace is read-only (its plan ended): edits are kept and sent once access is back.
struct ReadOnlyNotice: View {
    let model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lock.circle").foregroundStyle(Theme.warning)
                Text("Your Ballast access ended: sessions are kept on this Mac and sent once it’s back.")
                    .font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            Button("Open account settings") { model.openAccountSettings() }
                .buttonStyle(.outline)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .card(padding: 12)
    }
}

/// When a trial or a grace period ends, one discreet line ("Trial until 31 December"); nil otherwise.
func accessEnd(_ info: AccountInfo?) -> String? {
    guard let info, let end = info.access.endsAt else { return nil }
    let day = end.formatted(date: .long, time: .omitted)
    switch info.access.kind {
    case "trial": return String(localized: "Trial until \(day)")
    case "grace": return String(localized: "Grace period until \(day)")
    default: return nil
    }
}

/// The access the workspace has, for Settings.
func accessLabel(_ info: AccountInfo) -> String {
    switch info.access.kind {
    case "offered": String(localized: "Offered")
    case "trial": accessEnd(info) ?? String(localized: "Trial")
    case "paid": String(localized: "Subscribed")
    case "grace": accessEnd(info) ?? String(localized: "Grace period")
    case "read_only": String(localized: "Read-only")
    default: info.access.writable ? String(localized: "Active") : String(localized: "Read-only")
    }
}
