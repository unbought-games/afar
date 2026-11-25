enum BackgroundConnection: Int, CaseIterable {
    case keep = -1, immediately = 0, oneMinute = 60, fiveMinutes = 300
    var title: String {
        switch self {
        case .keep: "Keep connected"
        case .immediately: "Disconnect immediately"
        case .oneMinute: "Disconnect after 1 minute"
        case .fiveMinutes: "Disconnect after 5 minutes"
        }
    }
}
