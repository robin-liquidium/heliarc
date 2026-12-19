<p align="center">
  <img src="Resources/HeliarcIcon.png" width="144" alt="Heliarc app icon">
</p>

<h1 align="center">Heliarc</h1>

<p align="center">
  <strong>Arc-style tab switching and tab previews for Helium.</strong><br>
  A super-lightweight, privacy-preserving, open-source macOS add-on that gives Helium the missing touches from Arc Browser — without a browser extension.
</p>

<p align="center">
  <a href="https://github.com/robin-liquidium/heliarc/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/robin-liquidium/heliarc?style=flat-square"></a>
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/badge/license-MIT-blue?style=flat-square"></a>
  <img alt="macOS 14 or later" src="https://img.shields.io/badge/macOS-14%2B-black?style=flat-square&logo=apple">
</p>

![Heliarc cycling through recent Helium tabs with live previews](docs/images/heliarc-switching.gif)

Heliarc makes `Ctrl-Tab` in [Helium](https://helium.computer/) work like Arc's recent-tab switcher. Hold the shortcut to see visual previews, keep pressing to move through recent tabs, add Shift to reverse, and release to switch.

It is a zero-dependency, dockless native macOS app with signed automatic updates. There is no Chrome extension, no native-messaging host, no account, and no analytics.

## Why Heliarc?

- **Arc-style Ctrl-Tab:** switch by recency instead of blindly walking the tab strip.
- **Visual tab previews:** lightweight cached thumbnails appear after you visit tabs, even when you switch without Ctrl-Tab.
- **Favicons and titles:** recognize tabs instantly without opening them first.
- **Feels like part of macOS:** a Liquid Glass panel, rounded cards, and a focus ring tinted to match each page.
- **Built specifically for Helium:** communicates with Helium through its native Apple Events interface.
- **Tiny footprint:** no embedded browser or always-running capture stream.
- **Private by design:** browser data stays local; Heliarc has no telemetry or external service.
- **Feels native:** dockless operation, optional menu-bar icon, configurable shortcut, and launch at login.
- **Keeps itself current:** checks for signed updates automatically, with manual checks in setup and the menu bar.

If you searched for **Arc features in Helium**, **how to arcify Helium**, **Arc Ctrl-Tab for Helium**, or **tab previews in Helium**, this is the missing piece.

## Looks native

The switcher uses the same Liquid Glass material as macOS itself, follows light and dark mode, and tints the focus ring with the system color that best matches each tab's page. On macOS 14 and 15 it falls back to the classic translucent HUD.

![Heliarc's Liquid Glass tab switcher floating over Helium](docs/images/heliarc-switcher.png)

## Install

1. Download [`Heliarc.dmg`](https://github.com/robin-liquidium/heliarc/releases/latest/download/Heliarc.dmg).
2. Drag Heliarc into Applications and open it.
3. Allow Accessibility and Helium Automation when macOS asks.
4. Optionally allow Screen Recording for visual tab thumbnails.

That is it. Nothing needs to be installed or configured inside Helium.

**Requirements:** macOS 14 Sonoma or later and [Helium](https://helium.computer/).

## Settings

<p align="center">
  <img src="docs/images/heliarc-settings.png" width="520" alt="Heliarc setup and settings window">
</p>

You can change or disable the shortcut, show 2–10 recent tabs, hide Heliarc from the menu bar, and launch it automatically at login. Hiding the menu-bar icon does not stop the app; open Heliarc again from Applications to return to settings.

## Updates

Heliarc checks for Ed25519-signed updates automatically against its Sparkle-compatible appcast feed and verifies both the Ed25519 archive signature and Apple Developer ID code signing before installing. Updates download and stage in the background by default, then apply cleanly when Heliarc quits. You can also choose **Check for updates…** in Heliarc setup or the menu bar.

Versions before 1.1.0 did not include automatic updates, so they need one manual install first. After that, future releases update automatically through the app. The update feed is `https://github.com/robin-liquidium/heliarc/releases/latest/download/appcast.xml` and every update archive and feed is Ed25519-signed.

## Lightweight by design

Heliarc is written in pure AppKit and CoreAnimation with direct Mach Apple Events (no AppleScript runtime, no SwiftUI/AttributeGraph, no embedded WebKit or Sparkle framework) and event-driven tab tracking that sleeps at zero idle wakeups when you aren't interacting with Helium.

Heliarc captures one low-resolution HEIC thumbnail shortly after a tab becomes active or navigates to a new URL, whether you reached it through Heliarc or Helium. Opening the switcher refreshes the current tab asynchronously without blocking quick Ctrl-Tab switches. It does not continuously record the screen, and it skips redundant captures during rapid switching.

- Decoded thumbnails use a **3 MB** memory cache.
- Compressed HEIC thumbnail storage is limited to **40 files / 6 MB**.
- Favicons use a **512 KB** decoded cache and a **6 MB / 512-icon** persistent disk cache.
- Only two favicon requests run at once, responses are capped at 128 KB, images are downsampled to 48 px, and idle network sessions are torn down immediately.
- Stale or overlapping screenshot work is rejected instead of accumulating in the background.

The installed universal app is roughly **2.8 MB** (~2.1 MB on Apple Silicon) with **zero third-party runtime dependencies**.

## Privacy

Heliarc uses Accessibility for the global shortcut and tab activity notifications, Apple Events to track the active tab and read and activate tabs in the frontmost Helium window, and optional Screen Recording for thumbnails. While Helium is in the foreground, a lightweight periodic check also reconciles the active tab. Recency is tracked while Heliarc is running; extremely rapid switches may skip an intermediate tab.

Favicons are read from Helium's own local favicon database through a validated temporary snapshot, then stored in Heliarc's small persistent cache. The full database snapshot is discarded immediately after each lookup batch. If Helium has no icon, Heliarc falls back to the page's own `/favicon.ico` without browser cookies or stored credentials. Heliarc contains no analytics, advertising, crash-reporting SDK, or cloud backend.

## FAQ

### Can I get Arc's Ctrl-Tab switcher in Helium?

Yes. That is Heliarc's main purpose: recent-tab ordering, visual previews, titles, and favicons in a native Helium overlay.

### Does Heliarc need a Chrome extension?

No. Heliarc works directly with Helium from macOS. There is nothing to install, enable, or reload in the browser.

### How do I enable tab previews in Helium?

Install Heliarc and grant optional Screen Recording permission in its setup window. Without that permission, switching still works with tab titles and favicons.

### Is Heliarc affiliated with Helium or Arc?

No. Heliarc is an independent open-source project. Helium, Arc, and their respective marks belong to their owners.

<!-- release:start -->
### Latest release: 1.3.0

- Replaced AppleScript compilation with direct Mach Apple Events and event-driven, idle-zero activity tracking for dramatically lower CPU usage and faster switching.
- Removed the 35 MB decoded app-icon overhead, SwiftUI/Combine, and embedded Sparkle/WebKit framework, cutting peak RAM by up to 6x–13x and shrinking the universal app bundle from 8.4 MB to 2.8 MB.
- Rewrote the Liquid Glass switcher, setup, and feedback windows in pure AppKit and CoreAnimation, with non-blocking quick Ctrl-Tab switching, hardware-encoded HEIC thumbnails, and off-main-thread accent extraction.
- Added a zero-dependency native updater compatible with Heliarc's Ed25519-signed Sparkle appcast feed and strict Apple Developer ID signature verification.
<!-- release:end -->

## Build from source

Heliarc is a zero-dependency Swift Package.

```sh
git clone https://github.com/robin-liquidium/heliarc.git
cd heliarc
swift test
./script/build_and_run.sh
```

The development script builds, signs, installs, and opens `/Applications/Heliarc.app`. Release packaging and notarization are documented in [RELEASING.md](RELEASING.md).

## Credits

Heliarc started as a standalone native evolution of [Tab Switcher](https://github.com/nechemyaspitz/tab-switcher), originally created by Harshay Buradkar and released under the MIT License. Its Ctrl-Tab interaction and visual-switcher foundation made this project possible.

Heliarc is an independent repository rather than a GitHub fork because its Helium-only native architecture no longer contains the original Chrome extension or native-messaging runtime. Attribution and the original copyright notice remain in [LICENSE](LICENSE).

## License

[MIT](LICENSE)
