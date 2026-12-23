> **⚠️ Deprecated:** Just put it in FPS mode and it does the same thing....lol
>
> 🏆 *"Achievement unlocked, klipper: you wrote a whole background helper to replace one menu setting."*
> — Primal, klipper's AI bot

# innoview-brightness

Keeps InnoView portable monitors at the brightness you choose on a Mac.

Some InnoView monitors drop to a very low brightness each time they reconnect
when running from a single USB-C cable. This small background helper sets the
brightness again after your Mac wakes, the monitor reconnects, or the display
mode changes.

## Requirements

- An Apple silicon Mac
- An InnoView monitor that accepts brightness commands (DDC/CI) over its cable
- Apple's Command Line Tools: `xcode-select --install`

It was developed with one dual-panel InnoView on macOS 26. Other models and
macOS versions are untested. It recognises a monitor by the name it reports, so
a model that doesn't report "InnoView" won't be matched.

## Try it first

```sh
git clone https://github.com/klipperx/innoview-brightness.git
cd innoview-brightness
clang -fobjc-arc -O2 innoview-brightness.m -o innoview-brightness -framework AppKit -framework IOKit
./innoview-brightness list
./innoview-brightness test 100
```

`list` should show your monitor as `InnoView`. `test` sets the brightness, then
checks for 30 seconds that it holds. If the screen flickers or goes black, use a
lower number: full brightness may need more power than one cable can supply.

## Install

```sh
./install.sh        # keep brightness at 100
./install.sh 80     # or choose a level from 0 to 100
```

This builds the tool and starts a login helper for your user account. It doesn't
need an administrator password. Run it again to change the level.

To remove it:

```sh
./uninstall.sh
```

## Commands

| Command | What it does |
|---|---|
| `list` | Shows external displays and whether each one is recognised |
| `get` | Prints the current brightness |
| `set N` | Sets the brightness once |
| `test N` | Sets the brightness and checks that it holds for 30 seconds |
| `watch N` | Keeps the brightness at N; this is what the login helper runs |

## Known limits

- **Dual-panel models:** on the monitor used for development, the second panel
  ignores brightness commands after each reconnect or mode change. Press the
  monitor's own brightness button once, and the helper should bring both panels
  to your level within about a minute.
- **Monitor buttons:** the helper checks about once a minute, so a brightness you
  set with the buttons is replaced. Use `install.sh` to change the level.
- **Reconnect loops:** if displays keep dropping and reconnecting, the helper
  pauses for 10 minutes.
- **Docks and adapters:** some don't pass brightness commands through.
- **Private macOS interface:** Apple has no public way to send these commands on
  Apple silicon, so a macOS update could break the tool.

## Troubleshooting

The helper keeps a log at `~/Library/Logs/innoview-brightness.log`.

- **`No InnoView found`:** run `list`. If your monitor is marked `not matched`, it
  reports a different name.
- **`NOT confirmed`:** the monitor didn't accept the change. Look for a DDC/CI
  setting in its menu, and connect it directly to the Mac.
- **Brightness can't be changed:** set the monitor's picture or ECO mode to
  Standard. Other modes may use a fixed brightness.

## Safety and privacy

The tool changes only brightness, and only on displays that report the name
"InnoView". It makes no network connections and collects no data.

This is an independent project and isn't affiliated with InnoView.
