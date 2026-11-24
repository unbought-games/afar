import SwiftUI

extension DesktopLoginMethod {
    var title: String {
        switch self {
        case .appleAccount: "Confirm Mac"
        case .vncPassword: "Confirm VNC desktop"
        }
    }
}

struct DesktopLoginFields: View {
    let method: DesktopLoginMethod
    @Binding var username: String
    @Binding var password: String

    var body: some View {
        switch method {
        case .appleAccount:
            TextField("Mac username", text: $username).textContentType(.username)
            SecureField("Mac password", text: $password).textContentType(.password)
        case .vncPassword:
            Text("Use a VNC password of 1–8 UTF-8 bytes. Screen and input privacy depend on the outer connection.")
                .font(.footnote)
            SecureField("VNC password", text: $password).textContentType(.password)
        }
    }
}
