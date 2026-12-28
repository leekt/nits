# nits

Control your external monitor from the Mac menu bar: brightness, contrast, color, input and more, over DDC/CI. A small, fast replacement for vendor display managers.

Works with monitors that support DDC/CI (enable it in the monitor's on-screen menu). Built and tested on a Dell U2725QE with Apple Silicon.

## Install

Download `Nits-<version>.dmg` from Releases, open it, and drag **Nits** onto **Applications**.

The app isn't notarized by Apple yet, so the first launch is blocked. Open it once, then go to
**System Settings → Privacy & Security** and click **Open Anyway**.

Apple Silicon only for now.

## Build from source

```sh
./build-app.sh            # needs only Xcode command line tools (swiftc)
                          # makes build/Nits.app and build/Nits-<version>.dmg
./build-app.sh install    # also copies it to ~/Applications, starts it, and sets it to launch at login
```

**Launch at login** in the menu turns starting with your Mac on or off.

## CLI

The app's binary is also the command line tool: run it with arguments.

```sh
ln -s ~/Applications/Nits.app/Contents/MacOS/Nits /usr/local/bin/nits   # or anywhere on your PATH

nits status                   # monitors: brightness, contrast, input
nits list                     # monitor indexes and names
nits caps                     # what your monitor says it supports
nits get brightness
nits set brightness 40
nits set input hdmi           # usbc | tb | dp | hdmi, or a raw code
nits -d 1 set contrast 60     # only monitor 1
nits set 0x87 50              # any raw VCP code
nits login on                 # launch the menu-bar app at login (or: off)
```

| Feature | Name | Values |
|---|---|---|
| Brightness, contrast, sharpness | `brightness` `contrast` `sharpness` | 0–100 |
| Red / green / blue gain | `red` `green` `blue` | 0–100 |
| Color preset | `preset` | 1 sRGB, 4 5000K, 5 6500K, 6 7500K, 8 9300K, 9 10000K, 11/12 User 1/2 |
| Preset mode | `mode` | 0 Standard, 3 Movie, 5 Game |
| Auto brightness | `autobright` | 1 off, 2 on |
| Input | `input` | `usbc`/`tb` (0x19), `dp` (0x0F), `hdmi` (0x11) |
| On-screen menu language | `language` | 2 English, 3 French, 4 German, 6 Japanese, 9 Russian, 10 Spanish, 13 Chinese, 14 Portuguese |
| Power | `power` | 1 on, 4 standby, 5 off |
| Resets | `reset-picture` `reset-color` `reset` | 1 (`reset` is a full factory reset) |
| Info (read-only) | `firmware` `refresh` | refresh is in 0.01 Hz |

Value tables are for the Dell U2725QE. Other monitors may use different codes: check `nits caps`.

## Known issues

- DDC reads are sometimes garbled or refused. They are checked and retried; the app shows `–` if a read still fails.
- The monitor isn't polled, so changes made with its own buttons show after **Refresh**.

## License

MIT
