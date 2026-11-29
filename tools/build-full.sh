#!/usr/bin/env bash
#
# tools/build-full.sh — 组装「原版增强包」full deb
#
# 基座 = vendor/base/PetDFY_1.2.1_RootHide.deb（原版二进制，逐字节原样）
# 叠加 = VoiceEnhance.dylib（语音持续录音，Rein 现成 hook）
#      + PDFYPhoto.dylib / .plist（相册选图 hook，本仓 photo-hook/ 编译产物）
#      + Provider.plist（高级协议使用说明，纯数据文件）
#      + control 改名 com.chenlin8023.petdfy.full
#
# 用法：bash tools/build-full.sh            # 在 make 之后跑（需要 PDFYPhoto.dylib）
#
set -euo pipefail
cd "$(dirname "$0")/.."

BASE_DEB="${BASE_DEB:-vendor/base/PetDFY_1.2.1_RootHide.deb}"
BASE_SHA_EXPECT="7203f3cfb8fddbcd872d3e61cbd66137b4a8627ed586bea7a34516543464b98e"
VOICE_DYLIB="${VOICE_DYLIB:-vendor/extra/VoiceEnhance.dylib}"
VOICE_PLIST="${VOICE_PLIST:-vendor/extra/VoiceEnhance.plist}"
PROVIDER_PLIST="${PROVIDER_PLIST:-prefs-src/Provider-full.plist}"
PHOTO_DYLIB="${PDFYPhoto_DYLIB:-$(find .theos obj build -name 'PDFYPhoto.dylib' -not -path '*legacy*' 2>/dev/null | head -1 || true)}"
PHOTO_PLIST="${PDFYPhoto_PLIST:-PDFYPhoto.plist}"

echo "== 0. 校验基座与输入 =="
[ -f "$BASE_DEB" ] || { echo "缺少基座: $BASE_DEB" >&2; exit 2; }
ACTUAL_SHA=$(sha256sum "$BASE_DEB" | awk '{print $1}')
if [ "$ACTUAL_SHA" != "$BASE_SHA_EXPECT" ]; then
    echo "基座 sha256 不匹配：$ACTUAL_SHA" >&2
    exit 2
fi
echo "  基座校验 OK（原版二进制逐字节保证）"
[ -f "$VOICE_DYLIB" ] || { echo "缺少 VoiceEnhance.dylib" >&2; exit 2; }
if [ -z "$PHOTO_DYLIB" ] || [ ! -f "$PHOTO_DYLIB" ]; then
    echo "缺少 PDFYPhoto.dylib（先 make）" >&2
    exit 2
fi
echo "  photo dylib: $PHOTO_DYLIB"

FULL_BUILD="${FULL_BUILD:-0}"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

echo "== 1. 解基座 =="
if command -v dpkg-deb >/dev/null 2>&1; then
    dpkg-deb -x "$BASE_DEB" "$WORK/root"
    dpkg-deb -e "$BASE_DEB" "$WORK/root/DEBIAN"
else
    (cd "$WORK" && ar x "$OLDPWD/$BASE_DEB")
    for f in "$WORK"/data.tar.*; do
        case "$f" in
            *.xz)  xz --format=lzma -dc "$f" | tar -xf - -C "$WORK/root" ;;
            *.gz)  tar -xzf "$f" -C "$WORK/root" ;;
        esac
    done
    mkdir -p "$WORK/root/DEBIAN"
    for f in "$WORK"/control.tar.*; do
        case "$f" in
            *.xz) tar -xJf "$f" -C "$WORK/root/DEBIAN" ;;
            *.gz) tar -xzf "$f" -C "$WORK/root/DEBIAN" ;;
        esac
    done
fi

echo "== 2. 终审断言：原版二进制未被触碰 =="
DYN="$WORK/root/Library/MobileSubstrate/DynamicLibraries/PetDFY.dylib"
ORIG_SHA=$(sha256sum "$DYN" | awk '{print $1}')
if [ "$ORIG_SHA" != "d87edd09af3ef1caaecfe22193b4ae61cc91bdfa7a189ee56bcccee27e2f8a42" ]; then
    echo "原版 PetDFY.dylib 哈希异常：$ORIG_SHA" >&2
    exit 2
fi
echo "  PetDFY.dylib d87edd09… OK（原版逐字节）"

echo "== 3. 叠加 hook =="
DL="$WORK/root/Library/MobileSubstrate/DynamicLibraries"
cp -f "$VOICE_DYLIB" "$DL/VoiceEnhance.dylib"
cp -f "$VOICE_PLIST" "$DL/VoiceEnhance.plist"
cp -f "$PHOTO_DYLIB" "$DL/PDFYPhoto.dylib"
cp -f "$PHOTO_PLIST" "$DL/PDFYPhoto.plist"
chmod 0755 "$DL/VoiceEnhance.dylib" "$DL/PDFYPhoto.dylib"

echo "== 4. 文案（Provider.plist） =="
cp -f "$PROVIDER_PLIST" "$WORK/root/Library/PreferenceBundles/PetDFYPrefs.bundle/Provider.plist"

echo "== 5. control 改名 =="
cat > "$WORK/root/DEBIAN/control" <<CTRL
Package: com.chenlin8023.petdfy.full
Name: 大肥鱼·增强版（原版 + 相册选图 + 持续录音）
Version: 1.2.1-2+full.${FULL_BUILD}
Architecture: iphoneos-arm64e
Description: 原版 PetDFY 1.2.1 二进制逐字节未动；叠加相册选图（PHPicker，点 📷 左上角按钮）、语音持续录音（吞 VAD 自动断句）、高级协议使用说明。安装前卸载其他大肥鱼包。
Maintainer: Chenlin8023
Author: 大肥鱼〇V〇（原作） / Chenlin8023（增强）
Section: Tweaks
Depends: mobilesubstrate, preferenceloader, firmware (>= 16.0)
Icon: https://repo.susubaby.cn/icons/PetDFY.png
Installed-Size: $(du -sk "$WORK/root" | awk '{print $1}')
CTRL

echo "== 6. 打包 =="
mkdir -p packages
OUT="packages/com.chenlin8023.petdfy.full_1.2.1-2+full.${FULL_BUILD}_iphoneos-arm64e.deb"
if command -v dpkg-deb >/dev/null 2>&1; then
    (cd "$WORK/root" && dpkg-deb -bZxz . "$OLDPWD/$OUT")
else
    echo "仅支持 dpkg-deb 环境（CI）；本地无 dpkg" >&2
    exit 2
fi
echo "full 包: $OUT ($(wc -c < "$OUT") bytes)"

echo "== 7. 自检 =="
TMP=$(mktemp -d)
dpkg-deb -x "$OUT" "$TMP" 2>/dev/null || { (cd "$TMP" && ar x "$OLDPWD/$OUT" && xz -dc data.tar.xz | tar -xf -); }
python3 - "$TMP" <<'PY'
import os, struct, sys
root = sys.argv[1]
dyn = os.path.join(root, "Library/MobileSubstrate/DynamicLibraries")
import hashlib
def sha(p):
    return hashlib.sha256(open(p, "rb").read()).hexdigest()
checks = {
    "PetDFY.dylib": "d87edd09af3ef1caaecfe22193b4ae61cc91bdfa7a189ee56bcccee27e2f8a42",
    "VoiceEnhance.dylib": "e0d4797d4664c60f56622da5024f31e4f695cf33758811fc5b84d293a7ddc751",
}
ok = True
for name, expect in checks.items():
    got = sha(os.path.join(dyn, name))
    print(f"  {name}: {'OK' if got == expect else 'MISMATCH ' + got}")
    ok = ok and got == expect
for name in ("PDFYPhoto.dylib", "PDFYPhoto.plist", "VoiceEnhance.plist"):
    p = os.path.join(dyn, name)
    print(f"  {name}: {'present' if os.path.exists(p) else 'MISSING'}")
    ok = ok and os.path.exists(p)
# PDFYPhoto 双切片
p = os.path.join(dyn, "PDFYPhoto.dylib")
d = open(p, "rb").read()
if d[:4] == b"\xca\xfe\xba\xbe":
    n = struct.unpack_from(">I", d, 4)[0]
    subs = []
    off = 8
    for _ in range(n):
        ct, cs, o, s, a = struct.unpack_from(">IIIII", d, off)
        subs.append(hex(cs)); off += 20
    print("  PDFYPhoto slices:", subs)
else:
    ct, cs = struct.unpack_from("<II", d, 4)
    print(f"  PDFYPhoto: thin cs={hex(cs)}")
    ok = ok and cs == 0x80000002
# Provider footers
import plistlib
pl = plistlib.load(open(os.path.join(root, "Library/PreferenceBundles/PetDFYPrefs.bundle/Provider.plist"), "rb"))
n = sum(1 for it in pl.get("items", []) if it.get("footerText"))
print(f"  Provider footerText: {n} items")
ok = ok and n >= 15
print("FULL-PASS" if ok else "FULL-FAIL")
sys.exit(0 if ok else 1)
PY
