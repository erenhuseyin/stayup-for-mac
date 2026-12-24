// Uyanik: menü çubuğundan Mac'i uyanık tutar, VPN koparsa haber verir.
// VPN profillerine ve sistem uyku ayarına (pmset) dokunmaz; uygulama kapanınca her şey eski haline döner.
import AppKit
import IOKit.ps
import IOKit.pwr_mgt
import ServiceManagement
import UserNotifications

// MARK: - Durum okuma

/// IPv4 adresi olan tünel arayüzleri. macOS'in kendi utun'larında yalnız IPv6 olur, o yüzden sayılmazlar.
func vpnTunelleri() -> Set<String> {
    var bulunan = Set<String>()
    var ilk: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ilk) == 0 else { return bulunan }
    defer { freeifaddrs(ilk) }
    var sira = ilk
    while let a = sira {
        let ad = String(cString: a.pointee.ifa_name)
        let ipv4 = a.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_INET)
        let acik = a.pointee.ifa_flags & UInt32(IFF_UP) != 0
        if ipv4, acik, ["utun", "tun", "tap", "ppp"].contains(where: ad.hasPrefix) { bulunan.insert(ad) }
        sira = a.pointee.ifa_next
    }
    return bulunan
}

func prizde() -> Bool {
    let bilgi = IOPSCopyPowerSourcesInfo().takeRetainedValue()
    return IOPSGetProvidingPowerSourceType(bilgi)?.takeUnretainedValue() as String? == kIOPMACPowerKey
}

// Terminalden bakmak için: Uyanik --durum
if CommandLine.arguments.contains("--durum") {
    let t = vpnTunelleri().sorted()
    print("VPN: \(t.isEmpty ? "bağlı değil" : "bağlı (\(t.joined(separator: ", ")))")")
    print("Güç: \(prizde() ? "priz" : "pil")")
    exit(0)
}

// Girişte başlatmayı terminalden açmak için: Uyanik --giriste-baslat
if CommandLine.arguments.contains("--giriste-baslat") {
    do { try SMAppService.mainApp.register() } catch { print("Açılamadı: \(error.localizedDescription)") }
    print("Girişte başlat: \(SMAppService.mainApp.status == .enabled ? "açık" : "kapalı")")
    exit(0)
}

// MARK: - Uygulama

final class Uygulama: NSObject, NSApplicationDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate {
    private let ayar = UserDefaults.standard
    private let simge = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let vpnSatiri = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let uykuSatiri = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let girisSatiri = NSMenuItem(title: "Mac açılınca başlat", action: #selector(girisDegistir), keyEquivalent: "")
    private var secenekler: [String: NSMenuItem] = [:]

    private var kilit: IOPMAssertionID?      // doluysa Mac'i uyanık tutuyoruz
    private var tunelSayisi = 0              // en son kabul edilen VPN sayısı
    private var eksikOkuma = 0               // art arda kaç okumada VPN eksik göründü

    func applicationDidFinishLaunching(_ n: Notification) {
        // Pil varsayılan olarak kapalı: kapak açık unutulursa pil bitmesin.
        ayar.register(defaults: ["uyanik": true, "pilde": false, "vpnUyari": true])
        tunelSayisi = vpnTunelleri().count
        menuyuKur()
        let merkez = UNUserNotificationCenter.current()
        merkez.delegate = self
        merkez.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        let sayac = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.kontrol() }
        RunLoop.main.add(sayac, forMode: .common)   // menü açıkken de çalışsın
        kontrol()
    }

    func applicationWillTerminate(_ n: Notification) { birak() }

    // MARK: Menü

    private func menuyuKur() {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        for s in [vpnSatiri, uykuSatiri] { s.isEnabled = false; menu.addItem(s) }
        menu.addItem(.separator())
        for (anahtar, baslik) in [("uyanik", "Mac'i uyanık tut"),
                                  ("pilde", "Pilde de uyanık tut"),
                                  ("vpnUyari", "VPN koparsa haber ver")] {
            let m = NSMenuItem(title: baslik, action: #selector(degistir(_:)), keyEquivalent: "")
            m.target = self
            m.representedObject = anahtar
            secenekler[anahtar] = m
            menu.addItem(m)
        }
        girisSatiri.target = self
        menu.addItem(girisSatiri)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Çık", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        simge.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        kontrol()
        girisSatiri.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func degistir(_ m: NSMenuItem) {
        guard let anahtar = m.representedObject as? String else { return }
        ayar.set(!ayar.bool(forKey: anahtar), forKey: anahtar)
        kontrol()
    }

    @objc private func girisDegistir() {
        let servis = SMAppService.mainApp
        do { if servis.status == .enabled { try servis.unregister() } else { try servis.register() } }
        catch { NSAlert(error: error).runModal() }
        // Kullanıcı Sistem Ayarları'nda kapattıysa yalnız oradan açılabilir.
        if servis.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    // MARK: 5 saniyede bir çalışan kontrol

    private func kontrol() {
        if ayar.bool(forKey: "uyanik") && (prizde() || ayar.bool(forKey: "pilde")) { tut() } else { birak() }
        let sayi = vpnTunelleri().count
        vpnKontrol(sayi)
        ekraniGuncelle(vpnVar: sayi > 0)
    }

    private func vpnKontrol(_ sayi: Int) {
        guard sayi < tunelSayisi else { tunelSayisi = sayi; eksikOkuma = 0; return }
        // Kısa kesintide boşuna uyarmamak için üç okuma (yaklaşık 10-15 sn) üst üste eksik olmalı.
        eksikOkuma += 1
        guard eksikOkuma >= 3 else { return }
        tunelSayisi = sayi
        eksikOkuma = 0
        guard ayar.bool(forKey: "vpnUyari") else { return }
        let icerik = UNMutableNotificationContent()
        icerik.title = "VPN koptu"
        icerik.body = "Tunnelblick'ten yeniden bağlan."
        icerik.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "vpn", content: icerik, trigger: nil))
    }

    // Sistem uykusunu engeller; ekran yine kapanır, kapak kapanınca Mac yine uyur.
    private func tut() {
        guard kilit == nil else { return }
        var id = IOPMAssertionID(0)
        let sonuc = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                "Uyanik: Mac uyanık tutuluyor" as CFString, &id)
        if sonuc == kIOReturnSuccess { kilit = id }
    }

    private func birak() {
        if let id = kilit { IOPMAssertionRelease(id) }
        kilit = nil
    }

    private func ekraniGuncelle(vpnVar: Bool) {
        vpnSatiri.title = vpnVar ? "VPN: bağlı" : "VPN: bağlı değil"
        uykuSatiri.title = kilit != nil ? "Mac uyumayacak"
            : ayar.bool(forKey: "uyanik") ? "Pilde: Mac uyuyabilir" : "Mac uyuyabilir"
        for (anahtar, m) in secenekler { m.state = ayar.bool(forKey: anahtar) ? .on : .off }
        secenekler["pilde"]?.isEnabled = ayar.bool(forKey: "uyanik")
        // Dolu fincan: uyanık tutuluyor. Boş fincan: Mac uyuyabilir.
        simge.button?.image = NSImage(systemSymbolName: kilit != nil ? "cup.and.saucer.fill" : "cup.and.saucer",
                                      accessibilityDescription: uykuSatiri.title)
        simge.button?.toolTip = "\(uykuSatiri.title) · \(vpnSatiri.title)"
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification,
                                withCompletionHandler tamam: @escaping (UNNotificationPresentationOptions) -> Void) {
        tamam([.banner, .sound])
    }
}

let app = NSApplication.shared
let uygulama = Uygulama()
app.delegate = uygulama
app.setActivationPolicy(.accessory)   // Dock'ta görünmesin
app.run()
