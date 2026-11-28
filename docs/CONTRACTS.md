# 静态契约闸（Contract Gates）

这套源码是「二进制逐函数重建」，不是官方源码。历史上最容易反复出现的三类错，
现在由 `tools/check_contracts.py` 在 CI 编译前拦下：

| 规则 | 抓什么 | 曾经的现场 |
|---|---|---|
| A | `@[...]` 字面量里出现 `self.xxx` | 聊天控制器视图未加载 → `inputBubble` 为 nil → 未捕获异常 → SpringBoard abort（注销） |
| B | 对声明为 `NSDictionary`（非 Mutable）的属性/ivar 做下标写入 | draw 每帧 `__NSDictionaryI setObject:...` → 画面冻结 |
| C | `@"常量" stringByAppendingString:@"_后缀"` | 眼睛精灵名 `ball_ball` / `iris_iris`，丢了 `<side>` → 永远没有眼睛 |

## 用法

```bash
python3 tools/check_contracts.py        # 本地；退出码 0 才放行
```

## 存量豁免

只允许登记**已存在**的违规，格式为 `相对路径<TAB>规则`：

```text
src/Sources/SomeLegacy.m	A
```

新增代码不允许再登记，必须改代码。

## 资源命名（下一步）

规则 C 只能抓「常量拼常量」。下一版会加了一条更强的：
把 `originals/model.json` 的 `feat.sprites` 名字表放进 `tools/asset-sprites.json`，
CI 校验代码里拼出来的精灵名都在这张表里，缺一个就 fail。
