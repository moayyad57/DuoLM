<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Brand/duolm-on-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="Brand/duolm-on-light.png">
    <img src="Brand/duolm-on-light.png" width="320" alt="DuoLM Logo">
  </picture>
</p>

<h3 align="center">An On-Device AI Assistant &amp; Agentic Linux Workbench Built for iPhone Duo</h3>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-black.svg" alt="MIT License"></a>
  <img src="https://img.shields.io/badge/Platform-iOS%2027.1%2B%20(iPhone%20Duo)-F0353F.svg" alt="Platform">
  <img src="https://img.shields.io/badge/On--Device-100%25%20Offline-30D158.svg" alt="Offline">
  <img src="https://img.shields.io/badge/Languages-14%20World%20Languages-0A84FF.svg" alt="Languages">
  <a href="https://github.com/moayyad57/DuoLM"><img src="https://img.shields.io/badge/GitHub-moayyad57%2FDuoLM-181717.svg?logo=github" alt="GitHub"></a>
  <a href="https://payment.paylink.sa/pay/product/31882371000120581"><img src="https://img.shields.io/badge/Support-Paylink%2018%20SAR-F0353F.svg" alt="Support Developer"></a>
</p>

<p align="center">
  <a href="#features">Features</a> •
  <a href="#screenshots">Screenshots</a> •
  <a href="#agentic-examples">Agentic Examples</a> •
  <a href="#benchmark">Benchmark</a> •
  <a href="#requirements--recommended-models">Requirements</a> •
  <a href="#support-the-developer">Support</a> •
  <a href="#privacy">Privacy</a> •
  <a href="#license--credits">License</a>
</p>

> **Official Project Page (GitHub Pages):** [moayyad57.github.io/DuoLM](https://moayyad57.github.io/DuoLM/) • **Privacy Policy:** [#privacy](https://moayyad57.github.io/DuoLM/#privacy)

---

## Overview

**DuoLM** is a free, open-source, privacy-first AI assistant and agentic workbench designed to take full advantage of **iPhone Duo's** dual-screen display: an embedded **Alpine Linux 3.22** terminal and live web-app studio on one side, and local LLM chat & tool execution on the other — with zero accounts, zero tracking, and zero subscriptions.

---

## Features

| Area | Details |
| --- | --- |
| **100% On-Device LLMs** | Download and run `GGUF` models via `llama.cpp` + Metal GPU with live `tok/s`, RAM, and thermal monitoring. |
| **Offline Arabic Voice Mode** | Real-time on-device Arabic TTS powered by the bundled **`phonon-40m-ar`** Core ML model (`xn-ptts`). |
| **Built-In Alpine Linux 3.22** | Sandboxed `v86.wasm` VM pre-installed offline with **Python 3.12**, **SQLite 3**, **jq**, **Flask**, **Jinja2**, **Requests**, **PyYAML**, **pytest**, **bash**, and **nano** — streaming agent commands live with automatic idle pause. |
| **OfflineStack v2 Web Studio** | Build and run dark-mode `HTML/JS/SVG/SQLite3` dashboards & mini-apps via `duoapp://`, with live local Hotspot / Wi-Fi sharing and offline QR codes. |
| **Agentic Browser Harness** | Built-in `WKWebView` with Vision screenshots, OCR, DOM references, and flexible approval policies (`Ask Before`, `Smart`, `Always Allow`). |
| **Memory, RAG & Prompts** | Persistent memory, local RAG knowledge collections, custom system instructions, and automatic context compaction. |
| **Thermal & RAM Guard** | Real-time memory/thermal readout with Light / Moderate / Heavy model fit badges and automatic overheating protection. |
| **Local OpenAI API Server** | Serve the loaded model over `/v1/chat/completions` on your Wi-Fi with a Keychain-protected API key and always-on charger mode. |
| **Optional MCP & Caching** | Settings for **GitHub MCP**, **Google Drive MCP**, and `OfflineAssetVault` for caching open-source UI libraries locally. |
| **14 World Languages** | Follows the system language by default with instant switching across 14 languages (`RTL / LTR`). |
| **Unsloth & MTP Lab** | Generate `dataset.jsonl` and export `train_duolm_unsloth.py` (`QLoRA 4-bit` + `MTP`) to fine-tune and export to `GGUF`. |

---

## Screenshots

<p align="center">
  <img src="docs/images/01_chat_linux.jpg" width="49%" alt="On-Device AI Chat + Alpine Linux 3.22">
  <img src="docs/images/02_models.jpg" width="49%" alt="GGUF Model Library with Fit Badges">
</p>
<p align="center">
  <img src="docs/images/03_local_server.jpg" width="49%" alt="Local OpenAI-Compatible API Server">
  <img src="docs/images/04_intelligence.jpg" width="49%" alt="Memory, RAG, 14 Languages & MCP Integrations">
</p>

---

## Agentic Examples

### 1. Write & Run Python Inside Alpine Linux + Save State
```text
[agent $] python3 /root/prime_numbers.py
2 3 5 7 11 13 17 19 23 29 31 37 41 43 47 53 59 61 67 71 73 79 83 89 97
[exit 0 • 0.9s]

[agent $] duo-save
duo-save: 3 files
[exit 0 • 0.4s]
```

### 2. Build Interactive Offline Web Apps (`duoapp://`)
Prompt: create a random code generator web app (1–50 codes, copy buttons, reset) or an interactive Tic Tac Toe game:
```text
tool: create_web_app(slug="random-codes-generator")
→ Auto-healed with OfflineStack v2 (dark UI + local assets)
→ Clickable link: duoapp://app/random-codes-generator/index.html
→ Completed in 131.6s • 18.5 tok/s • 376 tok
```

### 3. Expose Web Apps & Call the Local OpenAI-Compatible API
```sh
# Inside the built-in Alpine Linux terminal
duo-expose 8000     # Share a Linux web server over your phone's network / Hotspot

# From another device on the same Wi-Fi
curl http://PHONE-IP:8080/v1/chat/completions \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer YOUR_DUO_API_KEY" \
  -d '{"messages":[{"role":"user","content":"Hello"}],"stream":true}'
```

---

## Benchmark

> **Real measurements recorded directly on hardware inside DuoLM (no simulation).**

- **Device:** `iPhone Duo` (`iPhone19,4` • `11.30 GB RAM` • `6 CPUs` • `iOS 27.2.1`)
- **Model:** `Qwen3.5-4B-Q4_K_M.gguf` (`~2.74 GB` — `unsloth/Qwen3.5-4B-GGUF`)

| Task | Speed | Tokens | Elapsed | RAM Used | Thermal |
| --- | :---: | :---: | :---: | :---: | :---: |
| Idle (model loaded & ready) | — | `0 tok` | — | `5,424 MB` | Normal |
| Web app (`random-codes-generator`) | **`18.5 tok/s`** | `376 tok` | `131.6 s` | `5,271 MB` | Serious |
| `Tic Tac Toe` + Python script | **`15.8 tok/s`** | `342 tok` | `105.0 s` | `5,377 MB` | Fair (Warm) |
| Sales dashboard (`OfflineStack v2`) | **`14.4 tok/s`** | `567 tok` | `190.4 s` | `5,366 MB` | Fair (Warm) |
| `Alpine Linux 3.22` boot (`v86.wasm`) | — | — | `13.0 s` | WebView | Normal |
| Python script / `duo-save` | — | — | `0.3–0.9 s` | Linux VM | Normal |

---

## Requirements & Recommended Models

- **Device:** iPhone running **`iOS 27.1` or newer** (optimized for **`iPhone Duo`**).
- **Storage:** `~131 MB` compressed IPA (`~164 MB` installed) plus `1.5–4 GB` for optional downloaded models.
- **Building from source:** Mac with **Xcode 27.1+**.

| Recommended Model (`GGUF`) | Size | Best For |
| --- | :---: | --- |
| **`unsloth/Qwen3.5-4B-GGUF`** (`Q4_K_M`) | `~2.74 GB` | Best balance for iPhone Duo: fast, capable agentic tool calling. |
| **`unsloth/Qwen2.5-VL-3B-Instruct-GGUF`** (`Q4_K_M`) | `~1.93 GB` | Vision + Agentic workloads with comfortable RAM & thermals. |
| **`unsloth/Qwen3-1.7B-GGUF`** (`Q4_K_M`) | `~1.10 GB` | Ultra-light & cool: instant replies with minimal battery draw. |

---

## Build from Source

1. Copy or edit `Config.xcconfig` (or create a gitignored `Config.local.xcconfig`) with your own `PRODUCT_BUNDLE_IDENTIFIER` and `DEVELOPMENT_TEAM`.
2. Open `DuoLM.xcodeproj` in Xcode (SwiftPM resolves `llama.swift`, `xn-ptts`, and `ml-stable-diffusion` automatically).
3. Connect your device and click **Run**.
4. Open the **Models** tab to download a model from Hugging Face or import a `.gguf` file from **Files**.

> **Note:** `PaylinkService` and the silent-audio `KeepAlive` utility are compiled behind `#if DEBUG` only and are completely excluded from App Store `Release` builds.

---

## Support the Developer

**DuoLM** is 100% free and open source. If you find it useful, you can support ongoing independent development via **Paylink** (mada, Apple Pay, Visa, Mastercard — **18.00 SAR**):

<p align="center">
  <a href="https://payment.paylink.sa/pay/product/31882371000120581">
    <img src="https://img.shields.io/badge/Support%20DuoLM%20Development%20%E2%80%94%20Paylink%20(18%20SAR)-F0353F?style=for-the-badge" alt="Support DuoLM via Paylink">
  </a>
</p>

- Direct link: https://payment.paylink.sa/pay/product/31882371000120581
- Contact: **[Contact@mkh.sa](mailto:Contact@mkh.sa)**

---

## Privacy

- **No accounts, no ads, no tracking (`NSPrivacyTracking = false`, `Data Not Collected`).**
- Chats, voice audio, imported documents, persistent memory, RAG collections, and SQLite databases are processed and stored locally on your device.
- Network requests occur only when you explicitly download models from Hugging Face, enable web search, configure MCP servers, or cache optional web UI libraries (`OfflineAssetVault`).

---

## Repository Structure

```text
DuoLM/
├── DuoLM/                 # iOS app source (App, Engine, Linux, Phone, Server, UI, Voice)
├── Packages/DuoCore/      # Shared Swift package (Agent loop, API, HuggingFace, GGUF)
├── Brand/                 # Wordmarks and app icons
├── docs/                  # Official GitHub Pages site + English screenshots
│   ├── index.html
│   └── images/
├── LinuxImage/            # Embedded Alpine Linux 3.22 image build scripts
├── LICENSE                # MIT License
├── NOTICES.md             # Third-party open-source & model licenses
└── README.md
```

---

## License & Credits

- **Developer:** **Moayyad Khayyat** — All rights reserved © 2026
- **Contact:** [Contact@mkh.sa](mailto:Contact@mkh.sa)
- **App Source License:** **[MIT License](LICENSE)**
- **Bundled Arabic Voice Model:** `sachinbaria/phonon-40m-ar` Core ML weights are licensed under **`CC BY-NC 4.0`** (free, non-commercial use only).
- Full third-party notices (`llama.cpp`, `llama.swift`, `xn-ptts`, `ml-stable-diffusion`, `v86`, `xterm.js`, `Linux kernel 6.12`, `Alpine Linux 3.22`, `Python 3.12`, `SQLite`, `jq`, `Flask`, `bash`, `nano`) are listed in [`NOTICES.md`](NOTICES.md).
