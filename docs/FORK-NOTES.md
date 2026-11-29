# Fork 说明 · Chenlin8023/PetDFY-merged

> 本文件只做溯源记录，不参与构建（`paths-ignore` 覆盖 `**.md` 与 `docs/**`）。

## 来源

- **上游**：[hf805864818/PetDFY-merged](https://github.com/hf805864818/PetDFY-merged)（大肥鱼 PetDFY 合并版源码：build.077 可编辑基线 + RootHide 素材导入链 + PetDFYPrefs/petdfy-voice 源码还原）
- **Fork 日期**：2026-11-29
- **原插件**：`com.ojbkclub.petdfy`「大肥鱼〇V〇」（原作者 dafeiyuOVO，闭源，GitHub 无仓库）

## 本地分析结论（对照实测 deb `com.rein.petdfyvoice` 1.2.1-3）

- 核心 `PetDFY.dylib`（sha256 `d87edd09…27e2f8a42`）与本仓库 `vendor/base/PetDFY_1.2.1_RootHide.deb` 内逐字节一致，且与原版 v1.2 的公开逆向记录同哈希——各分发版本均为 repack/加料，dylib 未重编译。
- Rein 版唯一新增 = `VoiceEnhance.dylib`：hook `[PDCloudVoiceInput tick]`，`isFinishing==NO` 时吞 tick 冻结 VAD 静音超时（语音持续录音补丁）；零网络/文件副作用。本仓库不含此件，重写方案见上游 MERGE_REPORT 与本地逆向报告。

## 维护约定

- 铁律与构建流程沿用上游 `MEMORY/00-项目约定.md` 与 `MERGE_REPORT.md`。
- CI：push 到 `main` 且代码变更即构建（macOS + Xcode 真机工具链，产物含 arm64e 断言），Release tag `build-N` 作回退锚点。
