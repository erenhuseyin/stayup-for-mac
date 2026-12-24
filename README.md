# StayUp for Mac

A small macOS menu bar app that keeps your Mac awake and warns you when your VPN drops.

- **Keep awake:** The Mac does not sleep while plugged in. You can turn this on for battery too. The display still turns off, and closing the lid still puts the Mac to sleep.
- **VPN alert:** Sends a notification when the VPN has been gone for 10-15 seconds, including when you disconnect it yourself. It does not reconnect for you.
- **Start at login:** Turn it on or off from the menu.

StayUp does not change your VPN profiles or system sleep settings. Quit it and the Mac sleeps as usual.

## Install

Requires macOS 13 or later and the Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/erenhuseyin/stayup-for-mac.git
cd stayup-for-mac
bash build.sh
open StayUp.app
```

Allow notifications on first launch to receive VPN alerts.

## Menu bar icon

- Filled cup: the Mac will stay awake
- Empty cup: the Mac can sleep

To check VPN and power status from the terminal:

```bash
./StayUp.app/Contents/MacOS/StayUp --status
```
