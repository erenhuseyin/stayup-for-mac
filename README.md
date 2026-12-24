# Uyanık

macOS menü çubuğu uygulaması. Mac'i uyanık tutar, VPN koparsa bildirim gönderir.

- **Uyanık tutma:** Prizdeyken Mac uyumaz. Pilde de uyanık kalması menüden açılır. Ekran yine kapanır, kapak kapanınca Mac yine uyur.
- **VPN takibi:** Bağlantı 10-15 saniye boyunca yoksa haber verir. VPN'i sen kesersen de uyarır. Yeniden bağlanmaz.
- **Mac açılınca başlatma:** Menüden açılıp kapatılır.

VPN profillerine ve sistemin uyku ayarına dokunmaz. "Çık" deyince Mac normal uyku düzenine döner.

## Kurulum

macOS 13 veya üstü ve Xcode Command Line Tools (`xcode-select --install`) gerekir.

```bash
git clone https://github.com/erenhuseyin/uyanik.git
cd uyanik
bash derle.sh
open Uyanik.app
```

Uyarıları görmek için ilk açılışta bildirim iznini ver.

## Simge

- Dolu fincan: Mac uyumayacak
- Boş fincan: Mac uyuyabilir

VPN ve güç durumunu terminalden görmek için:

```bash
./Uyanik.app/Contents/MacOS/Uyanik --durum
```
