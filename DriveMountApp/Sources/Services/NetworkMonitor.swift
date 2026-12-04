import Combine
import Foundation
import Network

/// Observes Wi-Fi vs. Cellular / Low Data Mode status so CryptPlayer can
/// automatically reduce prefetching and skip grid thumbnails on cellular networks.
@MainActor
final class NetworkMonitor: ObservableObject {
    static let shared = NetworkMonitor()

    @Published private(set) var isCellularOrConstrained: Bool = false

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.cryptplayer.networkmonitor", qos: .utility)

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let constrained = path.isExpensive || path.isConstrained || path.usesInterfaceType(.cellular)
            Task { @MainActor in
                self?.isCellularOrConstrained = constrained
            }
        }
        monitor.start(queue: queue)
    }

    var shouldSaveData: Bool {
        SecurityPreferences.shared.cellularDataSaverEnabled && isCellularOrConstrained
    }
}
