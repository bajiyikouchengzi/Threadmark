import Foundation
import Combine

@MainActor
final class PriceLibrary: ObservableObject {
    static let endpoint = URL(string: "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json")!
    @Published private(set) var catalog: PriceCatalog
    @Published private(set) var isUpdating = false
    @Published private(set) var message: String?
    @Published private(set) var failed = false
    private let cacheURL: URL

    init(cacheURL: URL = AppPaths.supportRoot.appendingPathComponent("LiteLLM-prices.plist")) {
        self.cacheURL = cacheURL
        catalog = (try? PriceCatalog.load(cacheURL))?.upgradingLegacyTiers(from: .bundled) ?? .bundled
    }

    /// 仅响应手动操作。使用固定地址下载整份公开价格表，不传递会话或模型列表。
    func update(from localFile: URL? = nil) async {
        guard !isUpdating else { return }
        isUpdating = true
        message = nil
        failed = false
        defer { isUpdating = false }

        do {
            let file: URL
            if let localFile {
                file = localFile
            } else {
                let configuration = URLSessionConfiguration.ephemeral
                configuration.httpShouldSetCookies = false
                configuration.urlCredentialStorage = nil
                configuration.timeoutIntervalForRequest = 25
                configuration.timeoutIntervalForResource = 60
                let session = URLSession(configuration: configuration)
                defer { session.finishTasksAndInvalidate() }
                let (download, response) = try await session.download(from: Self.endpoint)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    try? FileManager.default.removeItem(at: download)
                    throw PriceCatalog.CatalogError.http((response as? HTTPURLResponse)?.statusCode ?? 0)
                }
                file = download
            }
            defer {
                if localFile == nil { try? FileManager.default.removeItem(at: file) }
            }
            let destination = cacheURL
            let source: PriceCatalog.Source = localFile == nil ? .github : .imported
            let newBook = try await Task.detached(priority: .userInitiated) {
                let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= PriceCatalog.maxSize else { throw PriceCatalog.CatalogError.tooLarge }
                let data = try Data(contentsOf: file, options: .mappedIfSafe)
                let book = try PriceCatalog.parse(data, source: source)
                // 先验证，再原子替换；写入失败时内存与磁盘均保留旧版本。
                try book.write(to: destination)
                return book
            }.value
            catalog = newBook
            message = "价格库已更新，历史估算已重新计算。"
        } catch {
            failed = true
            message = "\(error.localizedDescription) 已保留原价格库。"
        }
    }

    func restoreBundled() {
        guard !isUpdating else { return }
        do {
            guard !PriceCatalog.bundled.rates.isEmpty else { throw PriceCatalog.CatalogError.invalid }
            if FileManager.default.fileExists(atPath: cacheURL.path) {
                try FileManager.default.removeItem(at: cacheURL)
            }
            catalog = .bundled
            failed = false
            message = "已恢复随应用附带的价格库。"
        } catch {
            failed = true
            message = error.localizedDescription
        }
    }
}
