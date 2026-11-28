# 版本回退（Rollback）

## 自动锚点

每次 `build-deb` 成功后，CI 会：

1. 打 tag `build-<运行号>`，例如 `build-462`；
2. 建同名 GitHub Release，附件就是那一次的 `.deb`；
3. Release 正文写明提交哈希与安装包。

所以历史上每一个能编译成功的版本都能找回，不需要本地留包。

## 设备回退（装回旧版）

- 打开 GitHub → Releases → 选要回退的那一版 → 下载 `.deb`；
- Sileo 安装。若 Sileo 拦截降级，先删旧包再装，或使用下面的「回退重编」。

## 源码回退

```bash
git fetch --tags
git checkout build-461          # 回到某次构建对应的源码
```

## 回退重编（版本号继续往上走，便于覆盖安装）

Actions → **rollback-build** → Run workflow：

- `source_tag`：`build-461`（想回到的源码版本）
- `note`：回退原因

它会用那份源码重新编译，并把版本号写成 `0.1.9-merge2+build.<新运行号>.rb`，
比当前版本高，Sileo 直接当升级装，不会触发降级拦截。

## 约定

- 不要在 `main` 上做 `git reset --hard` 回退历史；用 tag 检出 + 回退重编。
- 回退构建同样要过 `tools/check_contracts.py` 三道闸。
