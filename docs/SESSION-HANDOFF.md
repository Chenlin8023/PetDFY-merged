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
- 当前提交：`3072b8ad1d53ddf9398d797c6eaef444b290d413`（工具回执 JSON 防护）
- 前一提交：`5d6f16122a0ed4f1214031f805bb69e7be8679cd`（build-77 请求体 JSON 防护）
- 提交说明：`fix(chat): guard tool receipt JSON encoding`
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

### 实机验证与后续

- build-78 尚未实机安装/验证；CI 成功只证明 Apple 工具链编译、打包和既有静态门禁通过。
- 设备上先移除旧版，再安装上面的 build-78 **源码版**，重现触发同类工具调用的互动；预期异常回执被转成有效 tool error，SpringBoard 不因 JSON writer 异常退出。查看 `[tool-json]` 诊断，确认只出现工具名/类型/异常域码，不含正文或密钥。
- 回归普通工具调用及截图/媒体交接。素材导入器在本轮未改；当前 IPS 的崩溃先于重启后的 `err=structure` 日志。要判断 ZIP 缺项，另提供 ZIP 或本机中央目录清单/有限相对路径样本。
- 崩溃 IPS 中的 PetDFY UUID 与 build-77 匹配，但 `+0x8a248/+0x8a09c` 的函数级映射仍标未确认；若后续有与报告 UUID 配对的符号/反汇编证据，再补映射。新报告应保存镜像 UUID、调用栈和包 SHA。
- 不合并 `main`、不创建正式 Release/tag、不更新源站。实机通过后由用户另行决定后续。

## 下一步

1. 先在设备安装 build-78 源码版 deb，避免与旧同包注入叠加。
2. 重现触发工具调用的文本交互，检查 SpringBoard 是否稳定及 `[tool-json]` 脱敏日志。
3. 回归普通工具和截图/媒体结果；记录设备/iOS、安装包 SHA、日志与新 `.ips`。
4. 如需单独解决素材包结构，提供 ZIP 或有限路径清单；不放宽 `assetRootIsComplete:` 的要求。

## 新会话接手顺序

```text
1. 读取本文件
2. 读取 docs/HANDOFF.md 和根目录 AGENTS.md
3. cd D:/WorkBudy/iOS-Tweaks/PetDFY-merged
4. git status --short --branch && git log -3 --oneline --decorate
5. 先处理“下一步”，不要重复修改已完成的 IME、维护回调和请求 JSON 边界保护
```

CI 测试分支推送/dispatch 与下载 artifact 属于已授权操作；合并产品分支、正式 Release/tag、发包和源站更新仍需先确认。
