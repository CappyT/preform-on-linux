#!/usr/bin/env bash
# Install Formlabs PreForm on Linux under Proton, with a menu entry and a `preform` command.
#
#   curl -fsSL https://github.com/CappyT/preform-on-linux/releases/latest/download/install.sh | bash
#   ... | bash -s -- --beta          public beta instead of the release
#   ... | bash -s -- --setup FILE    install from a downloaded PreForm_x.y.z.exe
#   ... | bash -s -- --uninstall     remove it again (add --beta for the beta)
#
# Run it again to update the shims, the launcher and (on GNOME) the patched Proton copy.
# Environment: PROTONPATH picks the Proton build (default: latest GE-Proton, via umu).
# PREFORM_SHIMS_DIR uses local shim files instead of downloading the release.
set -euo pipefail

REPO_URL=https://github.com/CappyT/preform-on-linux
SHIMS_URL="${PREFORM_SHIMS_URL:-$REPO_URL/releases/latest/download}"
DATA="${XDG_DATA_HOME:-$HOME/.local/share}"
ROOT="$DATA/preform-on-linux"

channel=release
action=install
setup_file=""
while [ $# -gt 0 ]; do
    case "$1" in
        --beta) channel=beta ;;
        --uninstall) action=uninstall ;;
        --setup)
            [ $# -ge 2 ] || { echo "--setup needs a file" >&2; exit 1; }
            setup_file=$(realpath -- "$2")
            [ -f "$setup_file" ] || { echo "no such file: $2" >&2; exit 1; }
            shift ;;
        -h|--help) sed -n '2,11s/^# \{0,1\}//p' "$0" 2>/dev/null || true; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 1 ;;
    esac
    shift
done

if [ "$channel" = beta ]; then
    suffix=-beta name="PreForm (Beta)" folder=PreForm-beta
    setup_url=https://downloads.formlabs.com/PreForm/Beta/preform.exe
else
    suffix="" name=PreForm folder=PreForm
    setup_url=https://downloads.formlabs.com/PreForm/Release/preform.exe
fi
prefix="$ROOT/$channel"
# Proton names the window class steam_app_<id> after this, so the menu entry can match it
# (a hyphen in <id> turns the class into steam_app_0, hence the underscore)
gameid="umu-preform${suffix//-/_}"
launcher="$ROOT/bin/preform$suffix"
bin_link="$HOME/.local/bin/preform$suffix"
desktop="$DATA/applications/preform-on-linux$suffix.desktop"
url_desktop="$DATA/applications/preform-on-linux$suffix-url.desktop"
icon="$DATA/icons/hicolor/256x256/apps/preform-on-linux.png"
app_dir="$prefix/drive_c/Program Files/Formlabs/$folder"

say() { printf '\033[1m==> %s\033[0m\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# A stale icon-theme.cache hides an icon added after it, so the menu entry shows a generic
# one. Same refresh as xdg-icon-resource: bump the theme dir, rebuild a cache only if one exists.
refresh_icons() {
    local theme="$DATA/icons/hicolor"
    [ -d "$theme" ] || return 0
    touch "$theme"
    if [ -f "$theme/icon-theme.cache" ] && command -v gtk-update-icon-cache >/dev/null; then
        gtk-update-icon-cache -q -f -t "$theme" || true
    fi
}

uninstall() {
    say "Removing $name (prefix, settings and sign-in included)"
    rm -rf "$prefix" "$launcher" "$desktop" "$url_desktop"
    [ -L "$bin_link" ] && rm -f "$bin_link"
    if [ ! -d "$ROOT/release" ] && [ ! -d "$ROOT/beta" ]; then
        rm -rf "$ROOT" "$icon"
    fi
    command -v update-desktop-database >/dev/null && update-desktop-database -q "$DATA/applications" || true
    refresh_icons
    say "Done. Proton builds downloaded by umu are left in place."
}

fetch_shims() {
    mkdir -p "$ROOT/shims"
    for f in icuuc.dll dnsapi.dll preform-art.py patch-winex11-decorations.py; do
        if [ -n "${PREFORM_SHIMS_DIR:-}" ]; then
            cp "$PREFORM_SHIMS_DIR/$f" "$ROOT/shims/$f.tmp"
        else
            curl -fsSL -o "$ROOT/shims/$f.tmp" "$SHIMS_URL/$f"
        fi
        mv "$ROOT/shims/$f.tmp" "$ROOT/shims/$f"
    done
}

find_umu() {
    if command -v umu-run >/dev/null; then
        command -v umu-run
        return
    fi
    if [ ! -x "$ROOT/umu/umu-run" ]; then
        say "Downloading umu-launcher (runs Proton outside Steam)" >&2
        local url
        url=$(curl -fsSL https://api.github.com/repos/Open-Wine-Components/umu-launcher/releases/latest \
              | grep -o 'https://[^"]*-zipapp\.tar' | head -n1)
        [ -n "$url" ] || die "couldn't find umu-launcher's zipapp release; install umu-launcher from your distro"
        curl -fsSL "$url" | tar -x -C "$ROOT"
    fi
    echo "$ROOT/umu/umu-run"
}

# Proton's winex11 draws a Windows-style title bar when the window manager is Mutter (a Valve
# hack for games). On GNOME, run a hardlinked GE-Proton copy with that check patched out, so
# GNOME draws its own title bar. Sets proton_default to the copy, or leaves it at GE-Proton.
native_decorations() {
    proton_default=GE-Proton
    [ -z "${PROTONPATH:-}" ] || return 0
    case "${XDG_CURRENT_DESKTOP:-}" in *GNOME*) ;; *) return 0 ;; esac
    local src name dst
    # the newest GE-Proton umu downloaded (find fails when the folder doesn't exist, and with
    # pipefail that would end the script)
    src=$({ find "$DATA/Steam/compatibilitytools.d" -maxdepth 1 -type d -name 'GE-Proton*' 2>/dev/null || true; } \
              | awk -F/ '{ print $NF "\t" $0 }' | sort -V | tail -n1 | cut -f2-)
    [ -n "$src" ] || { echo "warning: no GE-Proton found; keeping Wine's title bar" >&2; return 0; }
    name=$(basename "$src")
    dst="$ROOT/proton/$name"
    if [ ! -x "$dst/proton" ]; then
        command -v python3 >/dev/null || { echo "warning: python3 not found; keeping Wine's title bar" >&2; return 0; }
        say "Patching a copy of $name for GNOME title bars"
        mkdir -p "$ROOT/proton"
        rm -rf "$dst.tmp"
        if ! cp -al "$src" "$dst.tmp" 2>/dev/null; then
            rm -rf "$dst.tmp"
            echo "warning: can't hardlink $src; keeping Wine's title bar" >&2
            return 0
        fi
        # the script replaces the file instead of writing through the hardlink
        if ! python3 -I "$ROOT/shims/patch-winex11-decorations.py" \
                "$dst.tmp/files/lib/wine/x86_64-unix/winex11.so" >/dev/null; then
            rm -rf "$dst.tmp"
            echo "warning: couldn't patch $name; keeping Wine's title bar" >&2
            return 0
        fi
        mv "$dst.tmp" "$dst"
    fi
    proton_default="$dst"
}

write_launcher() {
    mkdir -p "$(dirname "$launcher")"
    cat > "$launcher" <<EOF
#!/usr/bin/env bash
# Generated by preform-on-linux install.sh ($REPO_URL)
set -euo pipefail
export WINEPREFIX='$prefix' GAMEID='$gameid' STORE=none
export PROTONPATH="\${PROTONPATH:-$proton_default}"
# winemenubuilder would add duplicate menu entries from PreForm's Start menu shortcuts
export WINEDLLOVERRIDES="dnsapi=n,b;winemenubuilder.exe=d\${WINEDLLOVERRIDES:+;\$WINEDLLOVERRIDES}"
# Qt WebEngine's Chromium sandbox doesn't work under Wine
export QTWEBENGINE_CHROMIUM_FLAGS="\${QTWEBENGINE_CHROMIUM_FLAGS:---no-sandbox}"
# With Qt Quick's threaded render loop, the splash screen stays white under Wine while PreForm loads
export QSG_RENDER_LOOP="\${QSG_RENDER_LOOP:-basic}"
# Qt WebEngine reserves about 32 GiB of address space; lift a soft ulimit -v if there is one
ulimit -Sv unlimited 2>/dev/null || ulimit -Sv "\$(ulimit -Hv)" 2>/dev/null || true

# PreForm updates itself into a new version folder, so keep the dnsapi proxy next to every PreForm.exe
for exe in "\$WINEPREFIX/drive_c/Program Files/Formlabs/"*/*/PreForm.exe; do
    [ -f "\$exe" ] || continue
    dir=\$(dirname "\$exe")
    # a new file, not a rewrite: an open PreForm has the old one mapped
    cmp -s '$ROOT/shims/dnsapi.dll' "\$dir/dnsapi.dll" \
        || { cp '$ROOT/shims/dnsapi.dll' "\$dir/dnsapi.dll.tmp" && mv -f "\$dir/dnsapi.dll.tmp" "\$dir/dnsapi.dll"; }
done

# PreForm starts the Formlabs updater (FormlabsUpdate.exe /c and /broker) a few minutes after
# it opens. Under Proton both keep running after PreForm exits, so the prefix's session never
# ends, and umu waits for it before it starts PreForm again. End them when nothing else of
# this prefix runs. An update in progress (another updater mode, or msiexec) is left alone.
compat=\$(realpath -m -- "\$WINEPREFIX")
idle=() preform=0 busy=0 server=""
for env in /proc/[0-9]*/environ; do
    # umu passes the resolved prefix path; other users' environ files can't be opened
    grep -qzxF "STEAM_COMPAT_DATA_PATH=\$compat" "\$env" 2>/dev/null || continue
    pid=\${env#/proc/}
    pid=\${pid%/environ}
    # -s: Wine pads the command line with NULs, which become one trailing space
    case "\$(tr -s '\0' ' ' 2>/dev/null < "/proc/\$pid/cmdline")" in
        *PreForm.exe*) preform=1 ;;
        *'FormlabsUpdate.exe /c '|*'FormlabsUpdate.exe /broker ') idle+=("\$pid") ;;
        *FormlabsUpdate.exe*|*msiexec.exe*) busy=1 ;;
        */bin/wineserver*) server=\$(readlink "/proc/\$pid/exe" 2>/dev/null || true) ;;
    esac
done
if [ "\$preform" = 0 ] && [ "\$busy" = 0 ] && [ \${#idle[@]} -gt 0 ]; then
    kill "\${idle[@]}" 2>/dev/null || true
fi
# With PreForm open, join its session instead of waiting for it to end: PreFormLauncher then
# hands the files to the open window. Only the session's own Proton can join it.
if [ "\$preform" = 1 ]; then
    export PROTON_VERB="\${PROTON_VERB:-run}"
    if [ -n "\$server" ]; then
        export PROTONPATH="\${server%/files/bin/wineserver}"
    fi
fi

# Files passed in (e.g. from a file manager) need Windows paths; Z: is the root filesystem
args=()
for a in "\$@"; do
    if [ -e "\$a" ]; then
        p=\$(realpath -- "\$a")
        args+=("Z:\${p//\\//\\\\}")
    else
        args+=("\$a")
    fi
done
exec '$umu' "\$WINEPREFIX/drive_c/Program Files/Formlabs/$folder/PreFormLauncher.exe" "\${args[@]}"
EOF
    chmod +x "$launcher"
    mkdir -p "$(dirname "$bin_link")"
    ln -sfn "$launcher" "$bin_link"
}

write_desktop() {
    if command -v python3 >/dev/null; then
        python3 "$ROOT/shims/preform-art.py" --icon "$app_dir/PreFormLauncher.exe" "$icon" >/dev/null \
            || echo "warning: couldn't extract PreForm's icon; the menu entry will use a generic one" >&2
    fi
    mkdir -p "$(dirname "$desktop")"
    cat > "$desktop" <<EOF
[Desktop Entry]
Type=Application
Name=$name
Comment=Formlabs 3D print preparation (via Proton)
Exec="$launcher" %F
Icon=preform-on-linux
Categories=Graphics;3DGraphics;Engineering;
StartupWMClass=steam_app_${gameid#umu-}
Terminal=false
EOF
    # The browser sign-in ends on a preform:// link. PreForm registers the scheme only in the
    # prefix's registry, and winemenubuilder (off) would export it with a launcher that skips
    # this one. Exec can't take both %F and %u, hence a second, hidden entry.
    cat > "$url_desktop" <<EOF
[Desktop Entry]
Type=Application
Name=$name
Comment=Opens preform:// links in PreForm
Exec="$launcher" %u
Icon=preform-on-linux
MimeType=x-scheme-handler/preform;
NoDisplay=true
StartupWMClass=steam_app_${gameid#umu-}
Terminal=false
EOF
    command -v update-desktop-database >/dev/null && update-desktop-database -q "$DATA/applications" || true
    refresh_icons
}

# PreForm asks at first start whether it may send analytics, diagnostics and model data.
# Answer "refused" for all three unless the prefix already holds an answer; Help > Help
# Improve PreForm changes it later.
refuse_data_collection() {
    grep -qF 'DataCollectionConsent' "$prefix/user.reg" 2>/dev/null && return 0
    local reg="$ROOT/cache/consent.reg" kind
    mkdir -p "$ROOT/cache"
    {
        printf 'REGEDIT4\r\n'
        for kind in Analytics Diagnostics Models; do
            printf '\r\n[HKEY_CURRENT_USER\\Software\\Formlabs\\PreForm\\DataCollectionConsent\\%s]\r\n' "$kind"
            printf '"currentConsentStatus"="refused"\r\n"previousConsentStatus"="unknown"\r\n'
        done
    } > "$reg"
    say "Turning off PreForm's data collection (Help > Help Improve PreForm turns it on)"
    WINEPREFIX="$prefix" GAMEID="$gameid" STORE=none PROTONPATH="${PROTONPATH:-GE-Proton}" \
        "$umu" reg.exe import "Z:${reg//\//\\}"
    rm -f "$reg"
}

# PreForm's menus are native Win32 menus, which Wine draws in its default Tahoma 8 pt. Use the
# desktop's UI font at 10 pt instead: Wine finds the host's fonts through fontconfig.
menu_font() {
    local family="" hex c i
    case "${XDG_CURRENT_DESKTOP:-}" in
        *GNOME*) family=$(gsettings get org.gnome.desktop.interface font-name 2>/dev/null || true) ;;
    esac
    if [ -z "$family" ] && command -v fc-match >/dev/null; then
        family=$(fc-match -f '%{family[0]}' sans-serif 2>/dev/null || true)
    fi
    family=${family#\'}
    family=${family%\'}
    # gsettings gives "Adwaita Sans 11"
    [[ $family =~ ^(.*[^\ ])\ +[0-9.]+$ ]] && family=${BASH_REMATCH[1]}
    # LOGFONTW holds 31 UTF-16 characters; this builds them from ASCII only
    local LC_ALL=C
    if ! [[ $family =~ ^[\ -~]{1,31}$ ]]; then
        echo "warning: no usable desktop font found; keeping Wine's menu font" >&2
        return 0
    fi
    # LOGFONTW: lfHeight 10 (Wine reads a positive height as points), weight 400, DEFAULT_CHARSET
    hex="0a,00,00,00,00,00,00,00,00,00,00,00,00,00,00,00,90,01,00,00,00,00,00,01,00,00,00,00"
    for ((i = 0; i < 32; i++)); do
        c=00
        [ "$i" -lt "${#family}" ] && printf -v c '%02x' "'${family:i:1}"
        hex+=",$c,00"
    done
    local reg="$ROOT/cache/menu-font.reg" verb=waitforexitandrun proton="${PROTONPATH:-$proton_default}" server
    mkdir -p "$ROOT/cache"
    printf 'REGEDIT4\r\n\r\n[HKEY_CURRENT_USER\\Control Panel\\Desktop\\WindowMetrics]\r\n"MenuFont"=hex:%s\r\n"MenuHeight"="22"\r\n' \
        "$hex" > "$reg"
    # PreForm, or the updater it leaves running, keeps the prefix's session open, and umu would
    # wait for it to end. Join it instead, with its own Proton.
    server=$(session_proton)
    [ -z "$server" ] || verb=run proton="$server"
    say "Setting the menu font to $family"
    WINEPREFIX="$prefix" GAMEID="$gameid" STORE=none PROTONPATH="$proton" PROTON_VERB="$verb" \
        "$umu" reg.exe import "Z:${reg//\//\\}"
    rm -f "$reg"
}

# The Proton folder of the session that runs in the prefix, or nothing
session_proton() {
    local compat env pid exe
    compat=$(realpath -m -- "$prefix")
    for env in /proc/[0-9]*/environ; do
        # umu passes the resolved prefix path; other users' environ files can't be opened
        grep -qzxF "STEAM_COMPAT_DATA_PATH=$compat" "$env" 2>/dev/null || continue
        pid=${env#/proc/}
        pid=${pid%/environ}
        exe=$(readlink "/proc/$pid/exe" 2>/dev/null) || continue
        case "$exe" in
            */files/bin/wineserver) echo "${exe%/files/bin/wineserver}"; return 0 ;;
        esac
    done
}

install() {
    for cmd in curl tar cmp realpath; do
        command -v "$cmd" >/dev/null || die "$cmd is required"
    done
    mkdir -p "$ROOT"
    say "Fetching shims"
    fetch_shims
    umu=$(find_umu)

    # --setup always runs the given installer: on an existing install it changes the version
    if [ -f "$app_dir/PreFormLauncher.exe" ] && [ -z "$setup_file" ]; then
        say "$name is already installed; refreshing shims, launcher and menu entry"
    else
        local setup="$ROOT/cache/preform$suffix.exe"
        if [ -n "$setup_file" ]; then
            setup="$setup_file"
        else
            say "Downloading $name from formlabs.com"
            mkdir -p "$ROOT/cache"
            curl -fL --progress-bar -o "$setup" "$setup_url"
        fi
        say "Running the PreForm installer under Proton (first run also downloads Proton)"
        WINEPREFIX="$prefix" GAMEID="$gameid" STORE=none PROTONPATH="${PROTONPATH:-GE-Proton}" \
            WINEDLLOVERRIDES="winemenubuilder.exe=d" \
            "$umu" "$setup" /quiet /norestart
        [ -n "$setup_file" ] || rm -f "$setup"
        [ -f "$app_dir/PreFormLauncher.exe" ] || die "the PreForm installer didn't produce $app_dir"
        refuse_data_collection
    fi

    # Qt6Core imports the Windows 10 system icuuc.dll. GE-Proton 11+ ships one (a symlink
    # into the Proton install, so never write through it); otherwise add our forwarder.
    sys32="$prefix/drive_c/windows/system32"
    [ -e "$sys32/icuuc.dll" ] || [ -L "$sys32/icuuc.dll" ] || cp "$ROOT/shims/icuuc.dll" "$sys32/"
    native_decorations
    menu_font
    write_launcher
    write_desktop

    say "Installed. Start $name from your application menu, or run: preform$suffix"
    case ":$PATH:" in
        *":$HOME/.local/bin:"*) ;;
        *) echo "(~/.local/bin isn't on your PATH; run $launcher directly or add it)" ;;
    esac
}

"$action"
