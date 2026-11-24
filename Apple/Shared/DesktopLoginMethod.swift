enum DesktopLoginMethod {
    case appleAccount
    case vncPassword

    func accepts(username: String, password: String) -> Bool {
        guard !password.utf8.contains(0) else { return false }
        switch self {
        case .appleAccount: return !username.isEmpty && !password.isEmpty
        case .vncPassword: return (1...8).contains(password.utf8.count)
        }
    }
}
