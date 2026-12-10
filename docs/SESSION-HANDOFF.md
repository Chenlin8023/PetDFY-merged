# PetDFY 当前会话接头记录

> 用途：对话轮次耗尽或需要新开会话时，先读本文件恢复工作上下文。
> 更新时间：2026-12-09
> 关联旧会话：`sess_b9411585-0eef-4a40-a7bc-4c52315c8be1`（PetDFY 回复气泡显示修复）

## 目标

本轮目标是 `0.1.9-merge2` 逆向源码修复：

1. 保留 build-76 输入法组合保护和数据维护回调签名修复。
2. 增加 build-77 请求体 JSON 编码保护。
3. 针对 2026-12-09 实机崩溃，保护 HTTP 200 工具回执的 JSON 序列化，保持工具循环可恢复。
4. 修改后走 Apple 官方工具链 CI 生成测试包；不合并 `main`，不创建正式 Release。

当前下一测试包为下文最新提交对应的源码版 deb。

## 仓库与当前状态

- 本地仓库：`D:/WorkBudy/iOS-Tweaks/PetDFY-merged/`
- origin：`https://github.com/Chenlin8023/PetDFY-merged.git`
- upstream：`https://github.com/hf805864818/PetDFY-merged.git`
- 当前分支：`test/ime-composition-maintenance`
- 当前源码提交：`4127215254f21b11f406a9f43f6269d8b8ca22ee`（build-103 点按/列表/截图一次性，CI 与验包通过，待实机；详见末尾 build-103 节）
- 前一提交：`02cdc86d70e3e5ec8d9b3703a6e7ff2d6b9db0bc`（build-84 语音计时器 + helper 诊断 + 录音 HUD）
- 提交说明：`fix(chat): remove stray turnStateHandler call`
- 工作树：源码与交接文档已推送；未合并 `main`
- 基线：`fix/ask-display-parity` / `e2541518854fdd3a82b2ae19d0c2855f96a3417e`（build-75）

## 已完成改动

### 1. 输入法组合保护

文件：`src/Sources/PDComposerTextView.m`

`layoutSubviews` 原先每次布局都把整段 `self.text` 重新赋给 `attributedText`。现在只有在 `self.markedTextRange == nil` 时才重写；组合输入期间保留系统的 marked text 和光标状态。

控制器已有的保护仍保留：`src/Sources/PDChatController.m` 的 `textViewDidChange:` 在 `markedTextRange` 非空时跳过面板重排。

### 2. 数据维护回调签名

文件：`src/Sources/PDChatService.m`

实例方法 `-performDataMaintenance:path:completion:` 统一为：

```objc
void (^)(NSError *error)
```

- 操作成功：回调 `nil`
- 操作失败：回调 `NSError *`
- `clean_workspace` 返回失败但没有错误对象时，补充“清理失败。”错误
- 不要把这个实例方法与 `+requestDataMaintenance:path:completion:` 混淆；后者仍使用偏好端的错误消息链路

对应声明已在 `src/Sources/PDChatService.h`，调用点 `handleDataMaintenanceRequest:` 与签名一致。

### 3. 请求体 JSON 编码保护

文件：`src/Sources/PDAIMissingSymbols.m`

- 请求体序列化前先用 `isValidJSONObject:` 检查；失败时递归识别首个非法值类型，支持检测非有限 `NSNumber`、非字符串字典键、循环容器和过深嵌套。
- `isValidJSONObject:` 与 `dataWithJSONObject:options:error:` 均置于 `@try/@catch` 边界；异常或无 payload 返回 `com.susudear.petdfy.chat` code `16`，沿 `requestRound → finish:` 现有错误链结束本轮，不提交无效请求。
- 诊断只记录阶段、异常名/错误域、值类型和错误码；不记录请求体、提示词、API key 或用户内容。
- 尚未据此断言素材损坏，也未修改素材包、历史持久化或响应发送逻辑。

### 4. HTTP 200 工具回执 JSON 保护

文件：`src/Sources/PDChatService.m`

- `recordTool:receipt:` 原先直接把 handler 的 `id result` 放进 receipt 后调用 `dataWithJSONObject:error:NULL`；该 Foundation writer 调用没有校验或异常保护。
- 扩充既有 `PDJSONSafeValue` 并让工具回执只用归一化副本进行 JSON 编码；覆盖 NSData、嵌套容器、非有限 NSNumber、循环引用、非字符串键和过深嵌套。媒体交接仍使用原 receipt。
- 编码失败时保留 `tool_call_id`，将工具文本回执替换为固定、有效的 JSON 错误内容，让服务继续处理回合；诊断只记录工具名、对象类型、异常名/错误域/码，不写入参数、结果、用户文本或密钥。
- 该改动尚待本轮 CI；不能宣称 build-77 已包含此保护。

## 前序 build-76 验证与测试包

本地通过：

```text
python -I tools/check_contracts.py
python -I tools/check_layers.py .
python -I tools/check_structure.py .
git diff --check
```

CI：

- Workflow：`build-deb`
- Run：`48176479112`
- URL：<https://github.com/Chenlin8023/PetDFY-merged/actions/runs/48176479112>
- Run number：`76`
- 触发：`workflow_dispatch`
- 分支：`test/ime-composition-maintenance`
- 提交：`5d73cf9560cdb95f8c7bef35a4821a15a8a5f955`
- 结果：success
- 契约门、设置页构建、布局构建、dylib/package、selector parity、full package、arm64e 校验、artifact 上传全部通过
- `Publish Release (rollback anchor)`：skipped
- 未创建 `build-76` tag/Release；正式 Release 仍停在 `build-73`

artifact 本地落点：`D:/WorkBudy/iOS-Tweaks/_scratch/petdfy-build-76/`

**前序 build-76 源码包（当前应测试下文 build-77）：**

`D:/WorkBudy/iOS-Tweaks/_scratch/petdfy-build-76/PetDFY-deb-0.1.9-merge2+build.76/com.ojbkclub.petdfy_0.1.9-merge2+build.76_iphoneos-arm64e.deb`

SHA-256：

`7d0d9888cfc5ad8d5a8ba995dfd68961b79707eeca2309f165ea4291409eed21`

同目录的 `com.chenlin8023.petdfy.full_1.2.1-2+full.76_iphoneos-arm64e.deb` 是原版二进制加 hooks，**不包含本轮两处源码修复**，不要用它验证首字母或维护回调。

## 2026-12-09 后续：请求体 JSON 编码保护

源码提交已追加在同一测试分支：

- 提交：`5d6f16122a0ed4f1214031f805bb69e7be8679cd`（`fix(chat): guard request JSON encoding`）
- 修改：`src/Sources/PDAIMissingSymbols.m`；仅请求体序列化边界，保留前序 IME 与维护回调修复
- 本地门禁：`check_contracts.py`、`check_layers.py`、`check_structure.py`、`git diff --check` 全通过
- CI：run `48187671390`，<https://github.com/Chenlin8023/PetDFY-merged/actions/runs/48187671390>，Apple/Xcode 工具链 `build-deb` success；合同门、Prefs、layout、dylib/package、selector parity、full package、arm64e 验证、artifact 上传成功；Release step skipped
- build-77 源码包：`D:/WorkBudy/iOS-Tweaks/_scratch/petdfy-json-guard/PetDFY-deb-0.1.9-merge2+build.77/com.ojbkclub.petdfy_0.1.9-merge2+build.77_iphoneos-arm64e.deb`
- SHA-256：`d4ea92649912e3b1afb473f2a1f6ab14db6a17fa68bf2c6891fc37eebad88e92`
- 本地只读核验：deb ar/tar 与 control 元数据有效；源码包内 `PetDFY.dylib` 为 arm64e，`LC_UUID=7cd00f625a4f30f896b91790451678b5`，包含 `[request-json]` 诊断标记
- `com.chenlin8023.petdfy.full_1.2.1-2+full.77_iphoneos-arm64e.deb` 是原版二进制加 hooks，不包含本次源码保护，不要用于验证本次修复

### build-77 实机崩溃与素材导入证据（2026-12-09）

- `SpringBoard-2026-12-09-133746.ips`：`bug_type=309`、主线程 `EXC_CRASH/SIGABRT`；`lastExceptionBacktrace` 为 Foundation `_writeJSONValue → _writeJSONObject → +[NSJSONSerialization dataWithJSONObject:options:error:]` 后进入 `PetDFY.dylib+0x8a248 → +0x8a09c`。
- IPS 中 PetDFY arm64e 镜像 UUID `7cd00f62-5a4f-30f8-96b9-1790451678b5` 与本地 build-77 源码包内 dylib UUID 完全相同。两个偏移的源码函数级映射仍需精确静态核对；当前 `recordTool:receipt:` 是高相关候选，不把时间与调用链相关性写成已经完成的反汇编映射。
- 诊断日志时间线：13:37:44 发送；13:37:46 收到 HTTP 200、`toolCalls=1`；13:37:46 IPS 记录 JSON writer 异常；13:37:53 SpringBoard 新 PID 启动；13:37:54 与 13:37:58 才出现同 ZIP 的 `extract failed (123 files, err=structure)`。因此已记录的导入失败发生在这次崩溃后的重启中，不能据此认定 ZIP 解压先导致该崩溃。
- `ExcUserFault_SpringBoard-2026-12-09-133610.ips` 是更早的 `bug_type=308` / `EXC_GUARD` / `LIBXPC XPC_EXIT_REASON_FAULT` 诊断，不是上述 309 crash 栈。
- `PDAssetInstaller.assetRootIsComplete:` 只接受 `live/model.json` 或 `originals/model.json` 至少一项，并要求 `originals/` 或 `tex/` 至少一项。`123 files` 是成功写出的普通文件数，不是 ZIP 条目总数；结构仍不完整时会清 staging 并返回，安装 target 尚未触碰。失败不会写 `.asset-import-token`，源 ZIP 保留，后续启动/延迟检查会重试。现无该 ZIP 内容，不能断定具体缺少哪条路径，也不放宽校验。
- selfcheck 的 `feat:0 tables:1 models:4` 是活动模型 schema 信息；没有 ZIP 到活动模型的来源链，不能用来认定这份 ZIP 的内容或崩溃根因。

## 当前测试包：build-78 工具回执 JSON 保护

- 源码提交：`3072b8ad1d53ddf9398d797c6eaef444b290d413`（`fix(chat): guard tool receipt JSON encoding`）
- 修改：仅 `src/Sources/PDChatService.m`；保护 `recordTool:receipt:`，保留 `tool_call_id` 和原始 receipt 的媒体交接。
- 本地检查：`check_contracts.py`、`check_layers.py`、`check_structure.py`、`git diff --check` 全通过。
- CI：run `48255629982` / build `78`，<https://github.com/Chenlin8023/PetDFY-merged/actions/runs/48255629982>；Apple/Xcode 构建、Prefs、layout、dylib/package、selector parity、full package、arm64e 验证、artifact 上传均成功；Release step skipped。
- 源码版测试包：`D:/WorkBudy/iOS-Tweaks/_scratch/petdfy-tool-json-guard/PetDFY-deb-0.1.9-merge2+build.78/com.ojbkclub.petdfy_0.1.9-merge2+build.78_iphoneos-arm64e.deb`
- SHA-256：`872b6bf881b0f269df7fbef3838572fffa016950585f94609ebfe2c351b7317b`
- 本地只读核验：包元数据 `com.ojbkclub.petdfy` / `iphoneos-arm64e`；PetDFY.dylib arm64e UUID `c102b545-f8bc-385f-9d4e-784035edd9cb`；包含 `[tool-json]` 和失败回执标记。CI selector parity `TOTAL missing: 0`。
- 同批 `com.chenlin8023.petdfy.full_1.2.1-2+full.78_iphoneos-arm64e.deb` 是原版二进制加 hooks，不含本次源码保护，不用于验证。

### build-78 实机回执与 build-79 修复（2026-12-09）

- build-78 实机安装后不再崩溃，但发送提示词收到供应商 400：`An assistant message with 'tool_calls' must be followed by tool messages responding to each 'tool_call_id'. (insufficient tool messages following tool_calls message)`；diag(6) 08:59:47 `[net] status=400 bytes=315`，请求在构建阶段就被拒。
- 根因：build-77 崩溃发生在 `recordTool` 落盘前，`conversation.json` 里留下「assistant 带 tool_calls、没有对应 tool 回执」的孤儿消息。这一历史数据问题在 build-78 让工具回执不再崩溃之后才暴露出来；与素材 ZIP 无关。
- build-79（`581b06f`，`fix(chat): repair orphaned tool_calls before request`）只改 `src/Sources/PDAIMissingSymbols.m` 的 `PDAIMessagesFromHistory`：新增 `PDAIRepairToolCallMessages`，在请求副本上为每个缺失的 `tool_call_id` 合成 `{"error":"tool call interrupted"}` tool 回执、紧跟其 assistant 消息，丢弃无主 tool 回执，剥除无有效 ID 的 `tool_calls`；不改写磁盘历史、不丢调用声明，不改素材/存储格式/工具逻辑。
- 诊断新增 `[history-repair] synthesized=N dropped=N stripped=N`，只记数量，不含消息内容。
- 本地 `check_contracts.py`/`check_layers.py`/`check_structure.py`/`git diff --check` 全通过。
- CI：run `48266730849` / build `79`，<https://github.com/Chenlin8023/PetDFY-merged/actions/runs/48266730849>；Apple/Xcode 构建、Prefs、layout、dylib/package、selector parity（TOTAL missing 0）、full package、arm64e 验证、artifact 上传均成功；Release step skipped。
- 源码版测试包：`D:/WorkBudy/iOS-Tweaks/_scratch/petdfy-history-repair/PetDFY-deb-0.1.9-merge2+build.79/com.ojbkclub.petdfy_0.1.9-merge2+build.79_iphoneos-arm64e.deb`
- SHA-256：`6fddd49acf649ebadcf68096484a815d0bfad6cb7ae1498e0e0dfd334510327f`
- 本地只读核验：包元数据 `com.ojbkclub.petdfy` / `iphoneos-arm64e` / `0.1.9-merge2+build.79`；PetDFY.dylib arm64e UUID `9544da79-6cd8-3280-bcc5-abc6678446b2`；包含 `[history-repair]` 与 `tool call interrupted` 标记。
- 同批 `com.chenlin8023.petdfy.full_1.2.1-2+full.79_iphoneos-arm64e.deb` 是原版二进制加 hooks，不含本次源码修复，不用于验证。

### 实机验证与后续

- build-79 尚未实机安装/验证；CI 成功只证明 Apple 工具链编译、打包和既有静态门禁通过。
- 设备上先移除旧版，再安装上面的 build-79 **源码版**，发送同一条提示词：预期不再出现 400，`[history-repair]` 记录一次合成数，随后正常进入工具轮次。
- 回归普通工具调用及截图/媒体交接；`[tool-json]` 应只在回执异常时出现，且不含正文或密钥。
- 素材导入器未改；当前 IPS 的崩溃先于重启后的 `err=structure` 日志。要判断 ZIP 缺项，另提供 ZIP 或本机中央目录清单/有限相对路径样本。
- 崩溃 IPS 中的 PetDFY UUID 与 build-77 匹配，但 `+0x8a248/+0x8a09c` 的函数级映射仍标未确认；若后续有与报告 UUID 配对的符号/反汇编证据，再补映射。新报告应保存镜像 UUID、调用栈和包 SHA。
- 不合并 `main`、不创建正式 Release/tag、不更新源站。实机通过后由用户另行决定后续。

## 下一步

1. 在设备安装 build-79 源码版 deb（先卸旧版），发送同一条提示词，确认 400 消失、能正常进入工具轮次。
2. 检查 `[history-repair] synthesized=…` 是否只在首次请求出现（旧历史修复后不再重复）；`[tool-json]` 是否仅在异常回执时出现且不含正文。
3. 回归普通工具和截图/媒体结果；记录设备/iOS、安装包 SHA、日志与新 `.ips`。
4. 如需单独解决素材包结构，提供 ZIP 或有限路径清单；不放宽 `assetRootIsComplete:` 的要求。

## build-80：输入气泡布局重做 + 长按语音链路修复（2026-12-09）

通信/图片已正常后，用户反馈两个问题：①大量文字时输入气泡高度滞后（首行被裁、第三行才撑开），BubbleSize 调小后相机/发送挤占文字（一行仅 5 字）；②长按桌宠进入全屏黑界面+麦克风图标但无录音动作，原版 1.2.1 是输入框内录音转写。用户授权本轮不再遵守"一次只改一个变量"。

### 输入布局（`PDChatController.m`）
- 输入气泡宽度与回复气泡缩放解耦：`inputW = MIN(viewW−20u, MAX(maxBubbleW, viewW*0.78))`，`BubbleSize` 再小也保留可读宽度。
- `layoutComposer:` 测量宽度改为真实可用宽度：扣掉发送区 60u、相机 26u、文本左右内边距 16u；测量属性带与 `PDComposerTextView.layoutSubviews` 相同的段落行高（`font.lineHeight*unit`）。
- 高度改为 `composerH = MAX(34u, maxH + 20u)`（3u 上下边 + 6u 文本内边距 ×2 = 18u，再留 2u），修复首行被裁；超过 6 行才滚动。
- 文本区 `lineFragmentPadding=0`，与测量一致；相机按钮改为左缘 4u、与发送按钮同底对齐（26u 宽）。
- `textViewDidChange:` 不再只 `setNeedsLayout`，直接 `layoutBubbles` + `scrollRangeToVisible`，第二行即同步长高。

### 长按语音（`PDPetView.m` / `PDOverlayController.m` / `PDPreferences.m` / `prefs-src/Root.plist`）
- 长按默认动作由 `menu` 改为 `voice`（设置面板 validValues 本就有 voice，default 同步改 voice）；`PDPreferences` 允许值补 voice。
- 长按 Began 开始录音，Ended/Cancelled 发 `voiceEnd` 命令 → `PDChatController endVoiceInput` 调 `finish`，松手即转写。
- 语音默认开启；关闭开关改为 `/var/mobile/Media/petdfy-voice-off`。

### 语音服务链（`PDVoiceServiceConnection.m` / `PDCloudVoiceInput.m`）——六个实锤 bug
1. helper 路径多拼一层 `petdfy-voice-helper`；实际是可执行文件 `<jbroot>/Library/Application Support/PetDFY/petdfy-voice`。改为 jbroot + `/var/jb` + `/` 三候选、要求 executable。
2. spawn 把 socket 接到 fd 3、stdin 接 `/dev/null`；按原版注释改为 fd 0/1 + stderr `/dev/null`，argv 只传 path。
3. 请求帧用主机序且漏类型字节；改为 `[BE32=1+JSON长度][0x01][JSON]`（与 `sendPCM` 的帧格式一致）。
4. **读回事件被 `writeFrame:` 又写回 helper**，从未 `parseEvents`；改为 append 到 `input` 并解析，ready/partial/final 才可能到达。
5. AudioQueue 回调只新建 buffer 入队、从不转发 PCM；改为预分配 3×0xC80 buffer，回调把 PCM 交给 `consumePCM` 后复用原 buffer。
6. partial 只更新预览，final 未回填；completionHandler 增加 `finishDictationText:`。

### 诊断
`[voice] start lang=… recordPermission=…`、`helper=…`、`helper 已拉起 pid=…`、`posix_spawn 失败 rc/errno`、`capture start status`、`收到首批 PCM len`、`[voice] end`。仍不含音频内容。

### 构建
- 提交 `2a03876`（`fix(chat,voice): auto-size composer and repair voice pipeline`），本地三项静态门禁 + `git diff --check` 通过。
- CI：run `48272269450` / build `80`，<https://github.com/Chenlin8023/PetDFY-merged/actions/runs/48272269450>；Apple/Xcode 构建、Prefs、layout、dylib/package、selector parity（TOTAL missing 0）、full package、arm64e 验证、artifact 上传成功；Release step skipped。
- 源码版测试包：`D:/WorkBudy/iOS-Tweaks/_scratch/petdfy-layout-voice/PetDFY-deb-0.1.9-merge2+build.80/com.ojbkclub.petdfy_0.1.9-merge2+build.80_iphoneos-arm64e.deb`
- SHA-256：`e3cb9cfbbc288bb8c4d13dc03b70077feb1e53442e92c1a84665b4cee1b65689`
- 本地只读核验：`0.1.9-merge2+build.80` / `iphoneos-arm64e`；dylib arm64e UUID `a4f28d63-f474-376b-9387-9038f421dab8`；包含 `[voice] helper=`、`capture start status`、`recordPermission`、`[history-repair]`、`tool call interrupted` 标记。
- 同批 `full.80` 是原版二进制加 hooks，不含本轮源码修复，不用于验证。

### 实机验收点
1. 输入 1→2→3 行：气泡逐行即时长高，首行不被裁；BubbleSize 0.6 时仍保持整行可读，相机/发送不压字。
2. 长按桌宠：进入输入框录音（占位「正在开启语音输入…」），松手后 partial/final 回填输入框；不再出现"全屏黑+麦克风但无动作"。
3. 若录音失败，看 `[voice]` 日志：`recordPermission` 是否 Granted、helper 是否拉起、`capture start status`、是否有首批 PCM、helper 是否返回 error/ready。springboard 若麦克风权限未授予，需要 TCC 侧处理（不在本轮范围）。

## build-81：长按录音 SIGBUS 修复 + 气泡比例/字号实时刷新（2026-12-09）

### 崩溃证据
`SpringBoard-2026-12-09-174615.ips`：`bug_type=309`、`EXC_BAD_ACCESS/SIGBUS`、`subtype 0x105`、faultingThread 16、queue `petdfy.cloudvoice`。栈：

```text
objc_msgSend
PetDFY.dylib+0x73ab0   ← startCommand:payload: 内，紧接 bl _jbroot 的 claimAutoreleasedReturnValue
PetDFY.dylib+0x736b8   ← startWithModel:traditional:
PetDFY.dylib+0x834c0   ← startWithLanguage: 的 dispatch 块
```

`llvm-objdump` 反汇编确认：`startCommand` 在 `0x73aa8 bl _jbroot` 后立刻 `0x73aac bl _objc_claimAutoreleasedReturnValue`。源码把 `jbroot` 声明成 `NSString *jbroot(NSString *)` 并直接调用，但该 C 符号实际 ABI 返回的不是 Objective-C 对象；ARC 对返回值做 claim 时解引用非对象指针 → SIGBUS 0x105。

### 修复
- `PDVoiceServiceConnection.m`：删除 `extern jbroot` 与 `dlsym`；helper 路径改用 `PDJailbreakExisting(@"/Library/Application Support/PetDFY/petdfy-voice")`（`PDJailbreak.h` 会扫描 rootful、`/var/jb`、`/var/containers/Bundle/Application/.jbroot-*`、`/rootfs`），再加 `/var/jb` 与 `/Library` 兜底；仍要求 executable。
- 崩溃点不再有任何 `_jbroot` 引用。

### 气泡比例 / 字号实时刷新
- 原热重载链：设置页 → Darwin `com.susudear.petdfyprefs/saved` → `PDOverlayPrefsChanged` → `reloadEditableAppearance`；后者只重载外观/发色/布局，**没有通知 chat**。且 chat 读的是 `[PDPreferences shared]` 单例，overlay 重载的是自己的 `_preferences` 实例 → 值永远旧。
- 修复：`reloadEditableAppearance` 增加 `[self.chatController reloadPreferences]` 与 `[self.ai reloadPreferences]`；`PDChatController.reloadPreferences` 开头 `[prefs reload]`，结尾在视图已加载且未关闭时直接 `layoutBubbles`。
- 现在设置页改 `BubbleSize` / `FontSize` 后，已打开的聊天面板立即重排（键名仍是 BubbleSize / FontSize）。

### 构建
- 提交 `23367bd`（`fix(voice,chat): drop unsafe jbroot call and live-reload chat prefs`），本地三项静态门禁 + `git diff --check` 通过。
- CI：run `48275260251` / build `81`，<https://github.com/Chenlin8023/PetDFY-merged/actions/runs/48275260251>；Apple/Xcode 构建、Prefs、layout、dylib/package、selector parity（TOTAL missing 0）、full package、arm64e 验证、artifact 上传成功；Release skipped。
- 源码版测试包：`D:/WorkBudy/iOS-Tweaks/_scratch/petdfy-voice-crashfix/PetDFY-deb-0.1.9-merge2+build.81/com.ojbkclub.petdfy_0.1.9-merge2+build.81_iphoneos-arm64e.deb`
- SHA-256：`93c1d14fff68353ec30aa6249dc180a430f84a3e49f45a62a340ca1cb30c3555`
- 本地只读核验：`0.1.9-merge2+build.81` / `iphoneos-arm64e`；dylib arm64e UUID `66045e5e-7012-3b44-a5ca-1cfdcb8ab313`；`[voice] helper=`、`capture start status`、`[history-repair]`、`tool call interrupted` 标记在包内；二进制中已无 `_jbroot` 字符串引用。
- 同批 `full.81` 是原版二进制加 hooks，不含本轮源码修复，不用于验证。

### 实机验收点
1. 长按桌宠不再进安全模式；日志应有 `[voice] helper=…` / `helper 已拉起 pid=…` / `capture start status` / `收到首批 PCM`。若仍失败，按 `[voice]` 行定位（helper 未找到、spawn errno、permission、service error）。
2. 设置页改气泡比例/字号：已打开的聊天面板应立即变化；输入框宽度下限仍生效。

## build-82：语音 helper 诊断与录音状态条（2026-12-09）

### 实机证据（diag(9)，build-81）
- 长按不再安全模式（`_jbroot` 崩溃已消除）。
- `[voice] 语音输入=ON`；`hover pressed: tag=1 action=voice`；`[voice] start lang=zh-Hans recordPermission=1735552628` —— 该枚举在 SpringBoard 内返回异常值，不是 0/1/2，不能作为硬闸门。
- `[voice] helper=<.jbroot-…>/Library/Application Support/PetDFY/petdfy-voice` 后只有 `[voice] read done err=89`（`ECANCELED`），没有 `capture start`/首批 PCM → helper 已拉起但立刻退出，socket 被取消。
- `[voice] helper 已拉起` 之类的日志可能被 `PDDiagLog` 的 14 字符前缀限流吞掉（`[voice] helper=` 与 `[voice] helper 已拉起` 同前缀）。

### 本轮改动
- `PDVoiceServiceConnection.m`
  - helper stderr 改写到 `/var/mobile/Media/petdfy-voice.err`（不再 `/dev/null`），下次可直接看退出原因。
  - spawn socket 同时 dup 到 fd 0/1/3，兼容不同 helper 版本读的 fd。
  - `posix_spawn_file_actions_addchdir_np` 把工作目录切到 helper 所在目录，避免相对路径资源失败。
  - 子进程退出用 `waitpid(WNOHANG)` 记录 `status`（`[voice-child] exit`）；读错误改为 `[voice-read] done err=… (strerror)`；spawn 成功/失败改用 `[voice-spawn]` 前缀，避免被限流。
- `PDCloudVoiceInput.m`
  - 去掉 `recordPermission != Granted` 的硬返回（该值在 SpringBoard 内不可信）；只记录 `[voice-perm]`，让 `AVAudioSession`/AudioQueue 用真实错误码报错。
- `PDChatController.m`
  - 新增录音状态条：`🎙 正在聆听… 松手结束`（录音中，脉冲闪烁）→ `✍️ 正在转写…`（松手后）→ 完成/失败移除；挂在聊天视图顶部，tag `0x7E57`。
  - `startVoiceInput` / 语音 `stateHandler` / `endVoiceInput` / `completionHandler` / `cancelVoiceInput` 全部接入。

### 构建
- 提交 `3dd22c5`（`fix(voice): capture helper stderr and show recording HUD`）+ `654f9dd`（去掉 iOS 不可用的 `posix_spawn_file_actions_addchdir_np`）+ `02cdc86`（初始化 `_lastAudioAt/_lastSpeechAt/_recordedAt`，修复首次 tick 立即误判 12 秒音频超时 → cancel/err=89）。
- 中间失败记录：run `48278479722` 在 `Build dylibs + package` 失败（`posix_spawn_file_actions_addchdir_np` unavailable on iOS）；run `48278943013` 因发现计时器 bug 被主动取消，未作为交付；因此 build 编号跳到 84。
- 最终 CI：run `48279501029` / build `84`，<https://github.com/Chenlin8023/PetDFY-merged/actions/runs/48279501029>；Apple/Xcode 构建、Prefs、layout、dylib/package、selector parity（TOTAL missing 0）、full package、arm64e 验证、artifact 上传成功；Release skipped。
- 源码版测试包：`D:/WorkBudy/iOS-Tweaks/_scratch/petdfy-voice-watchdog/PetDFY-deb-0.1.9-merge2+build.84/com.ojbkclub.petdfy_0.1.9-merge2+build.84_iphoneos-arm64e.deb`
- SHA-256：`fd95542c9ed935abfb1c4dd9607dcb163a91e951e3e06cbf0f1fc727bed7612e`
- 本地只读核验：`0.1.9-merge2+build.84` / `iphoneos-arm64e`；dylib arm64e UUID `b92795e7-e7ed-3379-8189-d85e170797fd`；`[voice-spawn]`、`[voice-child]`、`[voice-read]`、`petdfy-voice.err`、`[voice-perm]`、`正在聆听/正在转写`（UTF-16）均在包内。
- 同批 `full.84` 是原版二进制加 hooks，不含本轮源码修复，不用于验证。

### 实机验收点
1. 长按/点语音后应看到顶部“🎙 正在聆听… 松手结束”；松手变“✍️ 正在转写…”。
2. 若仍无转写：回传 `petdfy-diag.txt` 的 `[voice-*]` 行 **以及 `/var/mobile/Media/petdfy-voice.err`**（helper 自己的 stderr），可直接判断是 fd、协议、网络还是签名/权限。
3. 气泡比例/字号的半秒延迟已接受（不阻塞）。

## build-85：语音 fd/键盘/协议诊断（2026-12-09）

### 实机证据（diag(10) + SpringBoard-2026-12-09-182553.ips）
- 第一次长按：`[voice-spawn] pid=24340` 成功，但同一秒 `[voice-read] done err=89 (Operation canceled)`、`[voice-child] exit ... status=15`（SIGTERM）→ 说明客户端在启动后立刻 `cancel`（`PDVoiceServiceConnection.cancel` 会 `kill(pid, SIGTERM)`），不是 helper 自己退出。
- 第二次长按：`[voice-spawn] fail rc=9 errno=2`（posix_spawn EBADF）→ 随后 SpringBoard `SIGBUS 0x105`，栈 `objc_msgSend ← PetDFY+0x74338 ← +0x73700 ← +0x83ed4`（spawn 失败分支内的 setter，0x83ed4 是 `startWithLanguage` 块调用 `startWithModel` 的返回点）。
- 根因：build-84 为兼容把 socket 额外 dup 到 fd 3；当 `sockets[0]` 恰好是 3 时，后续 `addclose(sockets[0])` 会把 dup 目标关掉 → 第二次 spawn EBADF。**原版只用 fd 0/1**。
- UI：`showComposer` 的 `becomeFirstResponder` 是异步排主队列；`startVoiceInput` 里的同步 `resignFirstResponder` 先执行，随后键盘又被拉起 → 长按看起来像“进入打字模式”。

### 修复
- `PDVoiceServiceConnection.m`：删除 fd 3 dup，严格按原版 fd 0/1 + stderr 落盘 + close 两端；`fail:` 记录 `[voice-fail] code= input= head=<前16字节hex>`；收到事件首次出现时记录 `[voice-event] type=…`（用于判断协议是否被 helper 的 stdout 日志污染）。
- `PDChatController.m`：`startVoiceInput` 在 `showComposer` 后再 `dispatch_async` 一次 `resignFirstResponder`（排在 showComposer 的 become 之后），录音期间保持键盘收起；结束时补一次 `layoutBubbles` 让输入框可见。

### 构建
- 提交 `4c9a2c6`（`fix(voice): match original fds and log helper frames`）+ `ef37f8e`（`fix(voice): keep keyboard hidden during dictation`）+ `7a9e5de`（删掉误加的 `turnStateHandler` 调用）。
- 中间失败：build-85（run `48281933374`）编译失败 `turnStateHandler` property not found；build-86（run `48281742539`）因发现键盘异步问题主动取消；最终 build-87。
- CI：run `48282420305` / build `87`，<https://github.com/Chenlin8023/PetDFY-merged/actions/runs/48282420305>；编译、selector parity（TOTAL missing 0）、arm64e、artifact 上传成功；Release skipped。
- 源码版测试包：`D:/WorkBudy/iOS-Tweaks/_scratch/petdfy-voice-fd/PetDFY-deb-0.1.9-merge2+build.87/com.ojbkclub.petdfy_0.1.9-merge2+build.87_iphoneos-arm64e.deb`
- SHA-256：`8108f4565139752cfec2d1aa25695320a1deb819fa1f58b4797d099977154aa7`
- 本地只读核验：`0.1.9-merge2+build.87` / `iphoneos-arm64e`；dylib arm64e UUID `93ebda3a-7545-3cd3-9057-9a1ec4dd3670`；`[voice-fail]`、`[voice-event]`、`[voice-spawn]`、`[voice-child]`、`petdfy-voice.err`、`正在聆听/正在转写`（UTF-16）均在包内。
- 同批 `full.87` 不含本轮源码修复，不用于验证。

### 实机验收点
1. 长按只应看到顶部 HUD「🎙 正在聆听… 松手结束」，不应弹键盘；输入框应可见。
2. 若仍失败：回传 `[voice-*]` 行与 `/var/mobile/Media/petdfy-voice.err`。`[voice-fail] head=` 给出 helper 首个包的十六进制；`[voice-event] type=` 若出现则说明协议已被解析。

## build-88：语音事件回调 ABI 根因（2026-12-09）

### 实机证据（build-87）
- 长按出现顶部「🎙 正在聆听…」HUD 后**一闪即逝**，输入框弹出、无文字；多次长按后进入安全模式，未留下 `.ips`。
- 与历史 diag 的 `[voice-spawn] pid=…` 后同一秒 `[voice-read] done err=89`、`[voice-child] exit status=15`（SIGTERM）完全一致：客户端在 helper 首个事件后立即走完 `completeOnQueue → cleanupOnQueue → [service cancel]`。

### 根因（代码级，已确证）
`PDVoiceServiceConnection.eventHandler` 在头文件与二进制里**只有一个参数**：
- 普通帧 → `NSDictionary` 事件（`error` 事件的 `NSError` 归一化后放在 `event[@"error"]`）；
- `fail:` → 直接投 `NSError`。

但 `PDCloudVoiceInput` 把它写成两参块 `^(id event, NSError *error)`，再强转成单参指针 `(void (^)(id))` 调用。arm64 下调用方只填 x1，**第二个参数 error 读的是未初始化的 x2**：第一个 `ready` 事件就被判成「有错误」→ `completeOnQueue` → `cleanupOnQueue` → `kill(helper, SIGTERM)`。垃圾 `NSError` 指针随后在 `dictationFailed:` 里取 `.domain/.code`，多次长按即触发安全模式。历史 `[voice] end 忽略：未在录音` 也是 `cancelVoiceInput` 已把 `dictation` 置 nil 的结果。

### 修复（提交 `12d58a4`）
- `PDCloudVoiceInput.m`
  - `onEvent` 改为单参块 `^(id event)`：`NSError` 直接 complete；字典事件先取 `event[@"error"]`，有 `NSError` 再 complete；`type`/`text` 做类型检查。
  - `beginCapture` 的三处失败（`setCategory/setActive`、`AudioQueueNewInput`、`AudioQueueStart`）改为**主动 `completeOnQueue:`**，不再只写 `startError` 让 HUD 永久停在「正在聆听」。
- `PDChatController.m`
  - 新增 `voiceFocusSuppressed`：`startVoiceInput` 期间让 `showComposer` 跳过 `focusFirst(YES)` + 异步 `becomeFirstResponder`，彻底消除「长按弹键盘」竞态；`dictationFailed` 展示错误时同样抑制。
  - 新增诊断：`[voice-hud] show/hide`、`[voice] startWithLanguage`、`[voice] complete err/transcriptLen`、`[voice] failed domain/code`、`[voice] event error/fail domain/code`、`[voice-focus] suppressed`。
  - `dictationFailed:` 对 `PetDFY.VoiceService` 域也展示「语音输入失败，请重试。」（此前 helper/协议错误被静默吞掉）。

### 构建
- CI：run `48285505410` / build `88`，<https://github.com/Chenlin8023/PetDFY-merged/actions/runs/48285505410>；Apple/Xcode 构建、Prefs、layout、dylib/package、selector parity（TOTAL missing 0）、full package、arm64e 验证、artifact 上传全部通过；Release skipped。
- 源码版测试包：`D:/WorkBudy/iOS-Tweaks/_scratch/petdfy-b88/com.ojbkclub.petdfy_0.1.9-merge2+build.88_iphoneos-arm64e.deb`
- SHA-256：`6bca1e8ca1d04d1f2ae08ad8a76c9a7b2d8172afc968669e353358dc2194a698`
- dylib arm64e UUID：`592fbec0-4755-3fe9-a176-4e99ecdb3475`
- 同批 full：`com.chenlin8023.petdfy.full_1.2.1-2+full.88_iphoneos-arm64e.deb`，SHA-256 `2dc8b34bfce09017bf834f00276a9c0e6778a5ea13de3515a7215aacb3293967`（原版二进制 + hooks，不含本轮源码修复）。
- 本地只读核验：包内 dylib 含 `[voice] complete`、`[voice-hud] show`、`[voice] startWithLanguage`、`[voice-focus] suppressed`、`[voice] event error` 字符串。

### 实机验收点
1. 长按应看到 HUD 持续脉冲「🎙 正在聆听… 松手结束」，**键盘不弹**；保持长按期间输入框逐步出现 partial 文字。
2. 松手显示「✍️ 正在转写…」，final 后文字留在输入框，不自动发送。
3. 若失败：输入框会显示「语音输入失败，请重试。」（或麦克风权限提示），并回传 `petdfy-diag.txt` 中的 `[voice-*]` 行与 `/var/mobile/Media/petdfy-voice.err`。重点看 `[voice] event error domain/code`（helper 报错）、`[voice] event fail`（连接层）、`[voice] complete`（是否收到 final）。

## build-89：helper 帧协议修正（type=命令码，JSON 裸参数）（2026-12-09）

### 实机证据（diag(12)，build-88）
- 长按后 HUD 正常出现、键盘不再弹、输入框显示「语音输入失败，请重试」——上一轮 ABI 修复生效。
- 同秒日志：
  - `[voice] event error domain=PetDFY.VoiceService code=101`
  - `[voice-read] done err=89` / `[voice-child] exit ... status=256`（256 = exit code 1，helper 自己退出，不是 SIGTERM）
  - `[voice] complete err=PetDFY.VoiceService/101` → `[voice] failed`
- 结论：helper 启动成功但拒绝了 start 命令 → 报 error 101 后 `exit(1)`。

### 根因（对 `vendor/base/petdfy-voice` 反汇编确证）
`-[PDVoiceWorker command:data:]`（arm64e 0x10018fa04）：
- 帧解析（`_main` 0x100190920）：`[BE32 len][u8 type][payload]`，`type` 直接作为命令码传给 `command:data:`。
- 命令码：1=start、2=PCM、3=finish、4=asset。**帧类型字节就是命令码**。
- start 分支读取 JSON 的**顶层** `model`（≤0x40、转小写）和 `traditional`；任何一项缺失/类型不符 → `failWithError: code=101` → `exit(1)`。
- 旧还原发送 `{"command":1,"payload":{"model":…,"traditional":…}}`，且 type 恒为 1：
  - helper 在顶层找不到 `model` → 101（本次实机）；
  - asset 请求也会因 type 恒 1 走错分支。

### 修复（提交 `e9a48c1`）
- `PDVoiceServiceConnection.m`：`startCommand:payload:` 直接把 payload 序列化为 JSON（无 command/payload 包装）；帧类型字节改为 `(unsigned char)command`；非法 payload 记录 `[voice] startCommand payload 非法`。
- `PDVoiceServiceConnection.m`：`PDVoiceNormalizeErrorEvent` 保留 helper 的 `error` 说明到 `userInfo[@"helper"]`（此前被丢弃）。
- `PDCloudVoiceInput.m`：错误事件日志带 `stage=`/`helper=`。
- `PDChatController.m`：`dictationFailed:` 把 `/var/mobile/Media/petdfy-voice.err` 尾部 512 字节写入 diag（`[voice-stderr]`），下一轮无需再单独取文件。

### 构建
- CI：run `48290824383` / build `89`，<https://github.com/Chenlin8023/PetDFY-merged/actions/runs/48290824383>；Apple/Xcode 构建、Prefs、layout、dylib/package、selector parity（TOTAL missing 0）、full package、arm64e、artifact 全部通过；Release skipped。
- 源码版测试包：`D:/WorkBudy/iOS-Tweaks/_scratch/petdfy-b89/com.ojbkclub.petdfy_0.1.9-merge2+build.89_iphoneos-arm64e.deb`
- SHA-256：`20d35b1b95d79d436529ea5367fcbbb247a5452df3a2371ea1b7c5d94399b6ea`
- dylib arm64e UUID：`e95908fe-5bb1-3e46-b26f-f2e61f337c1d`
- 同批 full：`com.chenlin8023.petdfy.full_1.2.1-2+full.89_iphoneos-arm64e.deb`，SHA-256 `0414604897450888a7904309ea06f2d88b1fb34d86c248bad922daa0ad3a3fe1`（不含本轮源码修复）。

### 实机验收点
1. 长按后应先看到 `[voice-event] type=ready`，随后 `[voice] capture start status=0`、`[voice] 收到首批 PCM`；HUD 持续到松手。
2. 保持长按时输入框逐步出现 partial 文字；松手后 `[voice] complete ... transcriptLen>0` 并把 final 留在输入框。
3. 若 helper 仍在网络/身份阶段失败：`[voice] event error ... code=... helper=<说明>` 与 `[voice-stderr]` 会直接给出原因（例如 voice-identity / wetype 连接）；把这两行回传即可继续。

## build-90：采集初始化对齐原版 + 分段探针（2026-12-09）

### 实机证据（diag(13)，build-89）
- 11:27 的两次尝试仍是 `error code=101`（旧包）；11:29:27 与 11:29:55 的两次出现 `[voice-event] type=ready` → **build-89 的帧协议修复生效，helper 已连上**。
- ready 之后**没有任何** `[voice] capture start` / AudioQueue 日志；约 7 秒后 SpringBoard 以新 pid 重启（bootstrap），连续两次后进入安全模式。
- 结论：`error 101` 已消失，进程死在 `beginCapture` 的 AVAudioSession/AudioQueue 初始化段（不是主线程 UI，也不是 helper）。

### 原版对照（PetDFY.arm64e.dylib `beginCapture` @0x23798）
- 先保存 category/mode/options 到 +0x78/+0x80/+0x88，并在 0x23834 置 +0x44 `_sessionChanged=1`；
- `setCategory` 的 options 是立即数 **0xd**（MixWithOthers|AllowBluetooth|DefaultToSpeaker），`setActive` 传 **w2=1**（NotifyOthersOnDeactivation）；
- `AudioQueueNewInputWithDispatchQueue` 的回调队列用 **+0x10 的独立 `_captureQueue`**，不是事件/IO 队列；
- 3×0xC80 缓冲入队 → `AudioQueueStart` → 置 +0x43 `_captureStarted=1`。

### 修复（提交 `adf35cb`）
- `PDCloudVoiceInput init`：`_workQueue = PDVoiceWorkQueue()`；新建 `_captureQueue`（USER_INTERACTIVE 串行队列）。
- `beginCapture`：options `0x0D`、`setActive:withOptions:1`、保存旧会话并置 `_sessionChanged`；AudioQueue 回调改到 `_captureQueue`，`consumePCM` 直接调用（避免回调与 `beginCapture` 同队列自锁）；`_audioQueue = queue`（旧代码只写未使用的 `_queueRef`，`stopCapture`/dealloc 根本停不掉队列，重复长按会累积音频资源）。
- 新增分段探针：`[voice-cap] enter / session ok / category err= / active err= / newInput status= / alloc[i] status= / start status= / exception`。
- `PDDiag.h`：前缀限流字典加 `@synchronized`（main 每秒写、voice 队列也写，NSMutableDictionary 并发读改写是潜在 SIGSEGV）。

### 构建
- CI：run `48293040983` / build `90`，<https://github.com/Chenlin8023/PetDFY-merged/actions/runs/48293040983>；全部 gate、selector parity（missing 0）、arm64e、artifact 通过；Release skipped。
- 源码版测试包：`D:/WorkBudy/iOS-Tweaks/_scratch/petdfy-b90/com.ojbkclub.petdfy_0.1.9-merge2+build.90_iphoneos-arm64e.deb`
- SHA-256：`1d4bed5b78ba7aebdab8639434843df999e6b3bb3f6d2c538c344e0426fd09f1`
- dylib arm64e UUID：`4eb356b9-98b8-3e8b-bbd0-08b765b557e0`
- 同批 full：`com.chenlin8023.petdfy.full_1.2.1-2+full.90_iphoneos-arm64e.deb`，SHA-256 `a3dfb8853ce712eb55359170d613614f584c86fce074a5c584004e73c3562587`（不含本轮源码修复）。

### 实机验收点
1. 正常路径应依次出现：`[voice-cap] enter` → `session ok` → `category err=nil` → `active err=nil` → `newInput status=0` → `alloc[0..2] status=0` → `start status=0` → `[voice] 收到首批 PCM`。
2. 若仍重启：**最后一条 `[voice-cap]` 行就是断点**（例如停在 `newInput` 说明崩溃在 AudioQueue 创建，停在 `active` 说明在 AVAudioSession 激活）。把该行与下一次 bootstrap 的时间一起回传即可。
3. 如果 `start status=0` 后仍无 PCM：看 `[voice] 收到首批 PCM` 是否出现，以及 `[voice-stderr]` 的 helper 侧输出。

## build-91：beginCapture 改主队列 + 调用点探针（2026-12-09）

### 实机证据（diag(14)，build-90）
- 长按流程：`[voice-event] type=ready` → `[voice-cap] enter` → `session ok` → `category err=nil` → `active err=nil`，随后 SpringBoard 直接重启；**没有** `[voice-cap] newInput`。
- 说明崩溃点在 `AudioQueueNewInputWithDispatchQueue` 调用内部（中间只剩 ASBD 赋值与队列取用）。
- `recordPermission=1735552628` 的十六进制是 `0x67726E74` = ASCII **"grnt"**（granted）→ 麦克风权限不是问题。

### 假设与修复（提交 `a308119`）
- 原版同设备同进程能过这一步，差异只剩调用线程/上下文。原版 ready 分支可能把 `beginCapture` 排到主队列（重建注释“只能在 _workQueue 调用”只是推断）。
- ready 分支改为 `dispatch_async(dispatch_get_main_queue())` 后调用 `beginCapture`，并用 `current:generation` / `_running` / `_captureStarted` 三重校验防迟到。
- 新增 `[voice-cap] callBegin queue=… mainThread=…`，用于确认调用发生时是否在主线程、以及是否真正进入 AudioQueue 调用。

### 构建
- CI：run `48295690731` / build `91`，<https://github.com/Chenlin8023/PetDFY-merged/actions/runs/48295690731>；全部 gate、selector parity（missing 0）、arm64e、artifact 通过；Release skipped。
- 源码版测试包：`D:/WorkBudy/iOS-Tweaks/_scratch/petdfy-b91/com.ojbkclub.petdfy_0.1.9-merge2+build.91_iphoneos-arm64e.deb`
- SHA-256：`6c75134070a9904ca287acbb183f488352aae6f44deef7a7342f89125208abeb`
- dylib arm64e UUID：`05c38ab7-c0bd-3876-947f-a76c1a82e40a`
- 同批 full：`com.chenlin8023.petdfy.full_1.2.1-2+full.91_iphoneos-arm64e.deb`，SHA-256 `88deb787ec293849fefa55a02f2ca462b7040f7f66ea3ed0ce440212e984e071`（不含本轮源码修复）。

### 实机验收点
1. 先看 `[voice-cap] callBegin queue=… mainThread=1` 是否出现。
2. 出现且随后仍是重启 → 崩溃与线程无关，下一步换 `AudioQueueNewInput`（C 回调）或 AVAudioEngine 路径。
3. 出现 `[voice-cap] newInput status=0` → 说明 AudioQueue 创建通过，继续看 `alloc/start/PCM`。
4. 若连 `callBegin` 都没有 → 崩溃在格式/队列准备段，回传最后一行即可。

## build-92：音频回调/生命周期加固（2026-12-09）

### 实机证据（diag(15)，build-91）
- 主队列修复生效：build-91 长按后一路到
  `[voice-cap] newInput status=0` → `alloc[0] status=0` → `start status=0`，随后约 6 秒 SpringBoard 重启。
- **没有** `[voice] 收到首批 PCM`，也没有 `alloc[1..2]` 日志（与 alloc 同前缀被限流）。
- 另有一次 1 秒内松手的尝试：`finishOnQueue` 因 `_captureStarted == NO` 走 code=7(UnexpectedFinal)，输入框弹「语音输入失败」——应按正常取消处理。
- 结论：`AudioQueueNewInput` 必须在主队列调用（已确认）；剩下的是 `AudioQueueStart` 之后的首个回调/生命周期。

### 修复（提交 `918cd8f`）
- AudioQueue 回调改为**强捕获 self**（原版块 +0x20=self），去掉回调线程上的 `objc_loadWeakRetained`。
- 回调入口新增 `[voice-cap] cb bytes=…`；`_captureStarted=YES` 后新增 `[voice-cap] started active=…`。
- 删除 beginCapture 末尾未保存/未取消的本地 watchdog dispatch source（cleanup 只认 `_timer`）。
- **dispatch_data 生命周期**：`dispatch_data_create` 不复制字节、二进制的析构块是空块；`startCommand` 与 `writeFrame:` 之前传入局部 `NSMutableData`，PCM/命令一旦真正写出就可能读到已释放内存。现在复制一份不可变 NSData 并在析构块里持有它，直到 dispatch_data 释放。
- 未开始采集就松手：`finishOnQueue` 改为 `completeOnQueue:nil`（安静取消，不再弹失败提示）。

### 构建
- CI：run `48297662452` / build `92`，<https://github.com/Chenlin8023/PetDFY-merged/actions/runs/48297662452>；全部 gate、selector parity（missing 0）、arm64e、artifact 通过；Release skipped。
- 源码版测试包：`D:/WorkBudy/iOS-Tweaks/_scratch/petdfy-b92/com.ojbkclub.petdfy_0.1.9-merge2+build.92_iphoneos-arm64e.deb`
- SHA-256：`3bf471c225f46caa64b92197165f3e81638ea68deff49cbf1b1214905d075b00`
- dylib arm64e UUID：`88b4ab5e-0e50-3556-8627-6e6165e43142`
- 同批 full：`com.chenlin8023.petdfy.full_1.2.1-2+full.92_iphoneos-arm64e.deb`，SHA-256 `44b8cde5bea7e671ecfd3613ac1e29a96649218b073f31f8f29c02c4dc9b95a7`（不含本轮源码修复）。

### 实机验收点
1. 依次看 `[voice-cap] started active=1` 与 `[voice-cap] cb bytes=3200`（回调入口）。
2. 出现 `[voice] 收到首批 PCM` → 录音真正开始，接下来看 helper 的 partial/final。
3. 若 `started` 之后、`cb` 之前重启 → 音频 HAL/系统层问题，下一步不走 AudioQueue（评估 AVAudioEngine/独立录音 helper）。
4. 若 `cb` 出现但 PCM 日志没有 → 崩在回调体（NSData/consumePCM），按最后一行继续收窄。
5. 短按（1 秒内松手）应安静结束，不再弹「语音输入失败」。

## build-93：非主队列回调保证 + 崩溃 backtrace 落盘（2026-12-09）

### 实机证据（diag(16)，build-92）
- 长按仍走到 `newInput status=0 → alloc[0] status=0 → start status=0`，随后约 7 秒 SpringBoard 重启；无 `[voice-cap] cb`。
- **探针被限流吞掉**：`[voice-cap] started` 与 `start status` 前 14 字符相同；`callBegin` 与 `category` 相同。所以无法判断 beginCapture 是否返回、回调队列是什么。
- 短按（1 秒内松手）已按预期安静结束：`[voice] 未开始采集即收尾，按取消处理` + `complete err=nil`，不再弹「语音输入失败」（build-92 的 UX 修复确认有效）。

### 修复（提交 `b5304b3`）
- 所有新探针改用不冲突前缀 `[voice-q] call / started / beginReturn / cb bytes`。
- **AudioQueue 回调队列绝不再回退主队列**：`_captureQueue` 为空则当场创建；`beginCapture` 现在在主队列执行，若回调队列也是 main，AudioQueue 内部一旦 `dispatch_sync` 回 main 就会自锁。
- 新增调试期崩溃落盘：`SIGSEGV/SIGBUS/SIGABRT/SIGILL/SIGFPE/SIGTRAP` + `NSSetUncaughtExceptionHandler`，把信号/返回地址/异常调用栈追加到 `/var/mobile/Media/petdfy-voice-crash.txt`，然后恢复默认处理并 re-raise（不改变系统崩溃行为）。

### 构建
- CI：run `48299190486` / build `93`，<https://github.com/Chenlin8023/PetDFY-merged/actions/runs/48299190486>；全部 gate、selector parity（missing 0）、arm64e、artifact 通过；Release skipped。
- 源码版测试包：`D:/WorkBudy/iOS-Tweaks/_scratch/PetDFY/current/PetDFY-source-latest.deb`（原名 `com.ojbkclub.petdfy_0.1.9-merge2+build.93_iphoneos-arm64e.deb`；产物已统一收进 `_scratch/PetDFY/`，旧 build 在 `archive/`，索引见该目录 README）
- SHA-256：`18d71994a28b51aa529826708da5a0a60f05303c94f82cf51089fae58d8fb121`
- dylib arm64e UUID：`41cc2cf0-e794-39ea-896d-796066eb521c`
- 同批 full：`com.chenlin8023.petdfy.full_1.2.1-2+full.93_iphoneos-arm64e.deb`，SHA-256 `571fdb733b449f68ea9826734f10f538029e15c4bc95e59d4fe37a153a627114`（不含本轮源码修复）。

### 实机验收点
1. 长按一次，diag 里看 `[voice-q] call q=… main=1`、`[voice-q] started`、`[voice-q] beginReturn`、`[voice-q] cb bytes=…` 四行分别停在哪。
2. 若又进安全模式：用 Filza 取 **`/var/mobile/Media/petdfy-voice-crash.txt`**，里面有信号编号和崩溃线程的返回地址；配合 `[voice-q]` 最后一行即可定位到具体库/线程。
3. 若 `cb bytes` 出现：说明音频回调已跑，下一轮看 `[voice] 收到首批 PCM` 与 helper 的 partial。
4. 短按应保持安静结束。

> **产物目录已统一（2026-12-09）**：`D:/WorkBudy/iOS-Tweaks/_scratch/PetDFY/`。
> `current/` = 最新待验证包（`PetDFY-source-latest.deb`），`archive/` = build 88–92 与 legacy（76–87），
> `README.md` 内有每版 SHA/run/说明。旧的 `_scratch/petdfy-b8x/` 路径已不存在，别按旧路径找。

## build-94：通知 selector 修正（真正的崩溃根因）（2026-12-09）

### 实机证据（diag(17) + `/var/mobile/Media/petdfy-voice-crash.txt`，build-93）
- 长按日志：`[voice-q] call q=… main=1` → `newInput=0` → `alloc[0]=0` → `start=0` → `started` → `beginReturn`，全部走完，随后 SpringBoard 重启。
- 崩溃文件（build-93 的调试信号处理器成功落盘）：
  ```
  NSInvalidArgumentException: -[PDCloudVoiceInput handleRouteChange:]: unrecognized selector sent to instance
  ... _CFXNotificationPost ... AudioSession ... _dispatch_main_queue_callback_4CF ...
  === signal sig=6 (SIGABRT) ===
  ```
- **根因**：`PDCloudVoiceInput init` 注册通知时写的是
  `handleInterruption:` / `handleRouteChange:` / `handleMediaServicesReset:`，
  但类里实现的是 `interrupted:` / `routeChanged:` / `mediaReset:`。
  一开录音，AudioSession 就在主队列发路由变化通知，通知中心向对象发送不存在的方法 → 未捕获异常 → SIGABRT。
  这也解释了为什么之前每次都在 `AudioQueueStart` 之后（且 beginCapture 已正常返回）才重启——不是音频 HAL 问题。

### 修复（提交 `82e463d`）
- `PDCloudVoiceInput.m` 三处 `addObserver:` 改为注册真实实现的方法：
  `interrupted:` / `routeChanged:` / `mediaReset:`。
- 其余 build-93 的探针与崩溃落盘保留，便于后续验证。

### 构建
- CI：run `48301123541` / build `94`，<https://github.com/Chenlin8023/PetDFY-merged/actions/runs/48301123541>；全部 gate、selector parity（missing 0）、arm64e、artifact 通过；Release skipped。
- 源码版测试包：`D:/WorkBudy/iOS-Tweaks/_scratch/PetDFY/current/PetDFY-source-latest.deb`
  （原名 `com.ojbkclub.petdfy_0.1.9-merge2+build.94_iphoneos-arm64e.deb`）
- SHA-256：`8d42399fedc22ef2b4a2433161bdae65eb0eafb21da41e9f66b08fef65b2d7c6`
- dylib arm64e UUID：`91449def-244e-30cf-91a7-ea9d5b943311`
- 同批 full：`com.chenlin8023.petdfy.full_1.2.1-2+full.94_iphoneos-arm64e.deb`，SHA-256 `ed417edc78c4d6bb25a57fcf7d2afb51808292a64a149b803c4eedf2141fe994`（不含本轮源码修复）。
- 只读核验：包内 dylib 已无 `handleRouteChange` / `handleInterruption` 字符串，`routeChanged:` / `interrupted:` 各 1 处。

### 实机验收点
1. 长按应能完整走完 `[voice-q] call → started → beginReturn → cb bytes`，**不再重启**。
2. 接着看 `[voice] 收到首批 PCM`；保持长按时输入框应逐步出现 partial 文字。
3. 松手后 `[voice] complete ... transcriptLen>0` 把 final 回填输入框。
4. 短按（1 秒内松手）应安静结束。
5. 若还有异常：`/var/mobile/Media/petdfy-voice-crash.txt` 会继续记录新的线程/异常。

## build-97：提前采集 + 积压补发 + 逐字越界修复（2026-12-09）

### 实机证据（diag(18) + 崩溃文件，build-94）
- **语音链路首次整体跑通**：`[voice-q] call → started → beginReturn → cb bytes=3200 → [voice] 收到首批 PCM`，随后 `[voice-event] type=partial`、`[voice] complete … transcriptLen=5`，final 回填输入框。通知 selector 的崩溃根因已确认修复。
- 遗留问题 1：识别从长按后约 2 秒才开始，开头语音丢失。原因：`beginCapture` 只由 helper 的 `ready` 触发，而 ready 要等 WeType WebSocket 握手。
- 遗留问题 2：多次语音后进安全模式。崩溃文件新增：
  ```
  NSInvalidArgumentException: The index N is invalid
  Foundation … __NSFireTimer → PetDFY.dylib（PDVoiceTextReveal 附近）
  ```
  根因：ASR partial 会修订/缩短文本，`PDVoiceTextReveal` 的 `_displayedText` 可能比新 `_targetText` 长；逐字定时器用 `rangeOfComposedCharacterSequenceAtIndex:_displayedText.length` 取边界 → 越界抛异常（主线程，→ safe mode）。

### 修复（提交 `3956c1c` + `e8b968b`）
- **提前采集**：`startWithLanguage` 发出 start 命令后立刻在主队列 `beginCapture`，不再等 ready。
- **积压补发**：`consumePCM` 在 `!_service.ready` 时把 PCM 存入 `_pendingPCM`（上限 512KB）；ready 事件到达后按 **3200B 分片**补发（helper 单帧上限 6400B）。
- **顺序保证**：所有 PCM 的补发/直发统一 dispatch 到 `_workQueue`，与 ready 事件同队列串行，保证积压先于实时音频、不会乱序。
- **未就绪收尾**：`finishOnQueue` 在 `_captureStarted==NO || !_service.ready` 时按取消处理（不往未就绪连接发 finish、不弹失败提示）。
- **逐字越界修复**：`PDVoiceTextReveal` 的 `advanceAtTime:` 把 index/correction 夹到 `_targetText.length`；`updateText:` 的 `substringToIndex:end` 也做上限夹取。
- `cleanupOnQueue` 清空 `_pendingPCM`。

### 构建
- 中间编号：build 95 主动取消、build 96 为重复 dispatch 取消，无交付产物；最终 build 97。
- CI：run `48317378978` / build `97`，<https://github.com/Chenlin8023/PetDFY-merged/actions/runs/48317378978>；全部 gate、selector parity（missing 0）、arm64e、artifact 通过；Release skipped。
- 源码版测试包：`D:/WorkBudy/iOS-Tweaks/_scratch/PetDFY/current/PetDFY-source-latest.deb`
  （原名 `com.ojbkclub.petdfy_0.1.9-merge2+build.97_iphoneos-arm64e.deb`）
- SHA-256：`d924b1b391021f07290d8642bff273c005817e3f11f5d9b803f0b8a9cad098d6`
- dylib arm64e UUID：`11673dcb-35b0-35b3-80f8-01e7f2d56349`
- 同批 full：`com.chenlin8023.petdfy.full_1.2.1-2+full.97_iphoneos-arm64e.deb`，SHA-256 `503eec6c4482e04165fc54316b9101d9cdc66a0ba77bb1b2c351bc847e507f04`（不含本轮源码修复）。

### 实机验收点
1. 长按后**立刻**说话，开头 1–2 秒的字也应进入识别结果（日志出现 `[voice] ready 补发积压 PCM bytes=…`）。
2. 连续多次长按/说话，不再进安全模式；`petdfy-voice-crash.txt` 不应新增 `The index N is invalid`。
3. 松手后 `[voice] complete … transcriptLen>0`，final 回填输入框。
4. 若仍有异常，回传 `[voice-q]` 最后几行 + 崩溃文件新增段。

## build-98：录音按钮 + 键盘避让 + 截图链路（2026-12-09）

### 本轮需求
1. 长按语音改为输入框底部 🎙 按钮，点击开始/结束；
2. 双击桌宠开输入框时：输入框贴键盘上沿、桌宠抬到键盘上方，不再出现“输入框在屏幕顶部 / 收键盘才回宠物头顶”；
3. 设备操控截图开启后仍截不到图，模型回复 `NSCFConstantString`；
4. 询问语音最大时长。

### 实现（提交 `6af155c`）
- **🎙 按钮**：`PDChatController` 输入框底部、相机旁边新增 `micButton`；布局扣除相机+麦克风宽度，composer 起点右移。`micPressed:` 录音中再点=结束。`startVoiceInput` 检测输入框已打开时**跳过 showComposer**，保留已输入草稿（showComposer 会清空文本）。
- **键盘布局**：`keyboardChanged:` 不再信任转换后的 origin.y，只取键盘高度并从视图高度反推上沿；`layoutBubbles`/`repositionBubbles` 用 `viewH - keyboardHeight` 作为键盘顶，且要求高于 safeTop+40 才生效，修掉输入框跳到屏幕顶部。
- **桌宠避让**：`PDKeyboardMonitor` 的私有 arbiter hook 在还原版里是空实现，状态永远不会变；改为在 `PDOverlayController` 订阅 `UIKeyboardWillShow/WillChangeFrame/WillHide`，解析键盘高度灌入 monitor，`changeHandler` 立即 `layoutPet`；`layoutPet` 在键盘可见时把桌宠整体夹到 `keyboardTop - extra - petHeight`（拖拽过的位置也临时上移，收键盘后回原位）。
- **截图链路**：`PDNative_ScreenManager` 的 payload `data` 是 **base64 NSString**，旧 `executeScreenshot` 要求 NSData 且丢弃了 content → 每次「截屏失败」。现在兼容 NSData/NSString，返回 structuredContent（mime/width/height/source），并通过私有键 `_screenshot` 把 base64 交给 `PDChatService.recordTool:`；后者转成 NSData 存进工具消息 `images`、从 tool content JSON 中移除大 payload；`PDAIMessagesFromHistory` 收集工具图片，作为一条用户图片消息附在下一轮请求里，模型才真正看得到截图。

### 语音最大时长（回答）
- 当前源码版**没有硬性上限**：`kPDVoiceMaxDuration`（原版 120 秒）只在 tick 里生效，而连续录音模式下 tick 路径被绕过，且重建版没有真正创建 tick 定时器；实际只受用户松手、helper/WeType 服务端超时与内存限制。
- 设置里的「连续录音」对应偏好 `AIVoiceContinuous`（默认开）。若要加“最长 N 秒自动结束”，需要显式加定时器/上限，可下一轮按需实现。

### 构建
- CI：run `48339921358` / build `98`，<https://github.com/Chenlin8023/PetDFY-merged/actions/runs/48339921358>；全部 gate、selector parity（missing 0）、arm64e、artifact 通过；Release skipped。
- 源码版测试包：`D:/WorkBudy/iOS-Tweaks/_scratch/PetDFY/current/PetDFY-source-latest.deb`
  （原名 `com.ojbkclub.petdfy_0.1.9-merge2+build.98_iphoneos-arm64e.deb`）
- SHA-256：`fbdc6ddb919115c6c8f9f083274b93e10e821f5253e8b313c02fc10b201d086a`
- dylib arm64e UUID：`160781d5-f7f3-3629-88f2-c02b721230b4`
- 同批 full：`com.chenlin8023.petdfy.full_1.2.1-2+full.98_iphoneos-arm64e.deb`，SHA-256 `5d16b4494074df96a8a7ac441716dc4f271c4a72b949752e43782b545b8173b4`（不含本轮源码修复）。

### 实机验收点
1. 输入框底部 🎙 可点：点后出现“正在聆听”，说话出字；录音中再点结束并回填，不清空原有草稿。
2. 双击开输入框：输入框贴在键盘上沿，桌宠抬到键盘上方；收键盘后两者回原位。
3. 设备操控截图：宠物截图后能描述画面内容，工具回执不再出现 `NSCFConstantString`/截屏失败。
4. 连续多次语音仍稳定（build-97 的逐字越界修复）。

## build-102：设备工具接线与录音上限（2026-12-09，CI 与产物核验通过、待实机）

### 实机反馈与证据
- 用户确认 build-98 输入框修复成功、多次语音稳定；设备操控所有开关开启后仍出现 `NSCFConstantString`，截图未识别。素材包延后到设备工具验证后。
- diag(20) 15:54:31–32 HTTP 200 后有 screenshot 调用与 `[tool-json] normalized ... issueType=__NSCFConstantString`；该行仅是 JSON 安全化诊断，不能证明 UI/模型回复的来源。15:55:26–27 又进入工具轮次；日志只到 15:55:55，没有正文级最终回执证据。

### 修改
- `814aa04`：初始化 `PDDeviceTools.executor` 与准备标记；统一 completion 为 `(BOOL, NSDictionary *)` 并保留失败字典；MCP `_screenshot` 保留到 `recordTool`；增加工具完成/截图解码字节数诊断。
- `d926e00`：修正实现中遗漏的 completion 声明与动态滑条的 cell 类型；`describe_screen` 在专用 handler 缺失时回退到已注册的 toolHandler；`PDDeviceAXScope` 不再把 NSString 强转 NSError；带图片 tool 消息保留文本回执，避免下一轮孤儿修复替换它。
- 录音点击开始/再次点击结束沿用 build-98；运行时移除 continuous 短路，旧 `AIVoiceContinuous=YES` 无效。设置页以 `AIVoiceMaxDuration` 整数滑条代替连续录音开关，10–120 秒、默认 120 秒；每轮开始读取并夹限，在 `_workQueue` 启动 100ms timer，清理时取消；静音 3 秒与收尾超时检查恢复执行。

### 构建与待办
- 本地 `check_contracts.py`、`check_layers.py`、`check_structure.py`、`git diff --check` 均通过。
- build-99 / run `48350128785` 失败：completion 实现仍是单参数、滑条 cell 误传 NSString。Preferences 步骤虽显示成功，日志中有编译错误并使用回退包，不能算源码设置包通过；上述问题已在下一提交补正。
- build-100 / run `48352807441` Apple/Xcode CI 全部通过，HEAD `d926e003e7d66af304bf75db13cd778c936bcb66`：<https://github.com/Chenlin8023/PetDFY-merged/actions/runs/48352807441>。未交付：复核另发现 describe_screen 图片重复写入文本及 PCM RMS 未归一化。
- `a70b74b6c7408599a04e45e0dc25e9a0660450ca`：独立 screenshot 和 describe_screen 的 structuredContent.screenshot 均归一化到 `_screenshot`；从结构化与原 JSON 文本中移除重复图片数据；PCM int16 按 `1/32768` 归一化后计算 RMS，使新启用的 3 秒静音判断使用正确量纲。
- build-101 / run `48354659509` 停在 Install ldid，源码尚未编译，已取消。相同提交重试 build-102 / run `48357979903`：<https://github.com/Chenlin8023/PetDFY-merged/actions/runs/48357979903>，全部检查通过，Release skipped。
- 设置面板日志确认 `built: build/prefs/PetDFYPrefs (522112 bytes)`，layout 使用源码产物；selector parity `TOTAL missing: 0`。本地核验源码包 `com.ojbkclub.petdfy` / `0.1.9-merge2+build.102` / `iphoneos-arm64e`，主体及设置包执行位均 0755、subtype 均 `0x80000002`；CFString isa 主体 auth=2466/plain=0、设置包 auth=692/plain=0。
- 当前源码测试包：`D:/WorkBudy/iOS-Tweaks/_scratch/PetDFY/current/PetDFY-source-latest.deb`；原始包与日志在 `current/build-102/`，build-98 原始包已移到 `archive/build-98/`。
- 源码包 SHA-256：`7723ee909e962bfb944974400d8271dce46c77f04082d3815c370fd408f6d297`；主体 UUID `9d97ae97-f472-369e-aa5b-fd7d70ed64b7`；设置包 UUID `93d3789e-f79b-328b-822c-69eb6e6a1375`。运行时计时/截图标记与设置页新滑条标记均存在。
- 同批 full 包 SHA-256：`8eb3832e532ba7dd6afad19b032d39b9aeba3b4a41bd935d44d020ade84e2a54`，不含本轮源码修复，不用于本次验证。
- 实机待验：截图描述、屏幕信息/读屏、一个受控设备动作；工具调用均有可读回执。录音测试短时滑条上限、再次点击结束、静音收尾、多轮稳定。素材导入器未改；不合并 main、不建 Release/tag、不更新源站。

## build-103：点按/列表/截图一次性（2026-12-09，CI 与产物核验通过、待实机）

### 实机反馈（diag，build-102）
- 录音 3 秒无声收尾正常；截图首次识别正常。三个新问题：
  1. 多次复述截图、重新截图未执行，一直读第一张旧截图识别；
  2. 打开应用失败：点图标坐标准，但变成长按 → 图标进入选中/抖动态；
  3. `[device-tool] exception tool=list_apps name=NSInvalidArgumentException`。

### 修改（提交 `4127215`）
- `PDNative_IOSMCPHIDManager.m`：`tapAtPoint:`/`doubleTapAtPoint:` 删掉 `_hidQueue` 之外的同步重复触摸块，每次点按只发一次 down→up（此前同点重复触发，SpringBoard 判成按住 → 图标选中）。
- `PDDeviceNativeExecutor.m`：`executeListApps` 改为 `listInstalledApps:@{@"include_system":@(!userOnly)}`（原传 NSNumber，方法要 NSDictionary 读 `include_system` → NSInvalidArgumentException）。
- `PDChatService.m`：新增 `PDStripToolImages`，`persistHistory` 不再把工具图片 base64 落盘；`requestRound` 构造完请求体后从 `_mutableHistory` 剥掉 tool 消息的 `images`，截图只进紧接着的一轮。
- `PDDeviceTools.m`：异常诊断补 `reason`。

### 构建
- 本地 `check_contracts.py` / `check_layers.py` / `check_structure.py` / `git diff --check` 全通过。
- build-103 / run `48372179961`，HEAD `4127215254f21b11f406a9f43f6269d8b8ca22ee`：<https://github.com/Chenlin8023/PetDFY-merged/actions/runs/48372179961>，全部检查通过，Release skipped。
- 设置面板 `built: build/prefs/PetDFYPrefs (522112 bytes)` 源码构建；selector parity `TOTAL missing: 0`。
- 当前源码测试包：`D:/WorkBudy/iOS-Tweaks/_scratch/PetDFY/current/PetDFY-source-latest.deb`；原始包与日志在 `current/build-103/`，build-102 已移到 `archive/build-102/`。
- 源码包 SHA-256：`1e25d22355c1abc14fc3934262314d33666e3a336e69b29cdab1b99cb0d4b53f`；主体 UUID `b7369bc8-3bf0-3414-a5c4-cb77dd9b7332`（arm64e/0755，CFString isa auth=2463/plain=0）；设置包 UUID `25330ae8-aa89-3582-a51e-25145696b657`（auth=692/plain=0）。标记 `include_system`/`screenshot_attached`/`continuous=off` 均存在。
- 同批 full 包 SHA-256：`505f9c01630f157f05e0137584581d21d0dd70b3f066f70656ab21ee5b854123`，不含本轮源码修复，不用于验证。

### 实机待验（本轮收工，改天验证）
1. 设备操控：点图标应为单击并打开应用，不再变长按/图标选中；`list_apps` 不再抛异常、能拿到 bundle_id 走 launch_app。
2. 截图：第一次识别正常；再次让宠物截图应重新截取，不再复述第一张旧图。
3. 回归：录音点击启停、3 秒静音收尾、10–120 秒滑条上限、多次语音稳定；输入框与键盘避让不回归。
4. 素材导入器未改；不合并 main、不建 Release/tag、不更新源站。

## build-103 实机事件：安全模式 + 内核 panic（2026-12-10，本轮收工）

### 用户报告
安装 build-103 后测试截图：出现严重错误 → 进安全模式 → 退出后桌面只剩背景、无应用图标与状态栏、控制中心打不开设置 → 强制重启恢复。附三份崩溃文件 + 运行日志 `petdfy-diag(1).txt`。

### 诊断结论（诚实口径）
- 三份崩溃文件里 `petdfy`/`mobilesubstrate`/`ellekit`/`substitute`/`substrate` 出现次数**全为 0**。
- `panic-full-…025117.ips`（bug_type 210）：**内核态 use-after-free**，`kernel_task`(pid 0) 在「threads」区释放后重放，背板全为内核地址，无任何用户态/PetDFY 帧。进程表里 kernel_task 含 `IOHIDResourceDeviceUserClient` 线程（HID 用户态客户端的内核侧线程，任何 HID 用户客户端在用时都会存在，不能据此归因）。
- `ExcUserFault_Spotlight-…025001.ips`（bug_type 308）：Spotlight 进程 libxpc `EXC_GUARD`(namespc 7 / reason 9) 故障，与 PetDFY 无关。
- `ResetCounter-…025134.ips`（bug_type 115）：仅重启计数标记，非崩溃。
- 运行日志 `diag(1)`：**截图实际成功**（`screenshot ok=1` + `handoff bytes=141029`），PetDFY 无异常；但 18:49:26–18:50:46 反复 bootstrap（pid 27811→27880→27907→27941→27981），即反复 respring；随后 18:50:01 Spotlight 故障、18:51:17 内核 panic、18:51:34 重启。

### 判定
- build-103 三处改动均为高层 ObjC（字典参数 / 删重复触摸 / 剥离历史图片），**不能直接造成内核 threads 区 use-after-free**；内核 panic 更符合 RootHide 半越狱（内核 exploit）+ iOS 17.2.1 已知内核不稳。
- 但**不能 100% 排除间接诱因**：respring 循环紧跟截图测试开始；且**无 SpringBoard 崩溃 .ips**（用户确认 `SpringBoard-2026-12-10-*.ips` 未生成），无法一锤定音确认 PetDFY 是否曾打崩 SpringBoard 并触发连锁。

### 待办（留给后续会话）
1. 若后续拿到 SpringBoard 崩溃 .ips，按镜像 UUID 对上号再判定；否则维持「内核 panic 归因于越狱环境/内核层」结论。
2. 建议在 RootHide 设备上**不要频繁压测 HID 注入类设备工具**（tap/swipe/长按/双击/拖拽/input_text 等）。
3. 可选加固：给设备操控加「只读 / 注入」分级总开关——默认只开只读类（截图/读屏/get_ui_elements/list_apps/get_frontmost_app 等），HID 注入类默认关。**未实施**，需用户确认再做。
4. 素材导入器仍未修（`extract failed (123 files, err=structure)` 持续出现，本轮未触碰）。

## 新会话接手顺序

```text
1. 读取本文件
2. 读取 docs/HANDOFF.md 和根目录 AGENTS.md
3. cd D:/WorkBudy/iOS-Tweaks/PetDFY-merged
4. git status --short --branch && git log -3 --oneline --decorate
5. 先处理“下一步”，不要重复修改已完成的 IME、维护回调、请求/回执 JSON 保护和 tool_calls 历史修复
```

CI 测试分支推送/dispatch 与下载 artifact 属于已授权操作；合并产品分支、正式 Release/tag、发包和源站更新仍需先确认。
