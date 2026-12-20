import AppKit
import Foundation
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

    private static var updating = false
    private static var pendingRestart = false
    private static var current: Int64 { geoIPDate(database.path.goStringBuffer()) }

    // The source timestamp is embedded in the MMDB. Never compare file mtimes.
    private static func install(_ data: Data) throws -> Int64 {
        let temp = database.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        try data.write(to: temp, options: .withoutOverwriting)
        let candidate = geoIPDate(temp.path.goStringBuffer())
        guard candidate > 0 else { throw CocoaError(.fileReadCorruptFile) }
        if candidate > current {
            try data.write(to: database, options: .atomic)
        }
        return candidate
    }

    static func checkMMDB() {
        guard let url = Bundle.main.url(forResource: "Country.mmdb", withExtension: "gz") else { return }
        do {
            _ = try install(Data(contentsOf: url).gunzipped())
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

    private static func report(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail + (pendingRestart ? "\n请退出并重新打开 ClashX，让新数据库生效。" : "")
        alert.runModal()
    }

    static func updateGeoIP() {
        guard !updating else { return report("正在更新 GeoIP", "请稍候，下载完成后会显示结果。") }
        guard let address = showCustomAlert() else { return }
        let old = current
        let retained = old > 0 ? "已保留本地版本 \(date(old))。" : "本地暂时没有可用的数据库。"
        guard let url = URL(string: address), url.host != nil, ["http", "https"].contains(url.scheme) else {
            return report("GeoIP 更新失败", "请检查下载地址。\n" + retained)
        }
        updating = true
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        URLSession.shared.downloadTask(with: request) { file, response, error in
            let title: String
            let message: String
            var changed = false
            do {
                if let error = error { throw error }
                guard let http = response as? HTTPURLResponse, http.statusCode == 200, let file = file,
                      let bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                      (1024...64_000_000).contains(bytes) else { throw URLError(.badServerResponse) }
                let new = try install(Data(contentsOf: file))
                if new > old {
                    changed = true
                    title = "GeoIP 数据库已更新"
                    message = old > 0 ? "已替换旧版  \(date(old)) → \(date(new))" : "已安装 \(date(new)) 版。"
                } else if new == old {
                    title = "GeoIP 已是最新版本"
                    message = "本地与下载源均为 \(date(old)) 版，无需更新。"
                } else {
                    title = "已保留更新的本地 GeoIP 数据库"
                    message = "下载源为 \(date(new)) 版，\(retained)"
                }
            } catch {
                title = "GeoIP 更新失败"
                let reason = (error as? CocoaError)?.code == .fileReadCorruptFile
                    ? "下载的文件不是有效的 GeoIP 国家数据库。" : error.localizedDescription
                message = reason + "\n" + retained
            }
            DispatchQueue.main.async {
                updating = false
                if changed { pendingRestart = true }
                report(title, message)
            }
        }.resume()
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
            Settings.mmdbDownloadUrl = inputView.stringValue
            return inputView.stringValue
        }
        return nil
    }
}
