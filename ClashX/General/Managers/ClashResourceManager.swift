import AppKit
import Foundation
import CryptoKit
import Gzip

class ClashResourceManager {
    static func check() -> Bool {
        checkConfigDir()
        checkMMDB()
        return true
    }

    static func checkConfigDir() {
        var isDir: ObjCBool = true

        if !FileManager.default.fileExists(atPath: kConfigFolderPath, isDirectory: &isDir) {
            do {
                try FileManager.default.createDirectory(atPath: kConfigFolderPath, withIntermediateDirectories: true, attributes: nil)
            } catch let err {
                Logger.log("\(err.localizedDescription) \(kConfigFolderPath)")
                showCreateConfigDirFailAlert(err: err.localizedDescription)
            }
        }
    }

    private static var database: URL {
        URL(fileURLWithPath: kConfigFolderPath).appendingPathComponent("Country.mmdb")
    }

    private static var update: GeoIPUpdate?
    private static var pendingRestart = false
    private static var current: Int64 { geoIPDate(database.path.goStringBuffer()) }

    // The source timestamp is embedded in the MMDB. Never compare file mtimes.
    private static func validate(_ data: Data) throws -> Int64 {
        let temp = database.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        try data.write(to: temp, options: .withoutOverwriting)
        let candidate = geoIPDate(temp.path.goStringBuffer())
        guard candidate > 0 else { throw CocoaError(.fileReadCorruptFile) }
        return candidate
    }

    static func checkMMDB() {
        guard let url = Bundle.main.url(forResource: "Country.mmdb", withExtension: "gz") else { return }
        do {
            let data = try Data(contentsOf: url).gunzipped()
            if try validate(data) > current { try data.write(to: database, options: .atomic) }
        } catch {
            Logger.log("GeoIP: \(error.localizedDescription)", level: .error)
        }
    }

    static func showCreateConfigDirFailAlert(err: String) {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("ClashX fail to create ~/.config/clash folder. Please check privileges or manually create folder and restart ClashX." + err, comment: "")
        alert.alertStyle = .warning
        alert.addButton(withTitle: NSLocalizedString("Quit", comment: ""))
        alert.runModal()
        NSApplication.shared.terminate(nil)
    }
}

extension ClashResourceManager {
    private static func date(_ epoch: Int64) -> String {
        guard epoch > 0 else { return "无可用版本" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(epoch)))
    }

    static func updateGeoIP(customize: Bool = false) {
        if let update = update {
            update.show()
            return
        }
        if customize {
            guard let address = showCustomAlert() else { return }
            Settings.mmdbDownloadUrl = address
        }
        let address = Settings.mmdbDownloadUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let job = GeoIPUpdate(address: address.isEmpty ? Settings.defaultMmdbDownloadUrl : address)
        update = job
        job.show()
        job.start()
    }

    private static func showCustomAlert() -> String? {
        let alert = NSAlert()
        alert.messageText = "更新 GeoIP 数据库"
        alert.informativeText = "本地版本  \(date(current))\n确认下载地址后开始检查更新。"
        let inputView = NSTextField(frame: NSRect(x: 0, y: 0, width: 410, height: 24))
        inputView.placeholderString = Settings.defaultMmdbDownloadUrl
        if Settings.mmdbDownloadUrl.isEmpty {
            inputView.stringValue = Settings.defaultMmdbDownloadUrl
        } else {
            inputView.stringValue = Settings.mmdbDownloadUrl
        }
        alert.accessoryView = inputView
        alert.addButton(withTitle: NSLocalizedString("OK", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
        if alert.runModal() == .alertFirstButtonReturn {
            if inputView.stringValue.isEmpty {
                return inputView.placeholderString
            }
            return inputView.stringValue
        }
        return nil
    }
}

extension ClashResourceManager {
    // All UI and the final atomic replacement run on the main thread.
    // Cancelled attempts cannot commit a late download or affect a retry.
    private final class GeoIPUpdate: NSObject {
        private let address: String
        private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 428, height: 212),
                                    styleMask: [.titled], backing: .buffered, defer: false)
        private let title = NSTextField(labelWithString: "")
        private let detail = NSTextField(wrappingLabelWithString: "")
        private let bar = NSProgressIndicator()
        private let button = NSButton(title: "取消更新", target: nil, action: nil)
        private let retry = NSButton(title: "重试", target: nil, action: nil)
        private let session: URLSession
        private var task: URLSessionTask?
        private var timer: Timer?
        private var lastBytes: Int64 = 0
        private var lastTime: TimeInterval = 0
        private var startedAt: TimeInterval = 0
        private var finished = false
        private let maxSize: Int64 = 64_000_000

        init(address: String) {
            self.address = address
            let config = URLSessionConfiguration.ephemeral
            // TUN bypasses ClashX itself. Send only this update through its active SOCKS listener.
            if let port = TunnelManager.shared.activeSocksPort {
                config.connectionProxyDictionary = [
                    kCFNetworkProxiesSOCKSEnable as String: 1,
                    kCFNetworkProxiesSOCKSProxy as String: "127.0.0.1",
                    kCFNetworkProxiesSOCKSPort as String: port
                ]
            }
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 600
            session = URLSession(configuration: config)
            super.init()
            panel.title = "更新 GeoIP 数据库"
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.level = .floating
            panel.center()
            title.frame = NSRect(x: 24, y: 159, width: 380, height: 26)
            title.font = .systemFont(ofSize: 17, weight: .semibold)
            detail.frame = NSRect(x: 24, y: 83, width: 380, height: 70)
            detail.textColor = .secondaryLabelColor
            detail.font = .systemFont(ofSize: 13)
            bar.frame = NSRect(x: 24, y: 68, width: 380, height: 16)
            bar.style = .bar
            bar.maxValue = 1
            button.frame = NSRect(x: 302, y: 16, width: 110, height: 32)
            button.target = self
            button.action = #selector(dismiss)
            button.keyEquivalent = "\u{1b}"
            retry.frame = NSRect(x: 202, y: 16, width: 96, height: 32)
            retry.target = self
            retry.action = #selector(tryAgain)
            retry.isHidden = true
            for view: NSView in [title, detail, bar, button, retry] {
                panel.contentView?.addSubview(view)
            }
        }

        func show() {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }

        private func status(_ heading: String, _ message: String) {
            title.stringValue = heading
            detail.stringValue = message
            bar.isIndeterminate = true
            bar.startAnimation(nil)
        }

        private var retained: String {
            let version = current
            return version > 0 ? "已保留本地版本 \(date(version))。" : "本地暂无可用的数据库。"
        }

        private func finish(_ heading: String, _ message: String, failure: Bool = false) {
            guard !finished else { return }
            finished = true
            timer?.invalidate()
            task = nil
            session.invalidateAndCancel()
            bar.stopAnimation(nil)
            bar.isHidden = true
            detail.frame = NSRect(x: 24, y: 59, width: 380, height: 94)
            title.stringValue = heading
            detail.stringValue = message + (pendingRestart ? "\n请退出并重新打开 ClashX，让新数据库生效。" : "")
            retry.isHidden = !failure
            button.title = "好"
            button.keyEquivalent = "\r"
            panel.orderFrontRegardless()
        }

        private func fail(_ reason: String) {
            finish("GeoIP 更新失败", reason + "\n" + retained, failure: true)
        }

        @objc private func dismiss() {
            if !finished {
                finish("已取消更新", retained)
                return
            }
            panel.orderOut(nil)
            ClashResourceManager.update = nil
        }

        @objc private func tryAgain() {
            guard finished else { return }
            dismiss()
            ClashResourceManager.updateGeoIP()
        }

        func start() {
            status("正在检查 GeoIP 更新…", "本地版本  \(date(current))\n正在获取最新版本信息。")
            guard let url = URL(string: address), url.host != nil, ["https", "http"].contains(url.scheme) else {
                return fail("下载地址无效，请在设置中检查 GeoIP 下载地址。")
            }
            guard address == Settings.defaultMmdbDownloadUrl else {
                return download(url, digest: nil, note: "正在连接自定义下载源。")
            }
            let api = URL(string: "https://api.github.com/repos/Dreamacro/maxmind-geoip/releases/latest")!
            var request = URLRequest(url: api, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
            request.setValue("ClashX", forHTTPHeaderField: "User-Agent")
            let local = database
            task = session.dataTask(with: request) { [weak self] data, response, _ in
                let asset = (response as? HTTPURLResponse)?.statusCode == 200 ? GeoIPAsset.latest(data) : nil
                let matches = asset.map { $0.matches(local) } ?? false
                DispatchQueue.main.async {
                    guard let self = self, !self.finished else { return }
                    if matches && current > 0 {
                        self.finish("GeoIP 已是最新版本", "本地版本 \(date(current)) 与官方文件一致，无需下载。")
                    } else if let asset = asset {
                        self.download(asset.url, digest: asset.digest, note: "正在连接 GitHub。")
                    } else {
                        self.download(url, digest: nil, note: "无法获取版本信息，正在下载完整文件进行比对。")
                    }
                }
            }
            task?.resume()
        }

        private func download(_ url: URL, digest: String?, note: String) {
            status("正在下载 GeoIP 数据库…", note)
            lastTime = ProcessInfo.processInfo.systemUptime
            startedAt = lastTime
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            task = session.downloadTask(with: request) { [weak self] file, response, error in
                guard let self = self else { return }
                do {
                    if let error = error { throw error }
                    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard code == 200, let file = file else {
                        DispatchQueue.main.async { self.fail("下载源返回 HTTP \(code)，请检查地址或稍后重试。") }
                        return
                    }
                    DispatchQueue.main.async {
                        guard !self.finished else { return }
                        self.timer?.invalidate()
                        self.status("正在校验 GeoIP 数据库…", "正在检查文件完整性和数据库生成日期。")
                    }
                    let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    guard size >= 1024, size <= self.maxSize else { throw CocoaError(.fileReadCorruptFile) }
                    let data = try Data(contentsOf: file)
                    if let digest = digest, GeoIPAsset.hash(data) != digest {
                        DispatchQueue.main.async { self.fail("文件校验值与官方不符，请重新下载。") }
                        return
                    }
                    let candidate = try validate(data)
                    DispatchQueue.main.async { self.apply(data, version: candidate) }
                } catch {
                    DispatchQueue.main.async { self.fail(Self.explain(error)) }
                }
            }
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.progress() }
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
            task?.resume()
        }

        private func progress() {
            guard !finished, let task = task else { return }
            let bytes = task.countOfBytesReceived
            let total = task.countOfBytesExpectedToReceive
            if max(total, bytes) > maxSize { return fail("文件超过 64 MB，请检查下载地址。") }
            let now = ProcessInfo.processInfo.systemUptime
            guard bytes > 0 else {
                if now - startedAt >= 3 {
                    detail.stringValue = "正在等待下载源响应，已等待 \(Int(now - startedAt)) 秒。"
                }
                return
            }
            let speed = Double(bytes - lastBytes) / max(0.01, now - lastTime)
            lastBytes = bytes
            lastTime = now
            var amount = String(format: "已下载 %.2f MB", Double(bytes) / 1e6)
            if total > 0 {
                let fraction = min(1, Double(bytes) / Double(total))
                bar.isIndeterminate = false
                bar.doubleValue = fraction
                amount += String(format: " / %.2f MB    %d%%", Double(total) / 1e6, Int(fraction * 100))
            }
            let rate = speed >= 1e6 ? String(format: "%.2f MB/s", speed / 1e6) : String(format: "%.1f KB/s", speed / 1000)
            detail.stringValue = amount + "\n" + (speed > 0 ? "下载速度  \(rate)" : "正在等待下载源响应…")
        }

        private func apply(_ data: Data, version: Int64) {
            guard !finished else { return }
            let old = current
            if version < old {
                return finish("已保留较新的本地版本", "下载源为 \(date(version)) 版，\(retained)")
            }
            if version == old {
                return finish("GeoIP 已是最新版本", "本地与下载源均为 \(date(old)) 版，无需更新。")
            }
            do {
                try data.write(to: database, options: .atomic)
                pendingRestart = true
                let change = old > 0 ? "已替换旧版  \(date(old)) → \(date(version))" : "已安装 \(date(version)) 版。"
                finish("GeoIP 数据库已更新", change)
            } catch {
                fail("无法写入数据库，请检查磁盘空间和文件夹权限。")
            }
        }

        private static func explain(_ error: Error) -> String {
            switch (error as? URLError)?.code {
            case .timedOut: return "下载超时，请检查网络后重试。"
            case .notConnectedToInternet, .networkConnectionLost: return "网络已断开，请重新连接后重试。"
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: return "无法连接下载源，请检查网络或下载地址。"
            default: break
            }
            if (error as? CocoaError)?.code == .fileReadCorruptFile { return "下载的文件不是有效的 GeoIP 国家数据库。" }
            return String(error.localizedDescription.prefix(60))
        }
    }
}

private struct GeoIPAsset: Decodable {
    let name: String
    let digest: String?
    let url: URL

    private enum CodingKeys: String, CodingKey {
        case name, digest
        case url = "browser_download_url"
    }

    private struct Release: Decodable { let assets: [GeoIPAsset] }

    static func latest(_ data: Data?) -> GeoIPAsset? {
        guard let data = data, let release = try? JSONDecoder().decode(Release.self, from: data),
              let asset = release.assets.first(where: { $0.name == "Country.mmdb" }),
              asset.url.absoluteString.hasPrefix("https://github.com/Dreamacro/maxmind-geoip/releases/download/"),
              let digest = asset.digest,
              digest.range(of: "^sha256:[0-9a-f]{64}$", options: .regularExpression) != nil else { return nil }
        return asset
    }

    static func hash(_ data: Data) -> String {
        "sha256:" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func matches(_ file: URL) -> Bool {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return false }
        return Self.hash(data) == digest
    }
}
