import WiFiAware

let kWAServiceName = "_aviocrossload._tcp"

@available(iOS 26, *)
extension WAPublishableService {
    static var repro: WAPublishableService {
        guard let svc = allServices[kWAServiceName] else {
            preconditionFailure("'\(kWAServiceName)' not found in Info.plist WiFiAwareServices.")
        }
        return svc
    }
}

@available(iOS 26, *)
extension WASubscribableService {
    static var repro: WASubscribableService {
        guard let svc = allServices[kWAServiceName] else {
            preconditionFailure("'\(kWAServiceName)' not found in Info.plist WiFiAwareServices.")
        }
        return svc
    }
}
