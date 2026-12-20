# Pigeon Remote (iOS companion app)

Controls Pigeon Clock and Pigeon Marquee devices over the Control API
(`../PigeonOS_0.13_Development/docs/control_api_v1.md`). SwiftUI, iOS 17+. Runs on iPhone and iPad.

    brew install xcodegen
    cd PigeonApp && xcodegen generate && open Pigeon.xcodeproj

The project file is generated from `project.yml`; don't edit `Pigeon.xcodeproj` by hand.

Try it against a Mac: start PigeonOS with `PIGEON_CONTROL_API=1`, read the code from
Settings > Pigeon (or `pigeon.control_api.pairing_code()`), then Devices > + in the app.

Implemented: discovery (Bonjour), claim with the on-screen code, a device list that shows what each
Pigeon is playing (the title's logo over its backdrop, or the song over its album art), live search and
pin/clear via `/search/*`, and SSE updates. Swipe a Pigeon left in the list to delete it from this device.

Each Pigeon's page is two buttons:

- **Pigeon Clock Settings**, drawn as whatever the Pigeon is showing (`PigeonScreen`, fed by
  `PigeonLiveModel`). Inside, each screen is a button drawn as itself: Clock (hours, face, temperature,
  zip, time zone), Now Playing (fix or pick a title), Visualizer (each one previewed in the theme color)
  and Sports (`/sports*`). All but the clock have a switch beside them (`/screens`), and the Clock and
  Visualizer pages have a lock that hides every other screen until it is turned off. With nothing
  playing or no game on, those two buttons show a sample. Firmware before `/screens` only has the sports
  switch and the visualizer lock.
- **System**: display and theme (brightness, theme color), name, rooms, Now Playing History, status,
  update, factory reset, restart, remove.

A Pigeon with no network (a new one, or one showing "Wi-Fi lost") puts its own setup hotspot in the QR
code. Setup joins it (`NEHotspotConfiguration`, so the App ID needs the Hotspot Configuration capability;
`Pigeon/Pigeon.entitlements`), pairs over it, sends the home Wi-Fi (`PUT /wifi`), then finds the Pigeon on
the home network and carries on. A failed join comes back to the network list with the Pigeon's reason.
The hotspot join only works on a real iPhone or iPad, not the Simulator.

Each Pigeon's pages wear its theme color (`ThemeStore`); the Devices list belongs to no Pigeon, so it
stays Pigeon blue with a white +, and shows each Pigeon's color as a dot by its name.

Away from a Pigeon's network the app keeps showing it: the last answers to its settings, rooms, history,
visualizer and sports reads are kept per Pigeon (`ResponseCache`, in Caches), the page says "Not
connected", and it reloads by itself once the Pigeon answers again (`Connectivity`). What is playing is
never shown from memory. System › Send Developer Feedback drafts an email to hello@thepigeonlabs.com. Removing a title from Now Playing History
(`/history`) also purges it from Pigeon Report. The visualizer previews are sprite sheets in
`Pigeon/Resources/VizPreviews`, drawn by the device's own renderer: rebuild them with
`pigeonSystem/.venv/bin/python -m pigeon.tools_build_viz_previews` when a visualizer's look changes.
