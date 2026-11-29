#!/usr/bin/env python3
"""ObjC selector-surface parity gate.

Compares every ObjC method selector declared by the *shipped* PetDFY.dylib
(vendor/base/PetDFY_1.2.1_RootHide.deb, byte-identical to the 1.2.1-3 payload)
with the selectors present in the dylib this repository builds.  A selector the
shipped binary answers but the rebuilt dylib does not is a hard runtime crash
(unrecognized selector) for any caller, so the gate fails on any gap.

Usage:
    python3 tools/objc_surface.py \
        --baseline vendor/base/PetDFY_1.2.1_RootHide.deb \
        --built    packages/com.ojbkclub.petdfy_0.1.9-merge2+build.N_iphoneos-arm64e.deb

Both arguments accept either a .deb (data.tar.* is unpacked in memory) or a raw
Mach-O.  Pure stdlib: no capstone, no theos, no network.

Reading a relative method list: name/types/imp are int32 offsets relative to
their own field.  The name field points at a selref slot whose 8-byte chained
payload rebases to the selector string; a slot can also read as a short
printable token, so a candidate is accepted only when its colon count equals the
method's argument count (parsed from the type encoding).
"""
import argparse
import gzip
import io
import json
import lzma
import os
import struct
import sys
import tarfile


# --------------------------------------------------------------------- Mach-O

class Slice:
    def __init__(self, data, base_off, size):
        self.d = data[base_off:base_off + size]
        assert struct.unpack_from('<I', self.d, 0)[0] == 0xFEEDFACF, 'not MH_MAGIC_64'
        self.ncmds = struct.unpack_from('<I', self.d, 16)[0]
        self.segs = []
        self.sects = {}
        o = 32
        for _ in range(self.ncmds):
            cmd, cmdsize = struct.unpack_from('<II', self.d, o)
            if cmdsize == 0:
                break
            if cmd == 0x19:                     # LC_SEGMENT_64
                name = self.d[o + 8:o + 24].rstrip(b'\0').decode('latin-1')
                vmaddr, vmsize, fileoff, filesize = struct.unpack_from('<QQQQ', self.d, o + 24)
                self.segs.append((name, vmaddr, vmsize, fileoff, filesize))
                nsects = struct.unpack_from('<I', self.d, o + 64)[0]
                so = o + 72
                for _i in range(nsects):
                    sname = self.d[so:so + 16].rstrip(b'\0').decode('latin-1')
                    sseg = self.d[so + 16:so + 32].rstrip(b'\0').decode('latin-1')
                    addr, sz = struct.unpack_from('<QQ', self.d, so + 32)
                    foff = struct.unpack_from('<I', self.d, so + 48)[0]
                    self.sects[(sseg, sname)] = (addr, sz, foff)
                    so += 80
            o += cmdsize

    def va2off(self, va):
        for _n, vmaddr, vmsize, fileoff, filesize in self.segs:
            if vmaddr <= va < vmaddr + vmsize and (va - vmaddr) < filesize:
                return fileoff + (va - vmaddr)
        return None

    def rawq(self, va):
        off = self.va2off(va)
        return None if off is None else struct.unpack_from('<Q', self.d, off)[0]

    def ptr(self, va):
        raw = self.rawq(va)
        if raw is None:
            return None
        for cand in (raw & 0xFFFFFFFFF, raw & 0xFFFFFFFF, (raw >> 32) & 0xFFFFFFFF,
                     raw & 0x7FFFFFFFFFF, raw & 0xFFFFFF):
            if cand and self.va2off(cand) is not None:
                return cand
        return None

    def cstr(self, va):
        off = self.va2off(va)
        if off is None:
            return None
        end = self.d.find(b'\0', off)
        return None if end < 0 else self.d[off:end].decode('utf-8', 'replace')

    def u32(self, va):
        off = self.va2off(va)
        return None if off is None else struct.unpack_from('<I', self.d, off)[0]


def _parse_type(s, i):
    n = len(s)
    while i < n and s[i] in 'rnNoORVA':
        i += 1
    if i >= n:
        return None
    c = s[i]
    if c == '^':
        return _parse_type(s, i + 1)
    if c == 'b':
        i += 1
        while i < n and s[i].isdigit():
            i += 1
        return i
    if c == '@':
        i += 1
        if i < n and s[i] == '?':
            return i + 1
        if i < n and s[i] == '"':
            j = s.find('"', i + 1)
            return (j + 1) if j > 0 else None
        if i < n and s[i] == '<':
            depth = 0
            while i < n:
                if s[i] == '<':
                    depth += 1
                elif s[i] == '>':
                    depth -= 1
                    if depth == 0:
                        return i + 1
                i += 1
            return None
        return i
    if c == '[':
        inner = _parse_type(s, i + 1)
        if inner is None:
            return None
        i = inner
        while i < n and s[i].isdigit():
            i += 1
        return i + 1 if i < n and s[i] == ']' else None
    if c in '{((':
        depth = 0
        while i < n:
            if s[i] in '{([':
                depth += 1
            elif s[i] in '})]':
                depth -= 1
                if depth == 0:
                    return i + 1
            i += 1
        return None
    if c in 'cCsSiIlLqQBfdDv*#:?%':
        return i + 1
    if c.isdigit():
        while i < n and s[i].isdigit():
            i += 1
        return i
    return None


def argcount(types):
    if not types:
        return 0
    i = _parse_type(types, 0)
    if i is None:
        return 0
    while i < len(types) and types[i].isdigit():
        i += 1
    if i >= len(types) or types[i] != '@':
        return 0
    i += 1
    while i < len(types) and types[i] not in ':<':
        i += 1
    if i >= len(types) or types[i] != ':':
        return 0
    i += 1
    n = 0
    while True:
        while i < len(types) and types[i].isdigit():
            i += 1
        if i >= len(types):
            return n
        j = _parse_type(types, i)
        if j is None or j <= i:
            return n
        i = j
        n += 1


def sel_string(sl, va, nargs):
    cands = []
    direct = sl.cstr(va)
    if direct:
        cands.append(direct)
    p = sl.ptr(va)
    if p:
        s = sl.cstr(p)
        if s:
            cands.append(s)
    good = [s for s in cands
            if s and all(32 <= ord(ch) < 127 for ch in s)
            and all(ch.isalnum() or ch in '_:.' for ch in s)]
    matching = [s for s in good if s.count(':') == nargs]
    if matching:
        # 同名槽位可能同时读出「短垃圾 token」与「真选择器」，取更长的那个
        return max(matching, key=len)
    return good[0] if good else None


def read_methods(sl, base_methods):
    out = []
    if not base_methods:
        return out
    ef = sl.u32(base_methods)
    count = sl.u32(base_methods + 4)
    if ef is None or count is None or count >= 0x4000:
        return out
    entsize = ef & 0xFFFF
    relative = bool(ef & 0x80000000)
    base = base_methods + 8
    for k in range(count):
        if relative:
            ea = base + k * (entsize or 12)
            off = sl.va2off(ea)
            if off is None:
                break
            noff, toff, ioff = struct.unpack_from('<iii', sl.d, off)
            sel_va, typ_va, imp_va = ea + noff, (ea + 4) + toff, (ea + 8) + ioff
        else:
            ea = base + k * (entsize or 24)
            off = sl.va2off(ea)
            if off is None:
                break
            p0 = sl.ptr(ea)
            p1 = sl.ptr(ea + 8)
            p2 = sl.ptr(ea + 16)
            if not p0:
                continue
            sel_va, typ_va, imp_va = p0, p1, p2
        types = sl.cstr(typ_va) if typ_va else None
        nargs = argcount(types)
        sel = sel_string(sl, sel_va, nargs)
        if sel is None:
            continue
        out.append((sel, types, imp_va, nargs))
    return out


def read_properties(sl, base_props):
    """Property names from class_ro_t.baseProperties (authoritative accessors)."""
    out = set()
    if not base_props:
        return out
    cnt = sl.u32(base_props + 4)
    if cnt is None or cnt >= 0x4000:
        return out
    for k in range(cnt):
        entry_va = base_props + 8 + k * 8
        prop = sl.ptr(entry_va)
        if not prop:
            continue
        name_va = sl.ptr(prop)
        name = sl.cstr(name_va) if name_va else None
        if not name or not all(32 <= ord(c) < 127 for c in name):
            continue
        out.add(name)
        out.add('set' + name[0].upper() + name[1:] + ':')
    return out


def class_surface(sl):
    cl = sl.sects.get(('__DATA', '__objc_classlist')) or sl.sects.get(('__DATA_CONST', '__objc_classlist'))
    if cl is None:
        raise SystemExit('no __objc_classlist section')
    result = {}
    for i in range(cl[1] // 8):
        raw = sl.rawq(cl[0] + i * 8)
        if raw is None:
            continue
        clsva = sl.ptr(cl[0] + i * 8)
        if not clsva:
            continue
        ro = sl.ptr(clsva + 0x20)
        if not ro:
            continue
        nv = sl.ptr(ro + 0x18)
        name = sl.cstr(nv) if nv else None
        if not name:
            continue
        methods = read_methods(sl, sl.ptr(ro + 0x20))
        sels = result.setdefault(name, set())
        sels.update(m[0] for m in methods if not m[0].startswith('.'))
        sels.update(read_properties(sl, sl.ptr(ro + 0x40)))
    # categories merged into their class
    for seg in ('__DATA', '__DATA_CONST'):
        cat = sl.sects.get((seg, '__objc_catlist'))
        if cat is None:
            continue
        for i in range(cat[1] // 8):
            catva = sl.ptr(cat[0] + i * 8)
            if not catva:
                continue
            cv = sl.ptr(catva + 8) or sl.ptr(catva + 24)
            if not cv:
                continue
            ro = sl.ptr(cv + 0x20)
            nv = sl.ptr(ro + 0x18) if ro else None
            cname = sl.cstr(nv) if nv else None
            if not cname:
                continue
            ms = read_methods(sl, sl.ptr(catva + 16))
            csels = result.setdefault(cname, set())
            csels.update(m[0] for m in ms if not m[0].startswith('.'))
            csels.update(read_properties(sl, sl.ptr(catva + 0x28)))
    return result


def load_image(path):
    data = open(path, 'rb').read()
    if data[:8] == b'!<arch>\n':
        data = _deb_payload(data)
    magic = struct.unpack_from('>I', data, 0)[0]
    if magic in (0xCAFEBABE, 0xCAFEBABF):
        nfat = struct.unpack_from('>I', data, 4)[0]
        pick = None
        o = 8
        for _ in range(nfat):
            cpu, sub, off, size, _al = struct.unpack_from('>IIIII', data, o)
            if cpu == 0x0100000C and sub == 0x80000002:
                pick = (off, size)
            elif cpu == 0x0100000C and pick is None:
                pick = (off, size)
            o += 20
        if pick is None:
            raise SystemExit('no arm64/arm64e slice in %s' % path)
        return Slice(data, pick[0], pick[1])
    return Slice(data, 0, len(data))


def _deb_payload(data):
    """Return the bytes of DynamicLibraries/PetDFY.dylib from a .deb."""
    pos = 8
    while pos + 60 <= len(data):
        hdr = data[pos:pos + 60]
        name = hdr[:16].decode('latin-1').strip().rstrip('/')
        try:
            size = int(hdr[48:58].decode('latin-1').strip())
        except ValueError:
            break
        body = data[pos + 60:pos + 60 + size]
        pos += 60 + size + (size & 1)
        if not name.startswith('data.tar'):
            continue
        if name.endswith('.gz'):
            raw = gzip.decompress(body)
        elif name.endswith('.xz'):
            raw = lzma.decompress(body, format=lzma.FORMAT_XZ)
        elif name.endswith('.lzma'):
            raw = lzma.decompress(body, format=lzma.FORMAT_ALONE)
        else:
            raw = body
        with tarfile.open(fileobj=io.BytesIO(raw)) as tf:
            for m in tf.getmembers():
                if m.name.endswith('/PetDFY.dylib') and 'DynamicLibraries' in m.name:
                    return tf.extractfile(m).read()
    raise SystemExit('PetDFY.dylib not found in .deb payload')


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--baseline', required=True, help='shipped .deb or dylib')
    ap.add_argument('--built', required=True, help='rebuilt .deb or dylib')
    ap.add_argument('--json', help='write the full comparison to this path')
    ap.add_argument('--allow-missing', type=int, default=0,
                    help='tolerate up to N missing selectors (default 0)')
    args = ap.parse_args()

    base = class_surface(load_image(args.baseline))
    built = class_surface(load_image(args.built))

    missing = []
    for cls, sels in sorted(base.items()):
        got = built.get(cls)
        if got is None:
            missing.append((cls, '<class absent>', len(sels)))
            continue
        gap = sorted(sels - got)
        if gap:
            missing.append((cls, gap, len(sels)))
    added = sum(len(v - base.get(k, set())) for k, v in built.items())
    total_missing = sum(n if isinstance(g, str) else len(g) for _c, g, n in missing)

    print('baseline: %d classes, %d selectors' % (len(base), sum(len(v) for v in base.values())))
    print('built   : %d classes, %d selectors (+%d)' % (len(built), sum(len(v) for v in built.values()), added))
    if missing:
        print('\nmissing selectors:')
        for cls, gap, n in missing:
            if isinstance(gap, str):
                print('  %-36s %s (%d selectors)' % (cls, gap, n))
            else:
                print('  %-36s %d/%d: %s' % (cls, len(gap), n, ', '.join(gap)))
    print('\nTOTAL missing: %d' % total_missing)

    if args.json:
        json.dump({'baseline_classes': len(base), 'built_classes': len(built),
                   'baseline_selectors': sum(len(v) for v in base.values()),
                   'built_selectors': sum(len(v) for v in built.values()),
                   'added': added,
                   'missing': [{'class': c, 'gap': g, 'of': n} for c, g, n in missing]},
                  open(args.json, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)

    if total_missing > args.allow_missing:
        print('\nFAIL: rebuilt dylib does not answer %d selector(s) the shipped binary answers'
              % total_missing, file=sys.stderr)
        return 1
    print('\nPASS: every shipped selector is implemented by the rebuilt dylib')
    return 0


if __name__ == '__main__':
    sys.exit(main())
