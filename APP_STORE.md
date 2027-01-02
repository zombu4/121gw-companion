# App Store submission texts

Privacy policy URL: https://github.com/zombu4/121GW-Open-Firmware/blob/main/PRIVACY.md

App Privacy (App Store Connect): Data Not Collected (voice notes: on-device speech recognition, no audio kept, nothing
sent).

Export compliance: answered in the app (ITSAppUsesNonExemptEncryption = NO; only the HTTPS built into iOS).

Review note (App Review Information, Notes):

> Free companion app for the EEVblog 121GW multimeter. It connects to the meter over Bluetooth to show live readings,
> a trend graph, recordings to CSV, the meter's SD card and firmware updates. It needs a 121GW meter to show readings;
> without one, the app opens and shows "not connected". No account, no ads, no in-app purchases, no data collected. A
> video of the app working with the meter is attached.

Review note, version 1.1 (added):

> Version 1.1 adds voice notes: on the Log page, switch "Voice notes" on and press Record; what the user says while
> recording is recognised on the device (SpeechAnalyzer with SpeechTranscriber on iOS 26 and newer,
> SFSpeechRecognizer with requiresOnDeviceRecognition before) and written into a
> "note" column of the CSV recording. The microphone is used only while a recording with voice notes runs; the
> "audio" background mode keeps it listening when the screen locks during such a recording. No audio is stored or
> sent.

What's new in 1.1:

> Voice notes: while you record, say what you are measuring. Your words are recognised on your iPhone and written into
> the recording next to the readings, in the row where you began speaking. No audio is kept and nothing leaves the
> phone.

Review note, version 1.3 (added):

> Version 1.3 adds the iPad: the app runs natively on iPad with its own full-screen layout (a large display, the
> statistics, trend and keys arranged for portrait and landscape; the scope fills the screen). The iPhone layout is
> unchanged. Without a 121GW meter the app opens and shows "not connected".

What's new in 1.3:

> Now on iPad, full screen: a large meter display with statistics, trend and keys arranged for the iPad in portrait and
> landscape, and a scope that fills the screen. On iPhone nothing changes.

What's new in 1.3.2:

> Updates report what really happened when an answer goes missing: a first bootloader install that stalls stops with
> that error at once, and an update whose last answer is lost while the meter restarts is judged by what the meter
> reports afterwards instead of being shown as failed. Firmware and bootloader files are downloaded fresh for every
> update and fully checked. Every recorded row is written to the file at once.

What's new in 1.3.3:

> SD card downloads get through when the phone's Bluetooth loses parts of the meter's answers (meters with the old
> Bluetooth module): card data now comes in small pieces that shrink after a lost one and grow again after good ones,
> and each request waits only as long as its own answer takes.

What's new in 1.3.5:

> The app now also knows a 121GW with the old Bluetooth module that runs the open module firmware, and moves files to
> and from the meter's SD card faster there, firmware updates too. Meters with the original Bluetooth firmware and
> meters with the newer module work as before. The Meter page and the problem report name the Bluetooth module and the
> version of the open module firmware. A packed part of a card file
> that never unpacks correctly (firmware F-1.32 to F-1.46) is read unpacked instead of stopping the download.

What's new in 1.3.4:

> No more walking the meter to page Ld by hand: with firmware F-1.33 or newer the app shows page Ld itself for each
> SD card operation and afterwards the page the meter showed before; the meter settings are read and changed on any
> screen. On meters with the old Bluetooth module a card piece that lost part of its answer is asked for again as
> soon as the meter goes quiet, instead of after the full wait. The link-2 request is no longer sent twice (firmware
> F-1.31 to F-1.40 then went silent), and the app frees a meter that is stuck this way. A bootloader file of your own
> is installed only with its version; B-0.00 is refused. The diagnosis names the card read stalls of firmware F-1.39
> and F-1.40.

What's new in 1.3.6:

> A Module page for a meter whose old Bluetooth module runs the open module firmware: it shows the module's state,
> changes its name and transmit power, and, with a meter firmware built for it, changes its speed, backs up its
> firmware and installs or restores it through the meter. The page appears on the Meter page only for that module.

What's new in 1.3.7:

> The meter settings show "Bluetooth at power-on" (off or on) and change it, for meter firmware F-1.54 or newer: with
> on, the meter switches Bluetooth on at every start; with off, the default, it starts with Bluetooth off.

What's new in 1.3.8:

> A Clock test on the Meter page, for meter firmware F-1.55 or newer: the meter times its clock chip for 60 seconds
> while you leave it alone, then the app shows whether the clock runs right and makes a log file to share.

What's new in 1.3.9:

> The meter settings show "Range while logging" (fixed or autorange) and change it, for meter firmware F-1.56 or newer:
> with fixed, the default, a log keeps the range it starts on; with autorange the meter keeps ranging while it logs.

What's new in 1.3.10:

> A new app setting, "Reading": LCD (the default, as before), Plain, or Plain with a slashed 0, for the main reading
> and the small display. The small display now shows "off" in full and the colon of the meter's time.

What's new in 1.3.11:

> A new app setting, "Reading colour": Auto (yellow in dark mode, near-black in light mode), ten colours, or your own
> colour, kept for the dark and the light mode apart. In light mode the app's yellow text is a dark gold. The decimal
> point is bigger, and a reading kept after the connection ends is dimmed evenly.
