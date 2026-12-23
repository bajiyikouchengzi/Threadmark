import Combine
import Foundation
#if SIGNED_UPDATES
import Sparkle
#endif

/// 只有带公钥和 HTTPS 更新源的发布包才启动 Sparkle。
@MainActor
final class UpdateService: ObservableObject {
    static let shared = UpdateService()
    @Published private(set) var available = false
    @Published private(set) var canCheck = false
    @Published private(set) var automatic = false
    @Published private(set) var downloads = false

    #if SIGNED_UPDATES
    private var controller: SPUStandardUpdaterController?
    #endif

    nonisolated static func valid(feed: String, publicKey: String) -> Bool {
        guard let url = URL(string: feed), url.scheme == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil else { return false }
        return Data(base64Encoded: publicKey)?.count == 32
    }

    func start() {
        #if SIGNED_UPDATES
        let info = Bundle.main.infoDictionary
        guard let feed = info?["SUFeedURL"] as? String, let key = info?["SUPublicEDKey"] as? String,
              Self.valid(feed: feed, publicKey: key), controller == nil else { return }
        let service = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
        )
        controller = service
        // 设置页和应用菜单共享 Sparkle 的真实状态，保留用户之前的选择。
        service.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        service.updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$automatic)
        service.updater.publisher(for: \.automaticallyDownloadsUpdates).assign(to: &$downloads)
        available = true
        #endif
    }

    func setAutomatic(_ enabled: Bool) {
        #if SIGNED_UPDATES
        controller?.updater.automaticallyChecksForUpdates = enabled
        #endif
    }

    func setDownloads(_ enabled: Bool) {
        #if SIGNED_UPDATES
        controller?.updater.automaticallyDownloadsUpdates = enabled
        #endif
    }

    func check() {
        #if SIGNED_UPDATES
        guard canCheck else { return }
        controller?.checkForUpdates(nil)
        #endif
    }
}
