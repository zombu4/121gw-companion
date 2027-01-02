# 121GW for iPhone and iPad

Free on the App Store.

<p align="center">
  <img src="docs/iphone-1-live.jpg" alt="LIVE: the reading as the meter's seven-segment display with symbols and bargraph, statistics, trend and the meter's keys" width="250">
  <img src="docs/iphone-2-scope.jpg" alt="SCOPE: the readings on a scope grid with time base, stop and cursors" width="250">
  <img src="docs/iphone-3-meter.jpg" alt="METER: firmware and bootloader versions, the update check and the release list" width="250">
</p>

<p align="center"><a href="https://apps.apple.com/app/id6833369656"><img src="docs/app-store-badge.svg" alt="Download on the App Store" height="54"></a></p>

Taken on an iPhone 17 Pro Max connected to a 121GW with firmware F-1.34.

On iPad (from 1.3), full screen with its own layout:

<p align="center">
  <img src="docs/ipad-dark-1-live.jpg" alt="iPad LIVE: a large seven-segment display, statistics and derived values, a tall trend and the meter's keys" width="380">
  <img src="docs/ipad-dark-2-scope.jpg" alt="iPad SCOPE: the scope grid filling the screen with time base, stop and cursors" width="380">
</p>

Taken on the iPad Pro 13-inch simulator with demo readings (the simulator has no Bluetooth).

The companion of [121GW-Open-Firmware](https://github.com/zombu4/121GW-Open-Firmware) as a native iPhone and iPad app (Swift,
SwiftUI, CoreBluetooth).  From 1.3 the iPad gets its own full-screen layout: on the Live page a large display, the
statistics, trend and keys arranged for the screen in portrait and landscape; the Scope page fills the screen.  A narrow
Split View window on the iPad uses the iPhone layout.  The firmware and the emulator are on that repository's `main` branch, the desktop companion
on its `companion` branch; this app follows the companion's protocol and behaviour, ported module by module (the
source of each part is named at the top of its file).  Free: no account, no ads, no in-app purchases, no data
collected ([privacy policy](https://github.com/zombu4/121GW-Open-Firmware/blob/main/PRIVACY.md)).

## What it does

| | |
|---|---|
| Live | the reading drawn as the meter's seven-segment LCD (or, from 1.3.10, in plain digits with or without a slashed 0: app setting "Reading"), in a colour of your choice (app setting "Reading colour": automatic, ten presets or a free colour for the dark and the light theme), with the decimal point and unit of every mode and range (the firmware's own tables; with the current clamp of firmware F-1.35 set, DCV, ACV, DCmV and ACmV show A or mA as the meter does), the small display, the symbols and the bargraph; statistics (min, max, mean, sd, n, restarting on a mode / unit / range change); derived values (REL %, 4-20 / 0-20 mA loop %, Pt100 / Pt1000 temperature, a limit test); a minute of trend; the meter's keys (touch and hold for a long press; SETUP after a confirmation) |
| Scope | the last 6000 readings on a scope grid with a time base from 10 s to 10 min, stop / run, two cursors (Δt, 1/Δt, ΔV) |
| Log | CSV recording of every reading (comma or semicolon format), the recordings to share or delete; also in the Files app under On My iPhone › 121GW. Voice notes (switch on the Log page, from 1.1): while recording, what you say is recognised on the iPhone only and written into a `note` column, in the row of the reading nearest to when you began the sentence (a sentence recognised too late for its row, or with no reading near it, gets a row of its own); no audio is kept. Trigger (on the Log page, from 1.2; issue 40): which readings get a row, by the meter's own rules (every reading, a fixed interval, on change by a number of counts, on a change of the limit verdict, the interval and threshold starting from the meter's In and Ch as last read) or on voice, a row only where a sentence is placed; the live display, statistics and trend still get every reading |
| Card | the meter's SD card on the page Ld-bt (from F-1.33 the app shows that page itself for each operation and the page before again afterwards; the meter settings then work on any screen): list, download (every window checked with a CRC-32, READZ packed reads from F-1.32, a packed piece that never unpacks to its CRC-32 read plain instead (F-1.32 to F-1.46 packed bytes 144 to 255 wrongly in some pieces), careful small pieces on the old BLE112 module), delete (cal.bin, EEVBlog.bin, BTLOAD.TMP protected), free space, sync to a folder, format (type FORMAT); leave page Ld from the phone (F-1.17) |
| Meter | firmware and bootloader versions, the update notice (Update both / Firmware only / Bootloader only / Later), every published release to install (also older ones, with the companion's warnings and INSTALL confirmation), a `.bin` file of your own (checked as the meter checks it), the clock (NTP sync, optionally on every connection), the meter's SETUP settings, the transfer diagnosis, the link details, a shareable diagnosis report, the event log |
| Module | on the Meter page, only with our own firmware of the old module (from 1.3.6): its state, name, transmit power and speed; backup, install and restore of its firmware through the meter (speed change and install need a meter firmware built with BLE_BAUD_PROBE = 1) |
| Link | version and bootloader questions at each connection, page Ld detection, the heartbeat 0xFE / 0xFD (F-1.26) with the alive check and reconnection, "meter offline" after a minute, link 2 with its adaptive pace on the old BLE112 module (F-1.31), our own firmware of that module known by its own service and used at full speed without link 2, extended link diagnosis (F-1.15) and the clock measurement (F-1.17) in the report |
| Updates | over Bluetooth through the two-part bootloader's update mode (packed from B-1.15), or through the SD card with EEVblog's bootloader (page Ld-bt, then the key sequence), the first two-part bootloader install through Ld-bt (F-1.03 on); release archives checked against their published SHA-256 |

The meter accepts one Bluetooth connection at a time: close the desktop companion or any other Bluetooth app for the
meter first.  Turn Bluetooth on at the meter with a long press of PEAK.  The app keeps the connection and a recording
running in the background (Bluetooth background mode).

## Layout

    Package.swift            Meter121Kit: the protocol, no CoreBluetooth or SwiftUI (builds and is tested on Linux too)
    Sources/Meter121Kit/     Frames, Link2, Display, Keys, Clock, Session, Versions, Transfer, Card, MeterSettings,
                             Releases (zip, SHA-256, install plan), Derived, Module, Digits, ReadingColor
    Tests/Meter121KitTests/  ported from the companion's tests, with fake meters for the transfers, card and settings
    App/Meter121.xcodeproj   the app for iPhone and iPad (Xcode 16 or newer, iOS / iPadOS 17 or newer)
    App/Meter121/            Link (CoreBluetooth, NTP), Model (the controller, recording, updates, report), Views

## Build and run

1. Open `App/Meter121.xcodeproj` in Xcode 16 or newer (it picks up the local package `Meter121Kit` by itself).
2. Target Meter121 › Signing & Capabilities: choose your team (a free Apple ID works for your own phone).  Change the
   bundle identifier `io.github.zombu4.meter121` if Xcode says it is taken.
3. Choose your iPhone or iPad as the run destination and press Run.  The simulator has no Bluetooth: it shows the pages only.

The protocol tests run without Xcode:

    swift test

## Status

Verified working: built in Xcode 27 and run on an iPhone 17 Pro Max with a 121GW on firmware F-1.34 and bootloader
B-1.16 (live readings, statistics, trend, release list), in portrait and landscape.  The protocol package passes its
47 tests (`swift test`).  iPad (1.3): the layouts were checked on the simulators (iPad Pro 13-inch and 11-inch, iPad
mini, portrait and landscape, a narrow Split View window); the simulator has no Bluetooth, so not yet with a meter on an
iPad.

## Licence

See [LICENSE](LICENSE): free for personal, school and non-profit use; no sale or bundling except by the copyright
holder and EEVblog.
