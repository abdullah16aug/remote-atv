# Westinghouse TV Remote (iOS, Ad-Free)

A clean, zero-ad iPhone remote control app for **Westinghouse Android TV / Google TV** over Wi-Fi, built in pure Swift & SwiftUI using the **Android TV Remote Protocol v2** (`_androidtvremote2._tcp`, ports `6467` for pairing and `6466` for control).

## Features
- **Zero Ads & 100% Local**: No ads, no subscriptions, no analytics, no external dependencies.
- **Automatic Wi-Fi Discovery**: Finds your Westinghouse TV automatically via Bonjour (`_androidtve   rmote2._tcp`), with manual IP entry as a fallback.
- **Secure Pairing**: Generates and stores a local RSA-2048 identity in your iPhone's Keychain and pairs using the 6-character code displayed on your TV screen.
- **Full Remote Controls**: Power, Input, Menu, Search, Settings, D-Pad + OK, Back, Home, Info, Volume Up/Down, Mute, Channel Up/Down, and Media Playback controls with haptic feedback.

## How to Install on Your iPhone
1. Install **Xcode** from the Mac App Store (if not already installed).
2. Open `WestinghouseRemote/WestinghouseRemote.xcodeproj` in Xcode.
3. Select the **WestinghouseRemote** target -> **Signing & Capabilities**:
   - Choose your **Team** (your free Apple ID works).
   - Change **Bundle Identifier** if needed (e.g. `com.yourname.westinghouseremote`).
4. Connect your iPhone to your Mac, select your iPhone as the run destination, and press **Cmd + R** (Run).
5. On first launch on your iPhone:
   - Make sure your iPhone and Westinghouse TV are on the **same Wi-Fi network**.
   - Allow **Local Network** access when prompted.
   - Select your TV and enter the 6-character code shown on your TV screen.
