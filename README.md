# ElvUI WGAlarm (WotLK 3.3.5a)

Lightweight Wintergrasp timer & 15-minute alarm plugin for **World of Warcraft: Wrath of the Lich King (3.3.5a / Interface 30300)** and **ElvUI 6.09**.

## Features
- **One-Time Auto Sync:** Reads `GetWintergraspWaitTime()` once and remembers the exact next Wintergrasp start time per realm across zones, dungeons, and relogs (`WGAlarmDB`).
- **15-Minute Visual & Audio Alarm:** Plays Raid Warning sound twice, fires a Raid Warning notice, and pops up a flashing ElvUI-styled banner with a live countdown and Dismiss button.
- **ElvUI `/moveui` Integration:** Both **WGAlarm Timer** and **WGAlarm Banner** are movable via `/moveui`.
- **ElvUI Options Panel:** Configure via `/ec` → **WGAlarm** or `/wg config`.

## Slash Commands
```text
/wg             Show time until next Wintergrasp
/wg test        Preview the 15-minute alarm banner + sound
/wg sync        Force sync with GetWintergraspWaitTime()
/wg set <min>   Manually set minutes until next WG
/wg alarm <min> Change alarm lead time (1-60, default 15)
/wg show / hide Toggle the countdown box (alarm still fires when hidden)
/wg config      Open ElvUI WGAlarm options
```

## Installation
Copy the `WGAlarm` folder into:
```text
World of Warcraft/Interface/AddOns/WGAlarm/
```
Requires **ElvUI** (3.3.5a).
