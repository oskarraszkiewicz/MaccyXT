import ServiceManagement

/// Shared decisions for apps that use `SMAppService.mainApp` as a login item.
/// Unknown future statuses deliberately do not trigger a registration change.
enum LoginItemSupport {
    enum Mutation: Equatable {
        case register
        case unregister
    }

    static func isRegistered(_ status: SMAppService.Status) -> Bool {
        switch status {
        case .enabled, .requiresApproval:
            true
        case .notRegistered, .notFound:
            false
        @unknown default:
            false
        }
    }

    static func mutation(desired: Bool, status: SMAppService.Status) -> Mutation? {
        switch status {
        case .enabled, .requiresApproval:
            desired ? nil : .unregister
        case .notRegistered, .notFound:
            desired ? .register : nil
        @unknown default:
            nil
        }
    }

}
