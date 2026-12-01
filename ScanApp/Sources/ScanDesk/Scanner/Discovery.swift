import Foundation

/// Finds an Epson scanner on the local network with Bonjour (the eSCL
/// `_uscan._tcp` service that the ES-C320W advertises) and returns its host name.
@MainActor
final class ScannerDiscovery: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    private let browser = NetServiceBrowser()
    private var services: [NetService] = []
    private var continuation: CheckedContinuation<String?, Never>?

    static func find(timeout: TimeInterval = 5) async -> String? {
        let d = ScannerDiscovery()
        return await d.run(timeout: timeout)
    }

    private func run(timeout: TimeInterval) async -> String? {
        await withCheckedContinuation { c in
            continuation = c
            browser.delegate = self
            browser.searchForServices(ofType: "_uscan._tcp.", inDomain: "local.")
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.finish(nil) }
        }
    }

    private func finish(_ host: String?) {
        guard let c = continuation else { return }
        continuation = nil
        browser.stop()
        services.forEach { $0.stop() }
        c.resume(returning: host)
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        MainActor.assumeIsolated {
            guard service.name.localizedCaseInsensitiveContains("EPSON") else { return }
            services.append(service)
            service.delegate = self
            service.resolve(withTimeout: 5)
        }
    }

    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        MainActor.assumeIsolated { finish(sender.hostName) }
    }
}
