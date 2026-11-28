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
appears dimmed. The front window is found with `CGWindowListCopyWindowInfo`, which is why no
extra permissions are needed.

When you click the desktop (no active window), dimming is temporarily hidden.

## Uninstall

Quit from the menu bar, then:

```sh
rm -rf ~/Applications/ScreenDimmer.app "$HOME/Library/Application Support/ScreenDimmer"
defaults delete local.screendimmer
```

## License

[MIT](LICENSE)
