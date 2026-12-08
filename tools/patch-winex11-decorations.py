#!/usr/bin/env python3
"""Let GNOME draw window decorations for Wine windows under Proton.

Proton's winex11.so returns no window-manager decorations when the window
manager is Mutter (GNOME Shell), see ValveSoftware/wine commit 20bf0d401d
"HACK: winex11: Disable host window decorations with Mutter". Wine then draws
its own Windows-style caption. Upstream Wine does not have this hack.

This script replaces the X11DRV_HasWindowManager("Mutter") call inside
get_mwm_decorations_for_style() with "xor eax, eax", so the function behaves
as in upstream Wine. The other Mutter workarounds in Proton stay active.

Usage: patch-winex11-decorations.py <winex11.so>
The patched file replaces the original with a new inode and the same mode, so patching a
hardlinked copy of a Proton install never changes the install it links to.
Exit codes: 0 patched or already patched, 1 pattern not found.
"""
import os
import struct
import sys

PATCH = b"\x31\xc0\x0f\x1f\x00"  # xor eax,eax ; nopl (%rax)


def symbols(elf):
    shoff, = struct.unpack_from("<Q", elf, 0x28)
    shentsize, shnum = struct.unpack_from("<HH", elf, 0x3A)
    sections = [struct.unpack_from("<IIQQQQIIQQ", elf, shoff + i * shentsize) for i in range(shnum)]
    found = {}
    for sh in sections:
        if sh[1] != 2:  # SHT_SYMTAB
            continue
        strtab = sections[sh[6]]
        for off in range(sh[4], sh[4] + sh[5], 24):
            name_off, _, _, _, value, size = struct.unpack_from("<IBBHQQ", elf, off)
            start = strtab[4] + name_off
            name = elf[start:elf.index(b"\0", start)].decode()
            found[name] = (value, size)
    return found


def file_offset(elf, vaddr):
    phoff, = struct.unpack_from("<Q", elf, 0x20)
    phentsize, phnum = struct.unpack_from("<HH", elf, 0x36)
    for i in range(phnum):
        p_type, _, p_offset, p_vaddr, _, p_filesz, _ = struct.unpack_from("<IIQQQQQ", elf, phoff + i * phentsize)
        if p_type == 1 and p_vaddr <= vaddr < p_vaddr + p_filesz:
            return vaddr - p_vaddr + p_offset
    raise ValueError(f"address {vaddr:#x} is not in a PT_LOAD segment")


def main(path):
    elf = bytearray(open(path, "rb").read())
    if elf[:4] != b"\x7fELF" or elf[4] != 2:
        sys.exit(f"{path}: not an ELF64 file")
    syms = symbols(elf)
    try:
        func, size = syms["get_mwm_decorations_for_style"]
        has_wm, _ = syms["X11DRV_HasWindowManager"]
    except KeyError as missing:
        print(f"{path}: symbol {missing} not found; this winex11.so is not supported", file=sys.stderr)
        return 1
    start = file_offset(elf, func)
    code = elf[start:start + size]
    lea = None
    for i in range(len(code) - 7):
        # lea disp32(%rip),%rdi -> the string argument of the call
        if code[i:i + 3] == b"\x48\x8d\x3d":
            disp, = struct.unpack_from("<i", code, i + 3)
            try:
                target = file_offset(elf, func + i + 7 + disp)
            except ValueError:  # the bytes only looked like that instruction
                continue
            if elf[target:target + 7] == b"Mutter\0":
                lea = i
        if lea is None or i <= lea:
            continue
        if code[i:i + 5] == PATCH:
            print(f"{path}: already patched at {func + i:#x}")
            return 0
        if code[i] == 0xE8:
            rel, = struct.unpack_from("<i", code, i + 1)
            if func + i + 5 + rel == has_wm:
                elf[start + i:start + i + 5] = PATCH
                tmp = path + ".tmp"
                with open(tmp, "wb") as out:
                    out.write(elf)
                os.chmod(tmp, os.stat(path).st_mode & 0o7777)
                os.replace(tmp, path)
                print(f"{path}: patched X11DRV_HasWindowManager(\"Mutter\") call at {func + i:#x}")
                return 0
    print(f"{path}: Mutter check not found in get_mwm_decorations_for_style", file=sys.stderr)
    return 1


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1]))
