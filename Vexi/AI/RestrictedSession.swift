import Foundation

// The session every network client uses by default. Unlike URLSession.shared it keeps no
// disk cache and no cookies (so lookup URLs holding the user's query never reach
// ~/Library/Caches), and it follows a redirect only to an allowed host over the same
// scheme. A refused redirect makes URLSession return the 3xx response itself, which each
// client turns into its host error.
enum RestrictedSession {
    static func configuration(protocolClasses: [AnyClass]? = nil) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        return configuration
    }

    static func make(allowedHosts: Set<String>, protocolClasses: [AnyClass]? = nil) -> URLSession {
        URLSession(configuration: configuration(protocolClasses: protocolClasses),
                   delegate: RedirectGuard(allowedHosts: allowedHosts), delegateQueue: nil)
    }
}

final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    let allowedHosts: Set<String>

    init(allowedHosts: Set<String>) {
        self.allowedHosts = allowedHosts
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let url = request.url
        let allowed = url?.host.map(allowedHosts.contains) == true && url?.scheme == response.url?.scheme
        completionHandler(allowed ? request : nil)
    }
}
