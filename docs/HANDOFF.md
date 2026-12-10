# PetDFY（大肥鱼）增强开发交接文档

> 面向新会话的完整交接：接手逆向、重做设置面板与布局、借鉴 dsh-go 融合前必读。
> 当前轮次接头记录：[`SESSION-HANDOFF.md`](SESSION-HANDOFF.md)（build-103 交付后实机出现安全模式 + 内核 panic，已诊断：截图实际成功、内核 panic 归因于越狱环境/内核层，无 SpringBoard .ips 定谳，本轮收工）。新会话先读该文件，再按本文历史背景接手。
> 最后更新：2026-12-09。当前任务为 **0.1.9-merge2 源码修复**，测试产物统一 `_scratch/PetDFY/current/PetDFY-source-latest.deb`。下方 full 基座策略与项目快照为历史背景，不能据此替换本轮源码测试包。

---

## 一、项目快照

| 项 | 现状 |
|---|---|
| 实机在用 | `com.chenlin8023.petdfy.full_1.2.1-2+full.N_iphoneos-arm64e.deb`（原版二进制逐字节 + 附加 hook） |
| 本地产物落点 | `analysis/petdfyvoice-1213/latest-full/`（唯一落点，覆盖下载，只放实机在用包） |
| 仓库 | `Chenlin8023/PetDFY-merged`（fork 自 hf805864818/PetDFY-merged；origin 已指 fork） |
| CI | push 自动构建（md/docs/MEMORY 不触发）；**不触发构建的提交：commit message 加 `[skip ci]`** |
| Release | build-N tag 三包并存：full（实机用）/ fullmod（提示词补丁变体，已回退为非默认）/ 源码版（还原线，聊天视图层有缺口勿用于日常） |
| 还原线 | `petdfy-src/` 本地克隆；还原度 68%、聊天视图层（layoutBubbles/beginBeat/enqueuePresentation）上游标注"待重写"——**只做参照，勿作为实机基座** |

**原版溯源**：大肥鱼〇V〇（dafeiyuOVO / 屿哥精选），包 `com.ojbkclub.petdfy`，闭源；角色资产 = Pal-AI-Lab（原设 溟月/上善无形，DeepSeek 女仆二创 ZipZipPipe，**CC BY-NC-SA 非商用**——重发布必须换素材）。用户设备另有 App 形态 Whaleness（com.lichaofan.dshmobile），其记忆备份格式 `PDFYMEM1` 已完整逆向（`petmemory-extract/`）。

## 二、目标二进制事实（原版 PetDFY.dylib）

- FAT arm64+arm64e，**符号表已 strip 但 ObjC 元数据完整**：PDChatController 189 方法 / PDComposerTextView 13 / PDCloudVoiceInput 33（`objc_dump.py` 可复验，与还原报告一致）
- selector 事实源 = 还原头文件 `petdfy-src/src/**/*.h`（上游按 methlist 逐一还原）
- dylib sha256 `d87edd09…27e2f8a42`（1.2.1 与 1.2.1-1/2/3 全线同哈希——各版本只是 repack）
- **逆向工具坑**：arm64e 认证指针低位掩码 `& 0xFFFFFF`；relative methlist entsize `0x8000000C`；selref 在 chained fixups 下解析不通（用还原头做事实源）

## 三、关键机制（源码+二进制交叉确证）

### 3.1 发送链（图片/文本）
```
send → [[composer] images] → sendHandler(text, images)【二元签名】
→ PDAIPetRuntime sendText:images: → PDChatService enqueueUserText:images:
→ 校验：AIAcceptImages 开启；每条 ≤4 张；条目须含 {"data": NSData ≤0x600000, "mime": png/jpeg/gif/webp}
→ 附件落盘 <dataDir>/attachments/<UUID>.jpg（NSFileProtection）
→ PDAIMessagesFromHistory 把历史图片事件转 base64 data-URI content parts
```
**hook 要点**：图片条目必须自行归一化成上述结构（原版归一化在内部 handler 块，`pasteImages:` 不做归一化）。

### 3.2 展示链（气泡/拍）
```
enqueuePresentation:{kind:"say", beats:[{text:…}…]} → beginBeat → revealNext 逐字
→ scheduleDismiss：timer block = setClosed:YES（关整个聊天面板）+ 兼管拍推进节奏
```
**⚠ scheduleDismiss 勿 hook**：timer 强延会造成"必须开关对话框才推进回复"（实测回归）。`BubbleSpeed` 原版语义 = 拍播完后停留延时的分母 `max(2.5, remaining/speed)`，打字速率是否受控未验证。

### 3.3 布局（layoutBubbles，原版 1130 指令）
- `inputFrame` = (16u, 12.5u+trayH, composerW=maxBubbleW−46u, composerH)
- **底部空隙带 22.5u**（inputFrame 底边以下、气泡底边以上）恒存在且不随尺寸变形 → 附加按钮锚 `CGRectGetY(inputFrame.frame)` 起放，永不遮挡
- closeButton 右上 (maxBubbleW−30u, 5u)；imageTray 顶部 (16u, 12.5u, composerW, trayH)
- 用户气泡上限 6、7 行换页自动移除；聊天面板闲置自动 close（原版节奏，勿改）

### 3.4 数据/清理
- 清空对话（clear_history）= 历史 + pendingAttachments + **整删 attachments/** + context-state.json；**不动记忆工作区**
- AI 工具白名单：delete_file / clear_history / clean_workspace；三系统文件（CONSTITUTION/PARTNER/KEY_MEMORY）删除受保护

## 四、SpringBoard hook 禁区与坑（全部实测）

| 禁区 | 症状 | 替代 |
|---|---|---|
| `UIDocumentPickerViewController` | init 时 forwarding 崩溃 → safe mode（.ips 实锤） | 无（远程视图控制器，SB 内无服务） |
| 剪贴板读 `public.file-url` | 静默拿不到（隐私限制） | 工作区目录轮询（待做，见 §6） |
| 模态 present 面板 | 蒙版遮罩 + 视图透明 + 触摸穿透 | 自有 UIWindow 方案（待做）或维持原版 UI |
| hook `scheduleDismiss` | 拍推进卡死，回复不推进 | 勿碰；停留时长走 BubbleSpeed |
| `[[nav] setNavigationBarTranslucent:]` | selector 不存在（属性在 navigationBar 上） | `[nav.navigationBar setTranslucent:NO]` |
| ARC 下 `(BOOL)?(指针):(nil)` 三元 | cast of BOOL to pointer | 直接用强类型属性 |
| JSON 转义层 | heredoc/Edit 里 `\n` 可能变真实换行进字符串字面量 | 用 `[NSString stringWithFormat:@"%c", 10]` 拼换行；`grep '@"$'` 排查 |

**Preferences-*.ips（bug_type 509 watchdog）**：设置 App 关闭超时被杀，与 hook 无关（hook 仅在 SpringBoard）。

## 五、当前代码状态（`photo-hook/PDFYPhoto.m` 精简后）

- **保留**：📷 按钮（空隙带定位）→ PHPicker → `PDPhotoNormalizeEntry`（2048/JPEG0.85/{"data","mime","width","height"}）→ 原版 `setImages:+pasteImages:+refreshImages:` 链；AIAcceptImages 开关说明弹窗；4 张上限与累加；PDFYPhoto.log 落盘日志（Media/，256KB 截断）
- **已移除**（函数留存历史见 git log）：对话记录面板（内嵌方案透明+触摸穿透未解）、文件导入（两种方案均不可用）、scheduleDismiss hook、fullmod 合并拍
- Makefile targets：PetDFY / PDFYEnhance / PDFYSecurity / PDFYPhoto（无 Mod）

## 六、待办方案（按优先级）

1. **文件输入（重构方向已定）**：工作区目录轮询——固定 `imports/` 目录（Filza 放文件）→ hook 或 AI 侧 list_files 增量识别 → 自动通知。菜单入口待面板重构后回归。
2. **记录面板替代方案**：内嵌 addSubview 透明+穿透未解；候选 = 自有 UIWindow（SpringBoard 允许多窗口，参照原版 PDWindow）或移植 prefs 侧 PDChatHistoryController。
3. **BubbleSpeed 语义拆分**：逆向确认逐字速率实现位置，把"打字速度/停留时间"拆成两个独立键。
4. **dsh-go 候选交互**（docs/guide/zh/01-chat.md 已读）：/export 对话打包 ZIP、图片全屏查看、确认卡片、/compact 上下文压缩、语音通话（远期）。
5. **提示词补丁变体**（fullmod 工具链保留）：`tools/patch-prompt.py` 等长 UTF-16LE 替换（简繁 2 句×双切片）；用户已改用"让大鲸鱼自改人格"方案，该变体非默认。

## 七、工具与流程索引

| 工具 | 用途 | 坑 |
|---|---|---|
| `tools/build-full.sh` | 组装 full 包（基座 sha256 断言 + 终审原版哈希） | `$VAR` 记得加大括号；路径带 `$WORK` 前缀 |
| `tools/patch-prompt.py` | fullmod 提示词等长补丁 | 码元数逐一 assert |
| `tools/verify-deb.sh` | 校验源码版 deb（full 包由 build-full 自检） | 已显式选源码版包 |
| `tools/check_contracts.py` | CI 合同门（nil/immutable/sprite） | — |
| `objc_dump.py`（analysis 根） | 原版 ObjC 类/方法表 dump | 见 §二 |
| `git commit -m "... [skip ci]"` | 不触发构建的提交 | — |
| CI 产物 | Release 三包 + Actions artifacts（build-logs） | failed run 也烧 build 编号 |

**发布红线（AGENTS.md）**：发包、推源站、改线上内容前必须先问；CI Release 属 fork 仓库自身产物，不受限。

## 八、路径表（设备）

| 数据 | 路径（jbroot 影子见 §四日志） |
|---|---|
| 数据根 | `/var/mobile/Library/Application Support/PetDFY/` |
| 图片附件 | `…/PetDFY/attachments/`（清空对话整删） |
| 记忆工作区 | `…/PetDFY/`（三件套+notes/.versions/archive/handoffs） |
| 语音身份 | `…/PetDFY/voice-identity.plist` |
| hook 日志 | `/var/mobile/Media/PDFYPhoto.log` |
| 素材根 | `/var/mobile/Xfy`（jbroot 影子内） |
| 偏好+API Key | `/var/mobile/Library/Preferences/com.susudear.petdfyprefs.plist` |
| 设置面板诊断 | 还原线才有 `/var/mobile/Media/petdfy-diag.txt`（full 包无） |
