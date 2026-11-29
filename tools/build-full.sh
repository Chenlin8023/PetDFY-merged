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
PHOTOMOD_DYLIB="${PDFYPhotoMod_DYLIB:-$(find .theos obj build -name 'PDFYPhotoMod.dylib' -not -path '*legacy*' 2>/dev/null | head -1 || true)}"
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
Replaces: com.rein.petdfyvoice, com.ojbkclub.petdfy, com.chenlin8023.petdfy.full
Conflicts: com.rein.petdfyvoice, com.ojbkclub.petdfy, com.chenlin8023.petdfy.full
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


echo "== 8. fullmod 变体（提示词等长补丁 + 合并拍 hook） =="
# fullmod 依赖 PDFYPhotoMod.dylib（合并拍 hook 变体）。本线已把 Mod target 从
# Makefile 移除（HANDOFF §5：按钮/记录面板重构后不再需要），所以这里按
# 「未产出即跳过」处理，不能当成构建失败——否则整条 CI 会在源版包已成功之后挂掉。
if [ ! -f "$PHOTOMOD_DYLIB" ]; then
    echo "跳过 fullmod 变体：未找到 PDFYPhotoMod.dylib（Makefile 无 Mod target，属预期）"
    exit 0
fi
WORK2=$(mktemp -d)
if command -v dpkg-deb >/dev/null 2>&1; then
    dpkg-deb -x "$BASE_DEB" "$WORK2/root"
    dpkg-deb -e "$BASE_DEB" "$WORK2/root/DEBIAN"
else
    (cd "$WORK2" && ar x "$OLDPWD/$BASE_DEB")
    for f in "$WORK2"/data.tar.*; do
        case "$f" in
            *.xz)  xz --format=lzma -dc "$f" | tar -xf - -C "$WORK2/root" ;;
            *.gz)  tar -xzf "$f" -C "$WORK2/root" ;;
        esac
    done
    mkdir -p "$WORK2/root/DEBIAN"
    for f in "$WORK2"/control.tar.*; do
        case "$f" in
            *.xz) tar -xJf "$f" -C "$WORK2/root/DEBIAN" ;;
            *.gz) tar -xzf "$f" -C "$WORK2/root/DEBIAN" ;;
        esac
    done
fi
DYN2="$WORK2/root/Library/MobileSubstrate/DynamicLibraries/PetDFY.dylib"
BASE_SIZE=$(wc -c < "$DYN2")
python3 tools/patch-prompt.py "$DYN2"
PATCHED_SIZE=$(wc -c < "$DYN2")
if [ "$BASE_SIZE" != "$PATCHED_SIZE" ]; then
    echo "补丁后大小变化：$BASE_SIZE -> $PATCHED_SIZE（等长替换失败）" >&2
    exit 2
fi
DL2="$WORK2/root/Library/MobileSubstrate/DynamicLibraries"
cp -f "$VOICE_DYLIB" "$DL2/VoiceEnhance.dylib"
cp -f "$VOICE_PLIST" "$DL2/VoiceEnhance.plist"
cp -f "$PHOTOMOD_DYLIB" "$DL2/PDFYPhoto.dylib"
cp -f "$PHOTO_PLIST" "$DL2/PDFYPhoto.plist"
chmod 0755 "$DL2/VoiceEnhance.dylib" "$DL2/PDFYPhoto.dylib"
cp -f "$PROVIDER_PLIST" "$WORK2/root/Library/PreferenceBundles/PetDFYPrefs.bundle/Provider.plist"
cat > "$WORK2/root/DEBIAN/control" <<CTRL2
Package: com.chenlin8023.petdfy.fullmod
Name: 大肥鱼·增强版·完整回复（提示词补丁版）
Version: 1.2.1-2+fullmod.${FULL_BUILD}
Architecture: iphoneos-arm64e
Description: 在增强版基础上等长替换原版人格提示词（「一次尽量说一两句」→「一次说完整个答案」，双切片 4 处），并 hook 合并回复分拍为完整气泡；原版二进制其余字节未动，等长替换大小不变。安装前卸载其他大肥鱼包。
Maintainer: Chenlin8023
Author: 大肥鱼〇V〇（原作） / Chenlin8023（增强）
Section: Tweaks
Depends: mobilesubstrate, preferenceloader, firmware (>= 16.0)
Icon: https://repo.susubaby.cn/icons/PetDFY.png
Installed-Size: $(du -sk "$WORK2/root" | awk '{print $1}')
CTRL2
OUT2="packages/com.chenlin8023.petdfy.fullmod_1.2.1-2+fullmod.${FULL_BUILD}_iphoneos-arm64e.deb"
if command -v dpkg-deb >/dev/null 2>&1; then
    (cd "$WORK2/root" && dpkg-deb -bZxz . "$OLDPWD/$OUT2")
fi
echo "fullmod 包: $OUT2 ($(wc -c < "$OUT2") bytes)"
python3 - "$WORK2/root" <<'PY2'
import os, sys, struct
root = sys.argv[1]
d = open(os.path.join(root, "Library/MobileSubstrate/DynamicLibraries/PetDFY.dylib"), "rb").read()
need = ["一次说完整个答案", "内容完整不省略"]
enc = "utf-16-le"
ok = all(d.count(k.encode(enc)) >= 2 for k in need)
print("  fullmod dylib patched strings:", "OK" if ok else "MISSING")
p = os.path.join(root, "Library/MobileSubstrate/DynamicLibraries/PDFYPhoto.dylib")
d2 = open(p, "rb").read()
ct, cs = struct.unpack_from("<II", d2, 4)
print("  PDFYPhoto(fullmod) cs:", hex(cs), "merge-hook strings:", "OK" if b"merge beats" in d2 else "MISSING")
sys.exit(0 if ok and cs == 0x80000002 else 1)
PY2
