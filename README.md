# Candy for iPhone

**Code in Hindi, Hinglish or English, from your iPhone, on your own laptop.**

This is the iOS version of [Candy](../opencode-android), an unofficial remote
control for [OpenCode](https://opencode.ai), the coding agent that runs on your
PC. You speak or type what you want, and the agent on your laptop writes the
code, runs the tests and reports back. Your code stays on your PC.

> Candy is an unofficial app. It isn't made by the OpenCode team.

It is a native SwiftUI port of the Android app (Kotlin + Compose) and talks to
the same OpenCode HTTP API, so the same pairing links and QR codes work.

---

## What's in it

| | Android | iPhone |
|---|---|---|
| Pairing (QR, link, code, password) | ✅ | ✅ camera QR scanner |
| Sessions: list, search, create, delete, move to project | ✅ | ✅ swipe actions + long-press menu |
| Streaming chat, tool calls, reasoning, interrupt, "Done · sweet" | ✅ | ✅ |
| Permissions: Allow once / Always / Reject | ✅ | ✅ |
| Screenshots on demand (app or PC screen), pinch to zoom | ✅ | ✅ |
| Drafts saved per chat, kept when sending fails | ✅ | ✅ |
| Demo mode (no computer needed) | ✅ | ✅ |
| **Call Candy** hands-free voice call | ✅ | ✅ Bluetooth headsets & watches |
| Live Hinglish dictation · Sarvam | ✅ | ✅ |
| Live English (India) / Hindi | Google speech | **Apple speech** |
| Offline English | sherpa-onnx | **Apple on-device speech** |
| Offline Hindi + English (Whisper) | ✅ | not yet (planned) |

Light and dark themes follow the phone. Fonts are Plus Jakarta Sans and
JetBrains Mono (bundled, OFL).

---

## Building without a Mac (Windows)

iOS apps can only be compiled by Apple's tools on macOS. You don't need to own a
Mac, though: **GitHub Actions** builds the app on GitHub's Macs for free.

1. Create a GitHub repository (private is fine) and push this folder to it:
   ```bash
   cd opencode-ios
   git remote add origin https://github.com/<you>/candy-ios.git
   git push -u origin main
   ```
2. Open the repo on GitHub → **Actions** → the **iOS** workflow runs on every push.
   - *Core unit tests* runs the logic tests (`swift test`).
   - *Build unsigned IPA* compiles the app and attaches **Candy-unsigned-ipa**
     to the run (scroll down to **Artifacts**).
3. Download and unzip the artifact to get `Candy-unsigned.ipa`.

> Private repos get limited free Mac minutes per month; a build takes about
> 5–10 minutes. Public repos are free.

### Installing on your iPhone from Windows

Use **[Sideloadly](https://sideloadly.io)** (free):

1. Install iTunes (from Apple's website, not the Microsoft Store version) and Sideloadly.
2. Plug in the iPhone, trust the computer.
3. Drag `Candy-unsigned.ipa` into Sideloadly, enter your Apple ID, click **Start**.
4. On the iPhone: **Settings → General → VPN & Device Management** → trust your Apple ID.
5. iOS 16+: turn on **Settings → Privacy & Security → Developer Mode** and restart.

With a free Apple ID the app works for **7 days**, then re-install it the same
way. A paid Apple Developer account (yearly fee) gives 1-year installs and
TestFlight / App Store publishing.

## Building on a Mac

```bash
brew install xcodegen
xcodegen generate          # creates Candy.xcodeproj from project.yml
open Candy.xcodeproj       # pick your team under Signing & Capabilities, then Run
```

Logic tests (also run on Linux and Windows-with-Swift):

```bash
swift test --package-path CandyCore
```

---

## Getting the phone connected

Exactly as on Android — see the Android README for details:

- **Same Wi-Fi:** `opencode service set hostname 0.0.0.0`, `opencode service start`, then
  `opencode pair` and scan the QR code. iOS asks to allow **Local Network** the first time; say yes.
- **Anywhere:** `opencode pair --remote` and scan the QR code.
- **Your own tunnel:** Tailscale (recommended), Cloudflare Tunnel or ngrok; enter the address and
  the password from `opencode service get password`.

Plain `http://` addresses are allowed so LAN and Tailscale IPs work. Off your home
network prefer HTTPS or Tailscale.

---

## Voice input

| Mode | Live | Where audio goes |
|---|---|---|
| Hinglish · Sarvam | ✅ | Sarvam (your own API key, paid ~₹30/hour) |
| English (India) · Apple | ✅ | Apple |
| Hindi · Apple | ✅ | Apple |
| English · on this iPhone | ✅ | stays on the phone |

Only the resulting text is sent to OpenCode. The Sarvam key is stored in the
iPhone Keychain and is never built into the app. Apple's server modes stop a
single take at about one minute.

**Call Candy:** tap the phone icon in a chat. Talk, pause, and Candy sends what
you said, waits for the agent, and reads back a one-line summary. Works with
AirPods and Bluetooth watches that take calls (it uses the hands-free profile);
tap the route chip to switch between the headset and the phone. The screen stays
on during a call because iOS stops the microphone in the background.

---

## Project layout

```
opencode-ios/
├─ project.yml                 XcodeGen spec (Info.plist, permissions, fonts)
├─ .github/workflows/ios.yml   CI: tests + unsigned IPA
├─ CandyCore/                  Platform-free Swift package (compiled into the app too)
│  ├─ Sources/CandyCore/
│  │  ├─ Models.swift          Session, ChatMessage, ToolCall, …
│  │  ├─ JSON.swift            Tolerant JSON access
│  │  ├─ Mappers.swift         Server JSON → models
│  │  ├─ ServerSentEvents.swift  SSE parser + event envelopes
│  │  ├─ Utilities.swift       Pairing, project paths, screenshots, time
│  │  ├─ TextLogic.swift       Call script, dictation insert, Sarvam transcript, voice modes
│  │  ├─ Errors.swift          Friendly error messages
│  │  └─ Demo.swift            Demo data + in-memory demo backend
│  └─ Tests/CandyCoreTests/
└─ Candy/                      The iOS app
   ├─ App/                     Entry point, navigation, dependency container
   ├─ Data/                    Settings + Keychain, URLSession client, SSE stream, repository
   ├─ Voice/                   Apple speech, Sarvam WebSocket, call audio + text-to-speech
   ├─ UI/                      Theme, components, Setup, Sessions, Chat, Settings
   └─ Resources/               Assets (icon, colours), fonts, licences
```

## Status

First port (1.0.0). The Swift logic is unit-tested; the SwiftUI app has not
yet been compiled — the first GitHub Actions run will show any build errors.
