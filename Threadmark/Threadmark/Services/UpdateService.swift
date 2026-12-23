import Foundation
#if SIGNED_UPDATES
import Sparkle
#endif

/// 本地开发包没有发布信任根，不猜测仓库地址，也不下载未经签名的安装包。
@MainActor
final class UpdateService {
    static let shared = UpdateService()
    #if SIGNED_UPDATES
    private var controller: SPUStandardUpdaterController?
    #endif

    nonisolated static func valid(feed: String, publicKey: String) -> Bool {
        guard let url = URL(string: feed), url.scheme == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil else { return false }
        return Data(base64Encoded: publicKey)?.count == 32
    }

    var available: Bool {
        #if SIGNED_UPDATES
        controller != nil
        #else
        false
        #endif
    }

    func start() {
        #if SIGNED_UPDATES
        let info = Bundle.main.infoDictionary
        guard let feed = info?["SUFeedURL"] as? String, let key = info?["SUPublicEDKey"] as? String,
              Self.valid(feed: feed, publicKey: key), controller == nil else { return }
        controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
        )
        #endif
    }

    var automatic: Bool {
        get {
            #if SIGNED_UPDATES
            controller?.updater.automaticallyChecksForUpdates ?? false
            #else
            false
            #endif
        }
        set {
            #if SIGNED_UPDATES
            controller?.updater.automaticallyChecksForUpdates = newValue
            controller?.updater.automaticallyDownloadsUpdates = newValue
            #endif
        }
    }

    func check() {
        #if SIGNED_UPDATES
        controller?.checkForUpdates(nil)
        #endif
    }
}
