<p align="center">
  <img src="design/tuckbar-social.png" alt="TuckBar, tuck your menu bar away on the displays you choose" width="100%">
</p>

# TuckBar

hide the macos menu bar on the displays you pick. it tucks the bar away so it stops burning into your oled, and brings it back the second you reach for it.

it's auto-hide the dock, but for the menu bar, and per-monitor. macos won't do that on its own. that's the whole reason this exists.

> v0.1, built in the open. issues and ideas welcome.

## why

the menu bar is bright, static, and always on. on an oled that's burn-in. on any screen it's clutter you don't need while you're working.

macos can auto-hide the menu bar, but only everywhere at once. tuckbar makes it per-display. tag your oled, tuck its bar, and your other monitor keeps its bar right where it is.

## the part macos won't do

there's no api to hide the menu bar on one display. so tuckbar does it the honest way: it covers the tagged display's menu-bar strip and fills it with that display's real wallpaper, captured live with screencapturekit. the bar doesn't go black, it just vanishes. the wallpaper runs clean to the top.

reach for the top edge and the cover steps aside so you can use the real bar. move away and it tucks back.

want max protection instead of seamless? flip the cover to solid black, pixels off. or drag the slider and just dim the bar.

> The overlay works on a single display too. TuckBar leaves macOS menu bar and Dock settings unchanged.

## what it does

- tag the displays you want tucked. the rest keep their bar.
- seamless wallpaper cover, solid black, or anywhere between on the dim slider.
- hover the top edge to get the real bar back, then it re-tucks.
- untuck for 5 to 60 minutes when you need the bar for a recording or a finicky app. it re-tucks itself.
- tucks on connect, restores on unplug.
- lives in the menu bar, opens at login if you want, puts everything back when you quit.

## install

tiny swift package, no dependencies. build it:

```bash
git clone https://github.com/uwayss/TuckBar.git
cd TuckBar
./scripts/build-app.sh
open build/TuckBar.app
```

Copy `build/TuckBar.app` to /Applications. For consistent signing across rebuilds, set `SIGNING_IDENTITY` to your Apple Development certificate name or hash before running the build script. The default is ad hoc.

## permissions

- screen recording, for the seamless cover. it reads the wallpaper pixels behind the tagged display's menu bar, that's it. nothing gets recorded or saved. skip it and you just get the black cover.

No Automation permission is required.

## how it works

- Each tagged display gets a click-through overlay with a gap for the camera housing. Hovering over the menu bar starts a 300 ms fade immediately. The cover returns after the pointer leaves and steps aside in full-screen apps.
- capture: screencapturekit grabs the desktop as macos draws it, minus every window, clipped to the strip. that includes the soft gradient macos lays over the top of the wallpaper, so the cover matches what's below it. it re-grabs when the wallpaper or space changes and dissolves to the new one.

## known limits

- The menu bar still reserves its usual space. Windows stop below it.
- the seamless cover needs screen recording. without it you get the black cover.
- dynamic time-of-day wallpapers are best-effort. it re-captures on change, but a slow same-image shift can lag a beat.

## building

```bash
swift build -c release        # compile
./scripts/build-app.sh        # assemble the .app
swift build                   # debug
```

icon and social art regenerate from source, no external tools:

```bash
./scripts/make-icon.sh
swift scripts/make-thumbnail.swift design/tuckbar-social.png
swift scripts/make-screenshots.swift store/screenshots
```

## license

mit. see [LICENSE](LICENSE).

[![As seen on Open Source Alternatives](https://www.opensourcealternatives.to/badge-osa.svg)](https://www.opensourcealternatives.to)
