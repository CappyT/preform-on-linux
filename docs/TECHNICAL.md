# How the shims work

PreForm (tested: 3.64.1.664 and 3.65.2.676 release, 3.65.0.1063 beta) installs fine under
Proton, but won't start without two shim DLLs. With them it runs, finds printers on the LAN
via mDNS and connects to them. Tested with Proton Hotfix, GE-Proton10-25, GE-Proton11-9 and
GE-Proton11-17, via umu and Lutris.

Install layout (the release goes to `PreForm\`, the beta bundle to `PreForm-beta\`;
the Burn bundle ignores `InstallFolder=`):

```
C:\Program Files\Formlabs\PreForm\
    PreFormLauncher.exe          <- picks the newest version dir and runs it
    Qt6Core.dll, msvcp140*.dll, vcruntime140*.dll
    3.64.1.664\
        PreForm.exe, Qt6*.dll, QtWebEngineProcess.exe, ...
        dnsapi.dll               <- shim #2, copied in by the launcher / prelaunch.sh
C:\windows\system32\
    icuuc.dll                    <- shim #1
```

## 1. `icuuc.dll`: ICU forwarder

### Symptom

The launcher exits immediately and no window ever appears. With `WINEDEBUG=err`:

```
err:module:import_dll Library icuuc.dll (which is needed by L"...\PreForm\Qt6Core.dll") not found
err:module:import_dll Library Qt6Core.dll (which is needed by L"...\PreFormLauncher.exe") not found
err:module:loader_init Importing dlls for L"...\PreFormLauncher.exe" failed, status c0000135
```

### Cause

Both copies of `Qt6Core.dll` (the launcher's and the one in the version dir) were built
against the ICU that ships with Windows 10 1903+. Windows provides that ICU as `icu.dll`
plus `icuuc.dll`/`icuin.dll` forwarders, all exporting **unversioned** names
(`u_strToUpper`, `ucnv_open`, ...). Proton ships a builtin `icu.dll` that exports the
same unversioned names (Valve's `dlls/icu`, forwarding to official ICU binaries), plus
`icuuc68.dll` (versioned names, so no use here). It does not ship `icuuc.dll`. Upstream
Wine ships no ICU at all, which is why this needs a Proton build.

Qt6Core imports 22 symbols from `icuuc.dll`. All 22 are exported by Proton's `icu.dll`.

### Fix

`shims/icuuc` is a data-only PE DLL whose export table forwards every `icu.dll` export
(1031 of them) to `icu.<name>`, the same way the real Windows `icuuc.dll` works. Copying
`icu.dll` to `icuuc.dll` doesn't work: it's a Wine builtin (`Wine builtin DLL` marker),
so under a different name the loader would look for a nonexistent builtin `icuuc`.

It goes in `system32` (64-bit only, because PreForm is x64-only). Proton doesn't manage
that filename, so prefix updates leave it alone.

GE-Proton 11 ships its own `icuuc.dll` and `icuin.dll`, forwarders to `icu.dll` like
ours, as symlinks from `system32` into the Proton install. Its `icuuc.dll` covers all 22
symbols Qt6Core needs, so the installers only add ours when `system32\icuuc.dll` doesn't
exist, and never write through the symlink. Valve's Proton (Hotfix, Experimental 11, as of
October 2026) doesn't ship one.

`make regen PROTON=...` regenerates `icuuc.def` from a Proton's `icu.dll`. The export
list is identical in Proton Hotfix, Proton Experimental and GE-Proton10-25.

## 2. `dnsapi.dll`: proxy that implements mDNS

### Symptom

With `icuuc.dll` in place, `PreForm.exe` loads and then dies:

```
Unhandled exception: unimplemented function DNSAPI.dll.DnsStartMulticastQuery called in 64-bit code
```

### Cause

PreForm discovers printers with `DnsStartMulticastQuery`/`DnsStopMulticastQuery`. On
Windows these hand the query to the DNS Client service, which owns UDP 5353 and calls
back with each answer. Proton's `dnsapi` doesn't export them at all, so the loader binds
the import to a placeholder that aborts when called. Upstream Wine 11.13+ exports stubs
that return success without doing anything
([MR 11307](https://gitlab.winehq.org/wine/wine/-/merge_requests/11307), filed for
PreForm), which avoids the crash but still never finds a printer.

DNSAPI imports across the PreForm binaries:

| Module | Imports |
|---|---|
| `PreForm.exe` | `DnsFree`, `DnsStartMulticastQuery`, `DnsStopMulticastQuery` |
| `WinFormPreviewer.dll` | `DnsStopMulticastQuery` |
| `Qt6Network.dll` | `DnsFree`, `DnsQueryEx`, `DnsExtractRecordsFromMessage_W`, `DnsWriteQuestionToBuffer_W` |

What PreForm does with it (`MdnsBrowser_win.cpp`, from the disassembly):

- One request: version 1, `_formlabs_formule._tcp.local`, type PTR, any interface. The
  request is on the stack; the `MDNS_QUERY_HANDLE` is a member of the browser object.
- The callback ignores everything but PTR records. It takes `Data.PTR.pNameHost`, strips
  the `._formlabs_formule._tcp.local` suffix, emits the instance name (e.g.
  `Form4-SillyName`), and frees the list with `DnsFree(..., DnsFreeRecordList)`.
- It calls `DnsStopMulticastQuery` and frees the browser object right after, so Stop must
  not return while a callback might still run.

### Fix

`shims/dnsapi` is a proxy `dnsapi.dll` placed next to `PreForm.exe` and preferred over the
builtin with `WINEDLLOVERRIDES=dnsapi=n,b`.

- `mdns.c` implements both functions as a small RFC 6762 continuous querier on Winsock,
  IPv4 only. One thread per query: it binds UDP 5353 with `SO_REUSEADDR` (shared with
  avahi-daemon, which also sets it), joins 224.0.0.251 on every up interface, and sends
  the question at 0, 1, 2, 4, ... seconds, capped at 60. If 5353 can't be shared, it
  falls back to an ephemeral port and legacy unicast responses (RFC 6762 §6.7).
- Each response that answers the question becomes a `DNS_RECORDW` list (answers first,
  then any PTR/SRV/A/AAAA/TXT it carried) passed to the callback. Records with TTL 0
  (goodbyes) are dropped. The list is built locally and then copied with the real
  dnsapi's `DnsRecordSetCopyEx`, so the caller can free it with Wine's `DnsFree`.
- `DnsStopMulticastQuery` signals the thread and waits for it, unless it's called from
  inside the callback, in which case the thread cleans up after itself.
- Every other export of Wine's `dnsapi` (131 of them) is an asm `jmp *real[i](%rip)`
  thunk (`thunks.S`). `DllMain` fills `real[]` with `LoadLibraryW(<system32>\dnsapi.dll)`
  and `GetProcAddress`. Loading the system copy by full path gives us the builtin, not
  ourselves, because the module path differs. Export forwarders (`X = dnsapi.X`) wouldn't
  work here, because they'd resolve back to the proxy.

`thunks.S`, `dnsapi.def` and `exports.h` are generated by `tools/gen-dnsapi.py` from a
Proton's `dnsapi.dll` (`make regen`). The export list matches across Proton Hotfix,
Experimental and GE-Proton10-25.

### Connecting to a discovered printer

Discovery gives PreForm only the instance name. To connect, PreForm sends an mDNS A query
for `<name>.local` through `DnsStartMulticastQuery`, then resolves the same name again
with ws2_32's `getaddrinfo` and opens TCP port 35 (`WINEDEBUG=+winsock` shows
`getaddrinfo node "form4-sillyname.local"`). Windows resolves `.local` names over mDNS
inside `getaddrinfo`. Wine passes the name to the host's `getaddrinfo`. umu and Lutris
run Proton in the Steam Runtime container, whose `/etc/nsswitch.conf` is
`hosts: files myhostname dns`, with no `nss-mdns`. The lookup fails with
`WSATRY_AGAIN` (11002), and the printer is listed in the log but never connects.

`resolve.c` closes that gap. The first `DnsStartMulticastQuery` call walks the import
table of every loaded module and points each slot that holds ws2_32's `getaddrinfo` at
`hook_getaddrinfo`. PreForm browses before it resolves, and by then the modules that
import `getaddrinfo` (`PreForm.exe` and `Qt6Network.dll`, among others) are loaded and
bound.
For a `.local` name (IPv4 or unspecified family, no `AI_NUMERICHOST`) the hook runs a
one-shot A query with the querier above, waits up to 2 seconds, and calls the real
`getaddrinfo` with the address as a numeric host. The result is allocated by ws2_32, so
`freeaddrinfo` is unchanged. Other names, and `.local` names without an mDNS answer, go to
the real `getaddrinfo`. With `AI_CANONNAME`, `ai_canonname` is the address, not the name.

The one-shot query is sent from an ephemeral port, so the responder answers it by unicast
at once (RFC 6762 §6.7). A query from port 5353 gets a multicast answer, and a responder
does not repeat a multicast answer within one second, which made repeated lookups of the
same printer take up to a second.

Only modules loaded at the first `DnsStartMulticastQuery` are patched. In PreForm 3.65.2,
`PreForm.exe`, `Qt6Network.dll` and `Qt6WebEngineCore.dll` import `getaddrinfo`; all three
are static dependencies of `PreForm.exe`, and none delay-loads ws2_32. A future PreForm that
resolves names from a module loaded later, or through `GetProcAddress`, would bypass the
hook; `WINEDEBUG=+winsock` and the symptom in the README's troubleshooting table show it.

### Testing without a printer

```sh
avahi-publish -s Form4-FakeTest _formlabs_formule._tcp 35 "machine=Form 4"
```

PreForm's log (`%LOCALAPPDATA%\Formlabs\PreForm\Logs\log.txt`) then shows
`MdnsBrowser::Impl: service added: "Form4-FakeTest"`. Without the working shim it shows
`DnsStartMulticastQuery failed with status 120`.

For the connection, run a printer simulator that speaks the printer protocol on TCP 35,
for example `sim/printer-sim.py` from
[mkebiclioglu/preform-linux](https://github.com/mkebiclioglu/preform-linux), and publish
its address too (port 35 is privileged; `sysctl net.ipv4.ip_unprivileged_port_start=35`
lets a normal user bind it):

```sh
python3 printer-sim.py --bind 192.0.2.10 --serial Form4-FakeTest --compat mirror
avahi-publish -a -R Form4-FakeTest.local 192.0.2.10
```

The printer then appears in PreForm's printer list as "Ready to print".

`make test` checks the resolver alone: it publishes a temporary `.local` name with
`avahi-publish`, and runs `tests/resolve-local.exe` in the `install.sh` prefix. It needs
an install and `avahi-tools`.

### Caveats

- **Placement:** the proxy has to sit next to `PreForm.exe` in the version dir. PreForm
  updates itself into a new version dir, so `install.sh`'s launcher (and the Lutris
  installers' `prelaunch.sh`) copies it into every version dir before each launch. It can't go in `system32`:
  that's where the real dnsapi lives, and Proton rewrites builtin DLLs there on prefix
  updates.
- **IPv4 only.** Formlabs printers advertise IPv4, so this hasn't mattered.
- **Firewall:** responses arrive on UDP 5353 (or on the ephemeral port in fallback mode).
  Fedora's default zones allow mDNS; a stricter firewall needs it opened.
- **Thunk table:** fixed at build time. If a future Proton adds `dnsapi` exports that
  PreForm or Qt start importing, run `make regen` and rebuild.

## 3. The Formlabs updater blocks the next launch

The PreForm bundle also installs the Formlabs updater (`OmahaUpdater_setup.msi`). About two
minutes after PreForm starts, `C:\Program Files (x86)\Formlabs\Update\FormlabsUpdate.exe /c`
starts, and later `FormlabsUpdate.exe /broker`. Under Proton both keep running after
PreForm exits (seen alive for more than 10 minutes, until ended), so the wineserver of the
prefix stays up.
umu runs Proton with the `waitforexitandrun` verb, which waits for the previous wineserver
to exit before it starts anything. The next launch therefore hangs with no window until
the updater is ended.

The `install.sh` launcher scans `/proc` before each launch. Processes of the prefix carry
`STEAM_COMPAT_DATA_PATH=<prefix>` in their environment, with the path resolved by umu.
If no `PreForm.exe` of the prefix runs, the launcher ends that prefix's
`FormlabsUpdate.exe /c` and `/broker`, and the old session exits. If an update is in
progress (any other `FormlabsUpdate.exe` mode, or `msiexec.exe`), it ends nothing, and the
launch waits for the update.

If `PreForm.exe` runs (for example, a file is opened from a file manager while PreForm is
open), the launcher sets `PROTON_VERB=run` and the Proton of the running wineserver, so
the new `PreFormLauncher.exe` joins the session and hands the file to the open window.
With the default verb the file would open only after PreForm is closed. The helper process
of that launch stays until PreForm exits; it has no window.

## 4. GNOME title bar

Proton's `winex11.drv` gives no host decorations to any window when the window manager
is Mutter (ValveSoftware/wine commit `20bf0d401d`, "HACK: winex11: Disable host window
decorations with Mutter"). Wine then draws its own Windows-style caption. Upstream Wine
has no such check, and there is no environment variable to turn it off.

On GNOME (`XDG_CURRENT_DESKTOP` contains `GNOME`), `install.sh` hardlinks the newest
GE-Proton into `~/.local/share/preform-on-linux/proton/<version>` and patches the copy's
`winex11.so` with `tools/patch-winex11-decorations.py`. The script finds
`get_mwm_decorations_for_style` and `X11DRV_HasWindowManager` in the ELF symbol table,
and replaces the call that checks for `"Mutter"` with `xor eax, eax`. All other Mutter
workarounds stay. The patched file is written as a new inode, so the original GE-Proton
is never changed. The launcher then uses the copy as its default `PROTONPATH`.

If any step fails (no GE-Proton, no `python3`, no hardlinks across file systems, or a
`winex11.so` where the pattern is not found), the installer prints a warning and keeps
plain GE-Proton. The copy stays on its GE-Proton version: to move to a newer one, run
`PROTONPATH=GE-Proton preform` once (umu downloads it), then run `install.sh` again.
The `ge-proton` CI workflow runs the patch script weekly against the newest GE-Proton.

## 5. Data collection

At first start PreForm asks whether it may collect analytics, diagnostics and model data.
It keeps the answer in `HKCU\Software\Formlabs\PreForm\DataCollectionConsent\<Analytics|Diagnostics|Models>`,
value `currentConsentStatus` (`refused` after a "no"). Analytics go to
`telemetry.formlabs.com` (a RudderStack endpoint), diagnostics to Sentry
(`*.ingest.sentry.io`).

`install.sh` imports `currentConsentStatus=refused` for all three with `reg.exe import`,
right after the PreForm installer runs, when `user.reg` has no `DataCollectionConsent` key
yet. PreForm then skips the question. In a 4-minute test session from a new prefix it
resolved `featureflags.formlabs.com` and no telemetry or Sentry host
(`WINEDEBUG=+winsock`). PreForm still writes `Logged to Rudderstack: <event>` lines to its
own log; they don't mean the event was sent. Help > Help Improve PreForm changes the answer.

## 6. Sign-in with the browser

**Sign in with browser** opens Formlabs' sign-in page in the host browser. The page ends on a
`preform://login...` link. PreForm registers the `preform` scheme only in the prefix's
registry, with `PreFormLauncher.exe "%1"` as its command. Wine's `winemenubuilder` would
export that to the host, but the launcher turns `winemenubuilder` off (it adds duplicate
menu entries), and an exported entry would skip the launcher.

`install.sh` therefore writes a second, hidden desktop entry,
`preform-on-linux[-beta]-url.desktop`, with `MimeType=x-scheme-handler/preform` and
`Exec=<launcher> %u`. The main entry keeps `%F`: one `Exec` line can't take both. With
PreForm open, the launcher joins its session (see section 3), and `PreFormLauncher.exe`
hands the link to the open window. Tested with `gio open 'preform://login?probe=1'`: the
open window answered "the sign-in URL is not valid". The beta was not tested; if it uses
the same scheme, release and beta both claim it.

## 7. Menu font

PreForm's menu bar is a native Win32 menu (QML `Qt.labs.platform` `MenuBar`), and
`QT_QPA_PLATFORM=windows:menus=none` doesn't change it. Wine draws it with the prefix's
`HKCU\Control Panel\Desktop\WindowMetrics\MenuFont`: Tahoma 8 pt by default, in an
18-pixel bar.

`install.sh` sets `MenuFont` to the desktop's UI font at 10 pt and `MenuHeight` to 22
pixels, on every run. On GNOME the family comes from
`org.gnome.desktop.interface font-name`, elsewhere from `fc-match sans-serif`. Wine finds
the host's fonts through fontconfig, also inside the Steam Runtime container. `MenuFont`
is a `LOGFONTW`; Wine reads a positive `lfHeight` as points, the same way it stores its
own defaults. When a session of the prefix runs, the import joins it with
`PROTON_VERB=run` and the session's Proton, like the launcher: with the default verb it
would wait for the session to end.

## 8. Window size

PreForm keeps the main window's client geometry in
`HKCU\Software\Formlabs\PreForm\UI.MainWindowRegistry`: `x`, `y`, `width`, `height`, and
`visibility` (2 windowed, 4 maximized). `PreForm::UI::MainWindowRegistry` saves on every
move and resize, and restores when the window first shows. Its save handlers already run
while the window is created and its menu bar attached, so they replace `x`, `y` and
`height` with the default 700x500 centered geometry before the restore. Only the width
comes back: the window reopens 500 pixels high, centered. A maximized window restores
correctly. Whether this also happens on Windows is not known.

`shims/dnsapi/window.c` works around it. In `PreForm.exe` only, `DllMain` starts a thread
that reads the saved values before the window exists. When the first top-level window with
a menu bar shows (`EVENT_OBJECT_SHOW`), the thread moves it to the saved client geometry,
with the current borders and menu bar added. It skips a maximized window and a geometry
that is on no monitor. Tested on GNOME Wayland (Xwayland) with GE-Proton11-17 at 96 DPI:
1600x977 at (200,123) and 1310x807 at (430,213) came back exactly, and a maximized window
stayed maximized.

## Other launch notes

- `QTWEBENGINE_CHROMIUM_FLAGS=--no-sandbox`: Chromium's sandbox doesn't work under Wine.
- `QSG_RENDER_LOOP=basic`: PreForm shows its splash screen (a Qt Quick window) while the
  GUI thread loads the main window, for about 4 seconds. With Qt Quick's default threaded
  render loop, the splash stays white for that whole time under Wine (45 of 45 captures
  white); with the basic loop it shows its content (34 of 35). The basic loop also renders
  the main window, 3D view included, on the GUI thread; its effect with large models is
  not measured. `QSG_RENDER_LOOP=threaded preform` restores Qt's default.
- `QtWebEngineProcess` (V8) reserves about 32 GiB of address space. Under an address-space
  limit (`ulimit -v`) it fails with
  `err:virtual:allocate_virtual_memory out of memory ... size 800000000` and hits a
  breakpoint (0x80000003). Desktop sessions normally have no limit.
- Debugging: `install.sh`'s launcher passes the environment through, so run it from a
  terminal with Wine logging on (`systemd-run --user` escapes a shell's `ulimit -v`):

  ```sh
  WINEDEBUG=+loaddll,err ~/.local/share/preform-on-linux/bin/preform
  ```

  It sets `WINEPREFIX`, `GAMEID`, `PROTONPATH`, the `dnsapi=n,b` override,
  `QTWEBENGINE_CHROMIUM_FLAGS` and `QSG_RENDER_LOOP` itself, then runs
  `PreFormLauncher.exe` with `umu-run`.
