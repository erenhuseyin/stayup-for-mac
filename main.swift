// StayUp: keeps the Mac awake from the menu bar and warns when the VPN drops.
// It never touches VPN profiles or the system sleep settings (pmset); quitting restores normal behaviour.
import AppKit
import IOKit.ps
import IOKit.pwr_mgt
import ServiceManagement
import UserNotifications

// MARK: - Reading system state

/// Tunnel interfaces that have an IPv4 address. macOS's own utun interfaces only carry IPv6, so they are not counted.
func vpnTunnels() -> Set<String> {
    var found = Set<String>()
    var first: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&first) == 0 else { return found }
    defer { freeifaddrs(first) }
    var cursor = first
    while let entry = cursor {
        let name = String(cString: entry.pointee.ifa_name)
        let isIPv4 = entry.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_INET)
        let isUp = entry.pointee.ifa_flags & UInt32(IFF_UP) != 0
        if isIPv4, isUp, ["utun", "tun", "tap", "ppp"].contains(where: name.hasPrefix) { found.insert(name) }
        cursor = entry.pointee.ifa_next
    }
    return found
}

func isOnACPower() -> Bool {
    let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
    return IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? == kIOPMACPowerKey
}

// MARK: - Command line

if CommandLine.arguments.contains("--status") {
    let tunnels = vpnTunnels().sorted()
    print("VPN: \(tunnels.isEmpty ? "not connected" : "connected (\(tunnels.joined(separator: ", ")))")")
    print("Power: \(isOnACPower() ? "AC" : "battery")")
    exit(0)
}

if CommandLine.arguments.contains("--enable-login") {
    do { try SMAppService.mainApp.register() } catch { print("Failed: \(error.localizedDescription)") }
    print("Start at login: \(SMAppService.mainApp.status == .enabled ? "on" : "off")")
    exit(0)
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate {
    private enum Key {
        static let keepAwake = "keepAwake"
        static let onBattery = "keepAwakeOnBattery"
        static let vpnAlert = "vpnAlert"
    }

    private let defaults = UserDefaults.standard
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let vpnRow = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let sleepRow = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let loginRow = NSMenuItem(title: "Start at Login", action: #selector(toggleLogin), keyEquivalent: "")
    private var optionRows: [String: NSMenuItem] = [:]

    private var assertion: IOPMAssertionID?   // set while we are keeping the Mac awake
    private var tunnelCount = 0               // last accepted number of VPN tunnels
    private var missedChecks = 0              // consecutive checks with fewer tunnels than that

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Battery is off by default so a lid left open does not drain it.
        defaults.register(defaults: [Key.keepAwake: true, Key.onBattery: false, Key.vpnAlert: true])
        tunnelCount = vpnTunnels().count
        buildMenu()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.check() }
        RunLoop.main.add(timer, forMode: .common)   // keep running while the menu is open
        check()
    }

    func applicationWillTerminate(_ notification: Notification) { allowSleep() }

    // MARK: Menu

    private func buildMenu() {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        for row in [vpnRow, sleepRow] { row.isEnabled = false; menu.addItem(row) }
        menu.addItem(.separator())
        for (key, title) in [(Key.keepAwake, "Keep Mac Awake"),
                             (Key.onBattery, "Also on Battery"),
                             (Key.vpnAlert, "Alert When VPN Drops")] {
            let row = NSMenuItem(title: title, action: #selector(toggleOption(_:)), keyEquivalent: "")
            row.target = self
            row.representedObject = key
            optionRows[key] = row
            menu.addItem(row)
        }
        menu.addItem(.separator())
        loginRow.target = self
        menu.addItem(loginRow)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit StayUp", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        check()
        loginRow.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func toggleOption(_ row: NSMenuItem) {
        guard let key = row.representedObject as? String else { return }
        defaults.set(!defaults.bool(forKey: key), forKey: key)
        check()
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do { if service.status == .enabled { try service.unregister() } else { try service.register() } }
        catch { NSAlert(error: error).runModal() }
        // If the user turned it off in System Settings, it can only be turned back on there.
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    // MARK: Runs every 5 seconds

    private func check() {
        if defaults.bool(forKey: Key.keepAwake) && (isOnACPower() || defaults.bool(forKey: Key.onBattery)) {
            preventSleep()
        } else {
            allowSleep()
        }
        let count = vpnTunnels().count
        checkVPN(count)
        updateUI(vpnConnected: count > 0)
    }

    private func checkVPN(_ count: Int) {
        guard count < tunnelCount else { tunnelCount = count; missedChecks = 0; return }
        // Require three misses in a row (about 10-15 seconds) so short interruptions stay silent.
        missedChecks += 1
        guard missedChecks >= 3 else { return }
        tunnelCount = count
        missedChecks = 0
        guard defaults.bool(forKey: Key.vpnAlert) else { return }
        let content = UNMutableNotificationContent()
        content.title = "VPN disconnected"
        content.body = "Reconnect from your VPN app."
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "vpn", content: content, trigger: nil))
    }

    // Blocks idle system sleep only: the display still turns off and closing the lid still sleeps the Mac.
    private func preventSleep() {
        guard assertion == nil else { return }
        var id = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 "StayUp is keeping the Mac awake" as CFString, &id)
        if result == kIOReturnSuccess { assertion = id }
    }

    private func allowSleep() {
        if let id = assertion { IOPMAssertionRelease(id) }
        assertion = nil
    }

    private func updateUI(vpnConnected: Bool) {
        vpnRow.title = vpnConnected ? "VPN: Connected" : "VPN: Not Connected"
        sleepRow.title = assertion != nil ? "Mac will stay awake"
            : defaults.bool(forKey: Key.keepAwake) ? "On battery: Mac can sleep" : "Mac can sleep"
        for (key, row) in optionRows { row.state = defaults.bool(forKey: key) ? .on : .off }
        optionRows[Key.onBattery]?.isEnabled = defaults.bool(forKey: Key.keepAwake)
        // Filled cup: staying awake. Empty cup: the Mac can sleep.
        statusItem.button?.image = NSImage(systemSymbolName: assertion != nil ? "cup.and.saucer.fill" : "cup.and.saucer",
                                           accessibilityDescription: sleepRow.title)
        statusItem.button?.toolTip = "\(sleepRow.title) · \(vpnRow.title)"
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // no Dock icon
app.run()
