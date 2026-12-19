# Don't Blink (Resident Evil Requiem)

A REFramework Lua mod for Resident Evil Requiem that turns enemies into Weeping Angels / Coil-Heads.

Enemies freeze completely rigid whenever they are inside your camera view with clear line-of-sight, and surge toward you at high speed the moment you look away or get flanked.

## Features

- Line-of-sight freeze: Any tracked enemy in your camera view with unobstructed line-of-sight freezes in place.
- Unseen speed boost: The instant an enemy leaves your view or line-of-sight, it speeds up (default `2.75x`, configurable from `1.0x` to `5.0x`).
- Combat modes: Enemies can be shot and killed while frozen (with normal hit feedback and death animations), or set to "Invincible While Frozen" for more of a challenge.
- Boss, grapple & cutscene safety: Regular enemies and stalkers are affected by default; bosses are optional. Cutscenes, menus, grapples/bites, and melee finishers are automatically released so animations play smoothly.
- In-game settings: REFramework Script Generated UI menu with presets (`Standard`, `Nightmare`, `Coil-Head`) saved to `reframework/data/dont_blink.json`.

## Requirements

- [REFramework](https://github.com/praydog/REFramework-nightly/releases) (`dinput8.dll` placed next to `re9.exe`)

No extra plugins are required.

## Installation

1. Install REFramework by placing `dinput8.dll` into your Resident Evil Requiem game directory.
2. Download the latest release zip and extract the `reframework` folder into your game directory (or install the zip via Fluffy Mod Manager).
3. Launch the game and press `Insert` to open REFramework -> Script Generated UI -> Don't Blink.

## Uninstall

Delete `reframework/autorun/dont_blink.lua` and the `reframework/autorun/dont_blink` folder. Your settings file is `reframework/data/dont_blink.json`.

## Troubleshooting

- If a scripted moment ever seems stuck on a frozen enemy, untick "Enable Don't Blink" in the menu. Every enemy goes back to normal at once.

## License

MIT, see [LICENSE](LICENSE).
