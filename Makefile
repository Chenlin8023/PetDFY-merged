# PetDFY — Theos 工程（CI 构建用，基线：源码完整版 0.1.8-editable）
#
# 产出三个 dylib + 一份 layout（资源/plist/偏好包）：
#   PetDFY.dylib        主体（54 类，还原 + 可编辑化扩展）
#   PDFYEnhance.dylib   透明度 / 仅主屏 / 单击气泡
#   PDFYSecurity.dylib  数据目录与密钥文件权限
#
# 用法：
#   export THEOS=$HOME/theos
#   make assets        # 把 assets_src 装进 layout（CI 必做）
#   make clean all     # 只编译
#   make package       # 出 deb
#
# 注意：src/Aux 是 Windows 保留设备名，仓库中已重命名为 src/Auxiliary。

# 只出 arm64e：设备侧（A12+）的 Preferences.app / SpringBoard 只接受 arm64e，
# arm64 切片会被 dlopen_preflight 拒绝。本机 clang19 能编出正确 ABI（cpusubtype=0x80000002）；
# clang 11 只能产旧 ABI（0x2），链接出来也不可加载——本地自检必须用 ~/tc19。
export ARCHS ?= arm64e
export TARGET = iphone:clang:latest:16.0
export INSTALL_TARGET_PROCESSES = SpringBoard

# 链接器交给 clang 自己找：它优先用与自身同目录的 ld（Theos 工具链 / ~/tc19 内都是 Mach-O ld64）。
# 不要写 -fuse-ld=lld|ld64 这类「名字」——Darwin target 下 clang 直接报 invalid linker name，
# 真要指定只能是绝对路径（clang≥12 的 --ld-path=/abs/ld，clang11 的 -fuse-ld=/abs/ld）。
PD_LINKER =

BUNDLE_DIR = layout/Library/Application Support/PetDFY.bundle

include $(THEOS)/makefiles/common.mk

# ---------------------------------------------------------------- 主体
TWEAK_NAME = PetDFY
PetDFY_FILES = $(shell find src/Core src/Sources src/Ext -name '*.m')
PetDFY_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-unused-function \
                -Wno-nullability-completeness -Wno-objc-multiple-method-names \
                -Wno-unused-variable -Wno-unused-but-set-variable \
                -Isrc -Isrc/Core -Isrc/Sources -Isrc/Ext -Ishim -Wno-error
PetDFY_FRAMEWORKS = Foundation UIKit Metal MetalKit MetalPerformanceShaders QuartzCore \
                    CoreGraphics ImageIO AVFoundation AVFAudio AudioToolbox Security \
                    CoreFoundation CoreText Accelerate PhotosUI
PetDFY_PRIVATE_FRAMEWORKS = MobileCoreServices
# -lz：PDZipExtract 的进程内 ZIP 解压依赖 libz（iOS SDK 自带 libz.tbd）
# 链接器见文件头 PD_LINKER 说明（clang 用同目录 ld，不能写 -fuse-ld=<名字>）
PetDFY_LDFLAGS = -Wl,-undefined,dynamic_lookup -lz $(PD_LINKER)
PetDFY_INSTALL_PATH = /Library/MobileSubstrate/DynamicLibraries

include $(THEOS_MAKE_PATH)/tweak.mk

# ---------------------------------------------------------------- 增强层
TWEAK_NAME = PDFYEnhance
PDFYEnhance_FILES = src/Auxiliary/PDFYEnhance.m
PDFYEnhance_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Isrc -Isrc/Core -Isrc/Sources -Ishim -Wno-error
PDFYEnhance_FRAMEWORKS = Foundation UIKit
PDFYEnhance_LDFLAGS = $(PD_LINKER)
PDFYEnhance_INSTALL_PATH = /Library/MobileSubstrate/DynamicLibraries

include $(THEOS_MAKE_PATH)/tweak.mk

# ---------------------------------------------------------------- 权限加固
TWEAK_NAME = PDFYSecurity
PDFYSecurity_FILES = src/Auxiliary/PDFYSecurity.m
PDFYSecurity_CFLAGS = -fno-objc-arc -Isrc -Isrc/Core -Ishim -Wno-error
PDFYSecurity_FRAMEWORKS = Foundation
PDFYSecurity_LDFLAGS = $(PD_LINKER)
PDFYSecurity_INSTALL_PATH = /Library/MobileSubstrate/DynamicLibraries

include $(THEOS_MAKE_PATH)/tweak.mk

# ---------------------------------------------------------------- 相册选图 hook
# [Chenlin8023] 面向 1.2.1-3 原版二进制的附加 hook（full 包专用）：
#   hook 原版 PDChatController layoutBubbles，注入 📷 相册按钮；
#   不依赖主源码头文件，仅前置声明 + 运行时防御。
TWEAK_NAME = PDFYPhoto
PDFYPhoto_FILES = photo-hook/PDFYPhoto.m
PDFYPhoto_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-unused-variable -Wno-error
PDFYPhoto_FRAMEWORKS = Foundation UIKit PhotosUI
PDFYPhoto_LDFLAGS = $(PD_LINKER)
PDFYPhoto_INSTALL_PATH = /Library/MobileSubstrate/DynamicLibraries

include $(THEOS_MAKE_PATH)/tweak.mk

# ---------------------------------------------------------------- layout / 素材
.PHONY: assets
assets:
	@mkdir -p "$(BUNDLE_DIR)"
	@if [ -d assets_src/originals ]; then \
	  cp -R assets_src/originals assets_src/live "$(BUNDLE_DIR)/"; \
	  echo "assets -> $(BUNDLE_DIR)"; \
	else \
	  echo "assets_src/originals 不存在，跳过素材安装（仅编译）"; \
	fi
	@if [ -f assets_src/PDLayout.json ]; then cp assets_src/PDLayout.json "$(BUNDLE_DIR)/PDLayout.json"; fi

after-install::
	install.exec "killall -9 SpringBoard" || true

# ---------------------------------------------------------------- 打包剔除
# [2026-11-30] 源码版 deb 剔除 PDFYPhoto hook：它是"原版二进制专用"注入件
# （hook 原版 layoutBubbles 注入 📷），源码线已有原生相机按钮，叠加会出现
# 两个相机图标并按原版几何错位摆放。full 包不受影响：
# tools/build-full.sh 从 .theos obj 取 PDFYPhoto.dylib 编译产物。
after-stage::
	@rm -f "$(THEOS_STAGING_DIR)/Library/MobileSubstrate/DynamicLibraries/PDFYPhoto.dylib" \
	       "$(THEOS_STAGING_DIR)/Library/MobileSubstrate/DynamicLibraries/PDFYPhoto.plist"
	@echo "after-stage: PDFYPhoto 已从源码版 staging 剔除"
