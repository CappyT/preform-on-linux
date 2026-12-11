# PreForm on Linux

Run [Formlabs PreForm](https://formlabs.com/software/preform/) on Linux, including
network printer discovery and connection. PreForm itself is unmodified and comes straight
from formlabs.com; this repo adds the few small pieces Proton is missing.

This is a fork of [vitaminmoo/preform-on-linux](https://github.com/vitaminmoo/preform-on-linux).
It adds: connection to printers found over mDNS, a launcher that no longer hangs after
PreForm closes, GNOME's own title bar, and `--setup` for a downloaded installer.

## Install

```sh
curl -fsSL https://github.com/CappyT/preform-on-linux/releases/latest/download/install.sh | bash
```

PreForm then shows up in your application menu, and as a `preform` command. The installer
downloads the latest PreForm from formlabs.com, and turns off PreForm's data collection
(analytics, diagnostics, model data); turn it on again with Help > Help Improve PreForm.

Everything goes under `~/.local` and needs no root, so it works on immutable systems
(Bazzite, SteamOS, Fedora Silverblue/Kinoite, ...) without layering packages. It needs
`curl` and `tar`; `python3` adds PreForm's icon and, on GNOME, the native title bar.

### From a downloaded installer

To install a specific PreForm version, for example one you downloaded from formlabs.com:

```sh
bash install.sh --setup ~/Downloads/PreForm_3.65.2.676.exe
```

On an existing install, `--setup` runs that installer again, over the current version.

### Beta

To install the [public beta](https://downloads.formlabs.com/PreForm/Beta/preform.exe)
instead, or alongside the release as `preform-beta`:

```sh
curl -fsSL https://github.com/CappyT/preform-on-linux/releases/latest/download/install.sh | bash -s -- --beta
```

### Updating and uninstalling

PreForm updates itself as usual. Running the install command again refreshes this
repo's pieces without reinstalling PreForm.

To remove everything, including PreForm's settings and sign-in (add `--beta` to remove
the beta):

```sh
curl -fsSL https://github.com/CappyT/preform-on-linux/releases/latest/download/install.sh | bash -s -- --uninstall
```

Prefer to read the script first? Download [`install.sh`](install.sh) and run
`bash install.sh [--beta] [--setup FILE] [--uninstall]`.

### Steam and Steam Deck

After installing, you can add PreForm to Steam with **Add a Non-Steam Game** → Browse →
`~/.local/share/preform-on-linux/bin/preform`. Leave Proton/compatibility *off* for it:
the launcher runs Proton itself. (Not tested yet.)

## Status

Tested on Fedora 44 with PreForm 3.64.1 (release) and 3.65.0 (beta), on GE-Proton 10,
GE-Proton 11 and Proton Hotfix, and on Fedora 45 GNOME (Wayland) with PreForm 3.65.2 on
GE-Proton11-17 (AMD, radeonsi OpenGL 4.6):

- Works: startup, sign-in, Dashboard, opening models, orientation, supports, layout and
  slicing.
- Works: printer discovery over mDNS and connection to the printers it finds, and
  connection by IP address. Tested against a printer simulator (see
  [docs/TECHNICAL.md](docs/TECHNICAL.md#testing-without-a-printer)): PreForm lists it as
  "Ready to print" and reads its status, tank and cartridge.
- Not tested yet: sending a job to a real printer, and USB. Reports welcome.

## How it works

PreForm is Windows/macOS only, but its Windows build runs under
[Proton](https://github.com/ValveSoftware/Proton) once two gaps in Proton are filled:

| Shim | Without it | What it does |
|---|---|---|
| `icuuc.dll` | Launcher exits silently: `Qt6Core.dll` can't find `icuuc.dll` | Forwards to the `icu.dll` Proton already ships, the way Windows' own `icuuc.dll` does. Only needed before GE-Proton 11, and on Valve's Proton, which still lacks it. |
| `dnsapi.dll` | Crash at startup: `unimplemented function DNSAPI.dll.DnsStartMulticastQuery`; with a stub, no printers, or printers found but never connected | Proxies Wine's `dnsapi` and implements mDNS, so printers on your network show up. Also resolves `<printer>.local` names over mDNS in `getaddrinfo`, which the Steam Runtime container can't do, so PreForm can connect to them. Also reapplies the window size and position that PreForm saves but loses at startup |

Prebuilt shims are on the [releases page](https://github.com/CappyT/preform-on-linux/releases),
built by CI from the source in [`shims/`](shims). See
[docs/TECHNICAL.md](docs/TECHNICAL.md) for the details.

`install.sh`:

- Uses [umu-launcher](https://github.com/Open-Wine-Components/umu-launcher), which runs
  Proton outside Steam; if `umu-run` isn't installed, it downloads umu's standalone
  release. umu fetches the latest GE-Proton on first run (set `PROTONPATH` to use
  another Proton).
- Downloads PreForm from formlabs.com and runs its installer silently, in its own
  prefix under `~/.local/share/preform-on-linux/`.
- In a new prefix, answers PreForm's data collection question with "no" for analytics,
  diagnostics and model data, so PreForm starts without asking.
  A prefix that already has an answer keeps it.
- Adds the shims, a launcher that keeps `dnsapi.dll` in place across PreForm's
  self-updates, and a menu entry with PreForm's own icon (extracted from your copy;
  no Formlabs artwork is redistributed here).
- The launcher ends the Formlabs updater left over from the last session. Under Wine it
  never exits by itself, and Proton waits for it before it starts PreForm again. When
  PreForm is already open, files you open go to the open window.
- On GNOME, uses a patched copy of GE-Proton so GNOME draws PreForm's title bar instead of
  Wine's Windows-style one.
- Registers the launcher for `preform://` links, so **Sign in with browser** returns to
  PreForm.
- Sets the menu font to your desktop's UI font at 10 pt, instead of Wine's Tahoma 8 pt.

## Install by hand

The same steps as `install.sh`, with [umu-launcher](https://github.com/Open-Wine-Components/umu-launcher):

```sh
export WINEPREFIX=~/Games/preform GAMEID=umu-preform PROTONPATH=GE-Proton
rel=https://github.com/CappyT/preform-on-linux/releases/latest/download
app="$WINEPREFIX/drive_c/Program Files/Formlabs/PreForm"

# 1. Install PreForm
curl -LO https://downloads.formlabs.com/PreForm/Release/preform.exe
umu-run preform.exe /quiet /norestart

# 2. Add the shims (GE-Proton 11+ already has icuuc.dll)
sys32="$WINEPREFIX/drive_c/windows/system32"
[ -e "$sys32/icuuc.dll" ] || curl -L -o "$sys32/icuuc.dll" "$rel/icuuc.dll"
for d in "$app"/*/; do
    [ -f "$d/PreForm.exe" ] && curl -L -o "$d/dnsapi.dll" "$rel/dnsapi.dll"
done

# 3. Run
WINEDLLOVERRIDES=dnsapi=n,b QTWEBENGINE_CHROMIUM_FLAGS=--no-sandbox \
    umu-run "$app/PreFormLauncher.exe"
```

After PreForm updates itself, repeat the `dnsapi.dll` loop for the new version folder.
For the beta, download `https://downloads.formlabs.com/PreForm/Beta/preform.exe` and
use `Formlabs/PreForm-beta` in the paths.

## Lutris (alternative)

[`install.sh`](#install) is the supported way to install. If you'd rather manage PreForm
from Lutris, the [`lutris/`](lutris) installers set up the same shims (plus Lutris art);
run `lutris -i <url>` with the `preform.yaml` or `preform-beta.yaml` URL from the
[latest release](https://github.com/CappyT/preform-on-linux/releases/latest).
They need a Proton build as Lutris's Wine version (the default, GE-Proton, works).

## Troubleshooting

PreForm's log is at
`<prefix>/drive_c/users/steamuser/AppData/Local/Formlabs/PreForm/Logs/log.txt`
(the prefix is `~/.local/share/preform-on-linux/release` or `.../beta` with
`install.sh`).

| Symptom | Cause |
|---|---|
| Launcher exits immediately, no window | No `icuuc.dll` in `system32`, or not running under Proton. Run with `WINEDEBUG=err` to see `icuuc.dll ... not found`. |
| Crash: `unimplemented function DNSAPI.dll.DnsStartMulticastQuery` | `dnsapi.dll` isn't next to the `PreForm.exe` being run (often after an update), or the `dnsapi=n,b` override is missing. |
| Log says `DnsStartMulticastQuery failed with status 120` | An old copy of the shim that only stubs discovery. Update `dnsapi.dll`. |
| No printers found | Check the printer is visible to Linux: `avahi-browse -rt _formlabs_formule._tcp`. If it is, check your firewall allows UDP 5353 (mDNS). |
| Log shows `service added: "<printer>"`, but the printer never shows up as connected | An older `dnsapi.dll` without the `.local` resolver. Run the install command again. To connect without mDNS, use **Add printer** and its IP address. |
| Second start does nothing after PreForm was closed | A leftover `FormlabsUpdate.exe` holds the old Proton session. The `install.sh` launcher ends it; with your own launcher, end that prefix's session with Proton's `wineserver -k` (and `WINEPREFIX` set to the prefix). |
| **Sign in with browser**: the browser finds no app for the `preform://` link | An install from before the link handler. Run the install command again. |
| PreForm reopens 500 pixels high, centered | An older `dnsapi.dll` without the window fix. Run the install command again. |
| Windows-style title bar on GNOME | `PROTONPATH` was set when `install.sh` ran, or the patch failed (the installer printed a warning). See [docs/TECHNICAL.md](docs/TECHNICAL.md#4-gnome-title-bar). |
| `out of memory ... size 800000000`, then a breakpoint | An address-space limit (`ulimit -v`). Qt WebEngine reserves about 32 GiB; run without the limit. |
| Blank or crashing web views | `QTWEBENGINE_CHROMIUM_FLAGS=--no-sandbox` not set. |
| White splash screen while PreForm loads | Qt Quick's threaded render loop under Wine. The `install.sh` launcher sets `QSG_RENDER_LOOP=basic`; with your own launcher, set it there. If the 3D view feels slower with large models, try `QSG_RENDER_LOOP=threaded preform` and report it. |

## What's in this repo

| Path | |
|---|---|
| [`install.sh`](install.sh) | The installer above |
| [`lutris/`](lutris) | Alternative Lutris installers, and the icon/art generator `install.sh` also uses |
| [`shims/icuuc`](shims/icuuc) | `icuuc.dll`: export forwarders to Proton's `icu.dll` |
| [`shims/dnsapi`](shims/dnsapi) | `dnsapi.dll`: proxy for Wine's `dnsapi` with an mDNS querier (`mdns.c`), the `.local` `getaddrinfo` hook (`resolve.c`) and the window geometry fix (`window.c`) |
| [`tests/`](tests) | `make test`: checks the `.local` resolver in a Proton prefix |
| [`tools/`](tools) | Regenerate the shims' export lists from a Proton install; the GNOME title bar patch for GE-Proton |
| [`docs/TECHNICAL.md`](docs/TECHNICAL.md) | How PreForm uses these APIs, and how the shims work |
| [`docs/UPSTREAM.md`](docs/UPSTREAM.md) | What Proton, Wine and Formlabs could change so no shims are needed |

## Building the shims

Needs `x86_64-w64-mingw32-gcc` (Fedora: `mingw64-gcc`).

```sh
make            # build/icuuc.dll, build/dnsapi.dll
make test       # .local resolver check; needs an install.sh install and avahi-tools
make regen PROTON=~/.local/share/Steam/steamapps/common/Proton\ Hotfix   # refresh export lists
```

To try `install.sh` with local builds, put `icuuc.dll`, `dnsapi.dll`,
`lutris/preform-art.py` and `tools/patch-winex11-decorations.py` in one folder and run
`PREFORM_SHIMS_DIR=<folder> bash install.sh`.

CI builds the DLLs and lints the scripts on every push. Pushing a `v*` tag attaches the
DLLs, `install.sh`, the Lutris installers, `preform-art.py` and
`patch-winex11-decorations.py` to a GitHub release. A weekly job checks that the title bar
patch still applies to the newest GE-Proton.

## License

[MIT](LICENSE). PreForm is a trademark of Formlabs; this project isn't affiliated with
or endorsed by Formlabs.
