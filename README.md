# ScreenDimmer

A tiny macOS menu-bar app that dims every window except the one you're working in — so the
frontmost window stands out and everything behind it fades back.

- Menu bar toggle (moon icon) and an intensity slider (0–90%)
- Works across multiple displays and Spaces; stays out of full-screen apps
- Click-through overlay — dimmed windows are still clickable
- No Accessibility or Screen Recording permission required
- Launch at Login option
- Single Swift file, no dependencies, **no Xcode required**

## Requirements

- macOS 13 Ventura or later (Apple Silicon or Intel)
- Xcode Command Line Tools — if you don't have them:

  ```sh
  xcode-select --install
  ```

## Install / update (one line)

```sh
curl -fsSL https://raw.githubusercontent.com/nhatphat/screen-dimming/main/install.sh | bash
```

Downloads the source to `~/Library/Application Support/ScreenDimmer/src`, builds it, installs
`~/Applications/ScreenDimmer.app` and launches it. Run the same command again to update.

## Build from a clone

```sh
git clone https://github.com/nhatphat/screen-dimming.git
cd screen-dimming
./build.sh
```

This compiles the app, installs it to `~/Applications/ScreenDimmer.app` and launches it.
Look for the moon icon in the menu bar.

Other options:

| Command              | What it does                                                    |
| -------------------- | --------------------------------------------------------------- |
| `./build.sh`         | Build for this Mac, install to `~/Applications`, launch          |
| `./build.sh --build` | Build only → `build/ScreenDimmer.app`                           |
| `./build.sh --zip`   | Universal (arm64 + x86_64) build → `build/ScreenDimmer.zip`     |

To update, `git pull` and run `./build.sh` again.

## How it works

ScreenDimmer places one borderless, click-through, semi-transparent black window on each
display, at the normal window level. Whenever the active app or its front window changes,
the overlay is re-ordered to sit **directly below** that window, so everything beneath it
appears dimmed.

- **Front window** — found with `CGWindowListCopyWindowInfo`. Windows that enclose it from the
  same app (full-screen toolbar strips, sheets) are treated as one window.
- **Spaces** — the overlay follows the active Space, and the WindowServer Spaces API
  (`SkyLight`, the same private API used by Hammerspoon's `hs.spaces` and yabai) tells it
  which Space each display shows and which Space a window is on. Full-screen Spaces are never
  dimmed, and other desktops (including their Mission Control previews) stay undimmed. If the
  API is ever unavailable, it falls back to window-geometry heuristics.
- **Self-correcting** — every 0.25 s it checks the real window stacking and re-orders the
  overlay if a Space switch pushed it out of place.
- When you click the desktop, or the active app has no window on the current Space, dimming
  is hidden until you focus a window.

Neither API needs Accessibility or Screen Recording permission.

### Troubleshooting

Each change of state is logged. To see what the app decided:

```sh
/usr/bin/log show --last 5m --predicate 'subsystem == "local.screendimmer"' --style compact
```

## Uninstall

Quit from the menu bar, then:

```sh
rm -rf ~/Applications/ScreenDimmer.app "$HOME/Library/Application Support/ScreenDimmer"
defaults delete local.screendimmer
```

## License

[MIT](LICENSE)
