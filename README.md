# WGAlarm (WotLK 3.3.5a)

Lightweight Wintergrasp timer & 15-minute alarm addon for **World of Warcraft: Wrath of the Lich King (3.3.5a / Interface 30300)**.

Works seamlessly **both with ElvUI 6.09 and without ElvUI (Standard Blizzard UI)**!

## Features
- **Universal UI Support (`OptionalDeps: ElvUI`):**
  - **With ElvUI:** Native ElvUI styling, `/moveui` movers (**WGAlarm Timer** & **WGAlarm Banner**), and `/ec` → **WGAlarm** options panel.
  - **Without ElvUI (Standard UI):** Clean flat dark UI, drag-to-move with saved position, and `/wg lock` / `/wg unlock`.
- **One-Time Auto Sync:** Reads `GetWintergraspWaitTime()` once and remembers the exact next Wintergrasp start time per realm across zones, dungeons, and relogs (`WGAlarmDB`).
- **Active Battle Detection:** Automatically displays `WG: ACTIVE` when a Wintergrasp battle is in progress and locks onto the next countdown as soon as it ends.
- **15-Minute Visual & Audio Alarm:** Plays the Raid Warning sound twice, fires a Raid Warning notice, and pops up a flashing banner with a live countdown and Dismiss button.

## Slash Commands
```text
/wg             Show time until next Wintergrasp
/wg test        Preview the 15-minute alarm banner + sound
/wg sync        Force sync with GetWintergraspWaitTime()
/wg set <min>   Manually set minutes until next WG
/wg alarm <min> Change alarm lead time (1-60, default 15)
/wg show / hide Toggle the countdown box (alarm still fires when hidden)
/wg lock/unlock Lock/unlock dragging (Standard UI mode)
/wg config      Open ElvUI WGAlarm options (ElvUI mode)
```

## Installation
Download `WGAlarm-v1.1.0-WotLK-3.3.5a.zip` from [Releases](https://github.com/ItsRavensLand/WGAlarm/releases) and extract the `WGAlarm` folder into:
```text
World of Warcraft/Interface/AddOns/WGAlarm/
```
