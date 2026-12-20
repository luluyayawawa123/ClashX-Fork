//
//  SystemProxyManager.swift
//  ClashX
//
//  Created by yichengchen on 2019/8/17.
//  Copyright © 2019 west2online. All rights reserved.
//

import AppKit
import ServiceManagement

class SystemProxyManager: NSObject {
    static let shared = SystemProxyManager()

    private var savedProxyInfo: [String: Any] {
        get {
            return UserDefaults.standard.dictionary(forKey: "kSavedProxyInfo") ?? [:]
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "kSavedProxyInfo")
        }
    }

    private var helper: ProxyConfigRemoteProcessProtocol? {
        PrivilegedHelperManager.shared.helper()
    }

    func saveProxy() {
        guard !Settings.disableRestoreProxy else { return }
        Logger.log("saveProxy", level: .debug)
        helper?.getCurrentProxySetting { [weak self] info in
            Logger.log("saveProxy done", level: .debug)
            if let info = info as? [String: Any] {
                self?.savedProxyInfo = info
            }
        }
    }

    func enableProxy() {
        let port = ConfigManager.shared.currentConfig?.usedHttpPort ?? 0
        let socketPort = ConfigManager.shared.currentConfig?.usedSocksPort ?? 0
        enableProxy(port: port, socksPort: socketPort)
    }

    func enableProxy(port: Int, socksPort: Int) {
        guard !TunnelManager.shared.busyOrActive else { return }
        guard port > 0 && socksPort > 0 else {
            Logger.log("enableProxy fail: \(port) \(socksPort)", level: .error)
            return
        }
        if SSIDSuspendTool.shared.shouldSuspend() {
            Logger.log("not enableProxy due to ssid in disabled list", level: .info)
            return
        }
        Logger.log("enableProxy", level: .debug)
        helper?.enableProxy(withPort: Int32(port),
                            socksPort: Int32(socksPort),
                            pac: nil,
                            filterInterface: Settings.filterInterface,
                            ignoreList: Settings.proxyIgnoreList,
                            error: { error in
                                if let error = error {
                                    Logger.log("enableProxy \(error)", level: .error)
                                }
                            })
    }

    func disableProxy(forceDisable: Bool = false, complete: (() -> Void)? = nil) {
        let port = ConfigManager.shared.currentConfig?.usedHttpPort ?? 0
        let socketPort = ConfigManager.shared.currentConfig?.usedSocksPort ?? 0
        SystemProxyManager.shared.disableProxy(port: port, socksPort: socketPort, forceDisable: forceDisable) { _ in complete?() }
    }

    func disableProxy(port: Int, socksPort: Int, forceDisable: Bool = false, complete: ((String?) -> Void)? = nil) {
        let reply: (String?) -> Void = { error in
            if let error = error { Logger.log("disableProxy \(error)", level: .error) }
            complete?(error)
        }
        guard let proxy = PrivilegedHelperManager.shared.helper(failture: { reply("辅助程序连接中断。") }) else {
            return reply("无法连接辅助程序。")
        }
        if Settings.disableRestoreProxy || forceDisable {
            proxy.disableProxy(withFilterInterface: Settings.filterInterface, reply: reply)
        } else {
            proxy.restoreProxy(withCurrentPort: Int32(port), socksPort: Int32(socksPort), info: savedProxyInfo,
                               filterInterface: Settings.filterInterface, error: reply)
        }
    }
}

// Retaining a separate XPC connection gives the helper a lifetime signal even
// when ClashX crashes. Only the helper creates or tears down a utun device.
final class TunnelManager {
    static let shared = TunnelManager()
    private var connection: NSXPCConnection?
    private var port = 0
    private var changing = false
    private var quitting = false
    private var releasingProxy = false
    private let preference = "ClashX.TUN"
    var busyOrActive: Bool { changing || connection != nil }
    var active: Bool { port > 0 }
    var activeSocksPort: Int? { active ? port : nil }
    var onChange: (() -> Void)?
    var ready: Bool { PrivilegedHelperManager.shared.isHelperCheckFinished.value && RemoteControlManager.selectConfig == nil }

    func reconcile() {
        guard !changing, !quitting else { return }
        guard ready else {
            if active { stop() }
            return
        }
        guard let config = ConfigManager.shared.currentConfig else { return }
        if active {
            if port != config.usedSocksPort { stop { self.start() } }
        } else if UserDefaults.standard.bool(forKey: preference),
                  !ConfigManager.shared.proxyPortAutoSet, RemoteControlManager.Recorder.selected.isEmpty {
            start()
        }
    }

    func updateInterface() {
        guard busyOrActive, let name = NetworkChangeNotifier.getPrimaryInterface(),
              !name.hasPrefix("utun") else { return }
        clashTunInterface(name.goStringBuffer())
    }

    func start() {
        guard !busyOrActive, !quitting else { return }
        guard ready, let value = ConfigManager.shared.currentConfig?.usedSocksPort,
              (1...65535).contains(value) else {
            return finish("请确认辅助程序已安装、本地配置已启用 SOCKS 或混合端口。")
        }
        guard let name = NetworkChangeNotifier.getPrimaryInterface(), !name.hasPrefix("utun") else {
            return finish("请检查网络连接，并先关闭其他 VPN。")
        }
        changing = true
        onChange?()
        let link = NSXPCConnection(machServiceName: PrivilegedHelperManager.machServiceName, options: .privileged)
        connection = link
        link.remoteObjectInterface = NSXPCInterface(with: ProxyConfigRemoteProcessProtocol.self)
        let lost: () -> Void = { [weak link] in
            DispatchQueue.main.async {
                guard let link = link, self.connection === link else { return }
                self.finish("辅助程序或 TUN 进程已退出，请重新启用。")
            }
        }
        link.interruptionHandler = lost
        link.invalidationHandler = lost
        link.resume()
        DispatchQueue.main.asyncAfter(deadline: .now() + 22) {
            if self.connection === link && self.changing && !self.active {
                self.finish("启动超时，请检查辅助程序和本地代理端口。")
            }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = checkTunnelPort(Int32(value)) == 1
            DispatchQueue.main.async {
                guard self.connection === link else { return }
                guard ok else { return self.finish("本地 SOCKS 端口 \(value) 无响应或需要认证，未启用 TUN。") }
                guard self.ready else { return self.finish(nil) }
                self.updateInterface()
                guard let proxy = link.remoteObjectProxyWithErrorHandler({ _ in lost() }) as? ProxyConfigRemoteProcessProtocol else {
                    return lost()
                }
                proxy.startTunnel(Int32(value)) { error in
                    DispatchQueue.main.async {
                        guard self.connection === link else { return }
                        if let error = error { return self.finish(error) }
                        guard self.ready, ConfigManager.shared.currentConfig?.usedSocksPort == value else {
                            return self.finish("本地配置已变更，请重新启用 TUN。")
                        }
                        // Keep the previous mode working until TUN is ready.
                        let complete: (String?) -> Void = { failure in
                            DispatchQueue.main.async {
                                guard self.connection === link, self.changing else { return }
                                if let failure = failure { return self.finish(failure) }
                                self.releasingProxy = false
                                self.port = value
                                self.changing = false
                                UserDefaults.standard.set(true, forKey: self.preference)
                                if ConfigManager.shared.proxyPortAutoSet {
                                    ConfigManager.shared.proxyPortAutoSet = false
                                    ConfigManager.shared.isProxySetByOtherVariable.accept(false)
                                }
                                self.onChange?()
                                self.reconcile()
                            }
                        }
                        if ConfigManager.shared.proxyPortAutoSet {
                            self.releasingProxy = true
                            SystemProxyManager.shared.disableProxy(port: ConfigManager.shared.currentConfig?.usedHttpPort ?? 0,
                                                                   socksPort: value, complete: complete)
                        } else {
                            complete(nil)
                        }
                    }
                }
            }
        }
    }

    func stop(_ then: (() -> Void)? = nil) {
        guard !changing, let link = connection else { return }
        changing = true
        onChange?()
        let failure = {
            DispatchQueue.main.async {
                if self.connection === link { self.finish("辅助程序没有确认停止，请检查网络设置。") }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: failure)
        guard let proxy = link.remoteObjectProxyWithErrorHandler({ _ in failure() }) as? ProxyConfigRemoteProcessProtocol else {
            return failure()
        }
        proxy.stopTunnel { error in
            DispatchQueue.main.async {
                guard self.connection === link else { return }
                self.finish(error)
                if error == nil { then?() }
            }
        }
    }

    func quit() {
        quitting = true
        connection?.invalidate()
        connection = nil
    }

    private func finish(_ error: String?) {
        connection?.invalidate()
        connection = nil
        changing = false
        port = 0
        clashTunInterface("".goStringBuffer())
        UserDefaults.standard.set(false, forKey: preference)
        let restoring = releasingProxy && ConfigManager.shared.proxyPortAutoSet && !quitting
        if restoring {
            SystemProxyManager.shared.enableProxy()
        }
        releasingProxy = false
        onChange?()
        if let error = error, !quitting {
            let alert = NSAlert()
            alert.messageText = "TUN 模式未启用"
            let retained = restoring ? "\n已尝试恢复系统代理，请检查网络设置。" :
                (ConfigManager.shared.proxyPortAutoSet ? "\n已保留系统代理模式。" : "")
            alert.informativeText = error + retained
            alert.runModal()
        }
    }
}
