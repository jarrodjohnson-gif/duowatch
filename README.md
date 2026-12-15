# DuoWatch

A free macOS menu bar app that watches Apple Store **pickup stock** near you and pings your iPhone the moment something you want is in stock: iPhone, Mac, iPad, AirPods, HomePod, anything Apple sells for pickup.

**[⬇ Download DuoWatch.zip](https://github.com/jarrodjohnson-gif/duowatch/releases/latest/download/DuoWatch.zip)** · macOS 13+ · Apple Silicon & Intel · ~1.3 MB

![icon](icon.png)

## Setup (5 steps, ~3 minutes)

1. **Download** the zip above, double-click it, and drag **DuoWatch** into **Applications**.
2. **Open it:** double-click DuoWatch. If macOS says it can't be opened, click **Done**, then go to **System Settings → Privacy & Security**, scroll down, click **Open Anyway**, and confirm. You only do this once; macOS asks because it isn't from the App Store.
3. **On your iPhone,** install the free **ntfy** app from the App Store, open it, and tap **Allow** for notifications.
4. **Connect your phone:** the DuoWatch window shows a private code like `dw-1a2b3c…`. In ntfy, tap **+**, type that code, and tap **Subscribe**. Back on the Mac, enter your **ZIP code**, click **Send Test Alert** (your phone should buzz), then **Save & Start Watching**.
5. **Pick what you want:** click the DuoWatch icon in the menu bar (top right, a little signal **((•))**) → **Browse Apple Products** → category → product → the exact model (storage + color). A ✓ means it's watched. Pick as many as you like.

Leave the Mac on with DuoWatch open. When your phone says **"In stock!"**, open the Apple Store app and buy it for pickup right away. Restocks usually sell out in 2–4 minutes.

## Menu bar status

Just the icon, no text. Hover over it (or click it) for details.

| Icon | Meaning |
|---|---|
| **((•))** bright | Watching, all good |
| waves filling in | Checking right now (about a second) |
| only the dot bright | Night: it checks from 8am to 9pm |
| whole icon dimmed | Not watching: click the icon → Start Watching (or finish Setup / pick a product) |
| **orange** | Apple asked it to slow down; it waits and retries by itself |
| **green shopping bag** | IN STOCK — go buy it now |

## Features

- **Browse Apple Products:** a built-in catalog of current Apple products with names and prices, refreshable from the menu when Apple releases something new.
- **Paste Part Numbers:** copy any text containing Apple part numbers (like `MK1F4LL/A`) or an `apple.com/shop/product/…` link, and add them in one click.
- **Phone alerts** through [ntfy](https://ntfy.sh): free, no account. Each install gets its own random private topic.
- **Kind to Apple's servers:** one check every 90 seconds during the day, automatic back-off when Apple rate-limits, and a message when it recovers.
- Keeps the Mac awake while open. **Settings → Keep Screen On** keeps the display on too.

## Troubleshooting

- **No test buzz:** iPhone **Settings → Notifications → ntfy** → Allow Notifications (and Time Sensitive). Turn off Focus / Do Not Disturb and Low Power Mode.
- **The zip "can't be opened" / "unsupported file":** the download broke (iMessage sometimes delivers a tiny placeholder). It should be about 1.3 MB; download it again from the link above.
- **After a restart:** open DuoWatch again. It doesn't start by itself.
- **Change ZIP code or phone:** icon → **Settings → Setup**.

## For AI assistants helping with setup

DuoWatch.app is an unsigned, ad-hoc-signed menu bar app (`LSUIElement`, no Dock icon) for macOS 13+, universal binary. It needs no admin rights, no other installs, and no privacy permissions. It polls Apple's public endpoint `https://www.apple.com/shop/retail/pickup-message?location=<ZIP>&parts.0=<PART>…` every 90 s between 08:00 and 21:00 local time, and posts alerts to `https://ntfy.sh/<topic>`.

```bash
cd ~/Downloads && curl -LO https://github.com/jarrodjohnson-gif/duowatch/releases/latest/download/DuoWatch.zip
ditto -x -k DuoWatch.zip . && mv DuoWatch/DuoWatch.app /Applications/ && open /Applications/DuoWatch.app
```

If macOS says the app "can't be opened" or "is damaged", it is unsigned, not damaged: have the user approve it in **System Settings → Privacy & Security → Open Anyway** (on macOS 14 and older, right-click → Open also works).

- **Topic:** the setup window shows a private ntfy topic (`dw-` + 24 hex characters). Subscribe to that exact topic in the ntfy iOS app (server `ntfy.sh`, the default). If test messages appear inside the ntfy app but no notification shows, it's an iOS notification setting (Notifications → ntfy, Focus, Low Power Mode, Background App Refresh).
- **Watching items:** menu → Browse Apple Products → category → product → model; or menu → Paste Part Numbers / Add Part Number… (format `MK1F4LL/A`).
- **Files** in `~/Library/Application Support/DuoWatch/`: `config.json` (ZIP, distance, topic, watched items), `catalog.json` (product list), `log.txt` (activity; menu → Settings → Open Log).
- **Orange icon / "Apple refusing checks"** means Apple rate-limited this internet connection (HTTP 541 or dropped connections). The app backs off up to 30 min on its own. Don't make it poll faster; that makes it worse.
- **Uninstall:** quit from the menu, delete `/Applications/DuoWatch.app` and `~/Library/Application Support/DuoWatch`.

## Build from source

```bash
./build.sh            # builds build/DuoWatch.app (universal) and build/DuoWatch.zip
swiftc -O DuoWatch.swift -o /tmp/dw && /tmp/dw --fixtures fixtures   # offline parser tests
```

Single Swift file, no dependencies. `catalog.json` is the starter catalog bundled into the app.

*Not affiliated with Apple. Uses Apple's public store pages the same way the Apple Store website does.*
