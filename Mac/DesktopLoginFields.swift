import SwiftUI

struct DesktopLoginFields: View {
    @Bindable var model: DesktopConnectionModel
    let method: DesktopLoginMethod

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Sign in to " + (model.saved?.title ?? model.endpoint.host)).font(.title.bold())
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.endpoint.address).font(.headline)
                    if model.peerAddress != model.endpoint.address {
                        Text(model.peerAddress).foregroundStyle(.secondary)
                    }
                    if let key = model.fingerprint {
                        HostKeyView(title: model.needsFirstTrust ? "Host key" : "Trusted host key", key: key)
                        Text(model.needsFirstTrust
                             ? "Verify this key with the computer’s owner. Its physical display may turn off."
                             : "The host key matches the Mac you trusted. Its physical display may turn off.")
                    } else {
                        Text("Check the address and use a network you trust. Screen sharing traffic is unencrypted.")
                    }
                }.font(.callout).textSelection(.enabled)
                if let report = model.signInError { ErrorNotice(report: report, title: "Sign-in failed") }
                if method == .appleAccount {
                    TextField("Username", text: Binding(get: { model.username }, set: { value in
                        let previous = model.account
                        model.username = value
                        if previous != model.account { model.selectAccount(method) }
                    })).textContentType(.username)
                }
                SecureField("Password", text: $model.password).textContentType(.password)
                if method == .vncPassword { Text("Use a VNC password of 1–8 UTF-8 bytes.").font(.footnote) }
                Toggle("Save password", isOn: Binding(get: { model.savesPassword }, set: model.setPasswordPreference))
                Button(model.needsFirstTrust ? "Trust and Sign In" : "Sign In") { model.confirm(method) }
                    .keyboardShortcut(.defaultAction).accessibilityIdentifier("Sign In")
                    .disabled(!method.accepts(username: model.account, password: model.password))
            }
            .textFieldStyle(.roundedBorder).controlSize(.large)
            .padding(24).frame(maxWidth: 450)
            .frame(maxWidth: .infinity)
        }.defaultScrollAnchor(.top)
    }
}
