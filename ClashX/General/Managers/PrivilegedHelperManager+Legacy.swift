import Cocoa
import CryptoKit

extension PrivilegedHelperManager {
    // Use the existing administrator prompt. The installed daemon never
    // accepts a path, a command, or a configuration file from an XPC client.
    func legacyInstallHelper() throws {
        let name = Self.machServiceName
        let app = Bundle.main.bundleURL
        let helper = app.appendingPathComponent("Contents/Library/LaunchServices/" + name)
        let core = app.appendingPathComponent("Contents/Helpers/sing-box")
        func digest(_ url: URL) throws -> String {
            let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
            return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        }
        let hash = try digest(helper)
        let coreHash = try digest(core)
        let path = app.path.replacingOccurrences(of: "'", with: "'\\''")
        let script = """
        set -eu
        export PATH=/usr/bin:/bin:/usr/sbin:/sbin
        app='\(path)'
        dir=/Library/PrivilegedHelperTools
        plist=/Library/LaunchDaemons/\(name).plist
        mkdir -p "$dir"
        tmp=$(mktemp -d "$dir/ClashX.XXXXXXXX")
        trap 'rm -rf "$tmp"' EXIT
        install -o root -g wheel -m 755 "$app/Contents/Library/LaunchServices/\(name)" "$tmp/helper"
        install -o root -g wheel -m 755 "$app/Contents/Helpers/sing-box" "$tmp/core"
        test "$(shasum -a 256 "$tmp/helper" | cut -d' ' -f1)" = "\(hash)"
        test "$(shasum -a 256 "$tmp/core" | cut -d' ' -f1)" = "\(coreHash)"
        requirement=""
        for arch in arm64 x86_64; do
            hash=$(codesign -d --verbose=4 --arch "$arch" "$app" 2>&1 | sed -n 's/^CDHash=//p')
            if [ -z "$hash" ]; then continue; fi
            echo "$hash" | grep -Eq '^[0-9a-f]{40}$'
            if [ -n "$requirement" ]; then requirement="$requirement or "; fi
            requirement="$requirement"cdhash' H"'$hash'"'
        done
        test -n "$requirement"
        cat > "$tmp/service" <<PLIST
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>
        <key>Label</key><string>\(name)</string>
        <key>AssociatedBundleIdentifiers</key><array><string>com.west2online.ClashX</string></array>
        <key>MachServices</key><dict><key>\(name)</key><true/></dict>
        <key>EnvironmentVariables</key><dict><key>CLASHX_CLIENT_REQUIREMENT</key><string>$requirement</string></dict>
        <key>ProgramArguments</key><array><string>$dir/\(name)</string></array>
        </dict></plist>
        PLIST
        plutil -lint "$tmp/service"
        launchctl bootout system/\(name) 2>/dev/null || true
        mv -f "$tmp/core" "$dir/com.west2online.ClashX.sing-box"
        mv -f "$tmp/helper" "$dir/\(name)"
        install -o root -g wheel -m 644 "$tmp/service" "$plist"
        launchctl bootstrap system "$plist"
        """
        try runScriptWithRootPermission(script)
        resetConnection()
    }

    private func runScriptWithRootPermission(_ script: String) throws {
        let escaped = script.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let source = "do shell script \"\(escaped)\" with administrator privileges"
        var error: NSDictionary?
        guard NSAppleScript(source: source)?.executeAndReturnError(&error) != nil else {
            let reason = error?[NSAppleScript.errorMessage] as? String ?? "请确认已授权安装辅助程序。"
            throw NSError(domain: "ClashX", code: 1, userInfo: [NSLocalizedDescriptionKey: reason])
        }
    }

    func removeInstallHelper() {
        let name = Self.machServiceName
        try? runScriptWithRootPermission("""
        /bin/launchctl bootout system/\(name) || true
        /bin/rm -f /Library/LaunchDaemons/\(name).plist /Library/PrivilegedHelperTools/\(name) /Library/PrivilegedHelperTools/com.west2online.ClashX.sing-box
        """)
        resetConnection()
    }
}
