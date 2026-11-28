#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""静态契约闸：抓「二进制重建」最常犯的三类错。"""

import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "src")
violations = []


def rel(p):
    return os.path.relpath(p, ROOT)


def sources(exts=(".m",)):
    for dp, _, fs in os.walk(SRC):
        for f in fs:
            if f.endswith(exts):
                yield os.path.join(dp, f)


def rule_a():
    """数组字面量里出现 self.xxx —— 初始化阶段可能是 nil。"""
    arr = re.compile(r"@\[[^\]]*\]")
    for path in sources((".m",)):
        for lineno, line in enumerate(open(path, encoding="utf-8", errors="replace"), 1):
            code = line.split("//", 1)[0]
            for m in arr.finditer(code):
                body = m.group(0)
                if "self." in body:
                    violations.append((rel(path), lineno, "A", body.strip()[:80]))


def rule_b():
    """对声明为 NSDictionary（非 Mutable）的属性/ivar 做下标写入。"""
    immutable = {}
    for hdr in sources((".h",)):
        text = open(hdr, encoding="utf-8", errors="replace").read()
        for name in re.findall(r"NSDictionary\s*\*\s*_?([A-Za-z_]\w*)\s*;", text):
            immutable.setdefault(name.lstrip("_"), rel(hdr))
        for name in re.findall(r"@property[^\n]*NSDictionary\s*\*\s*([A-Za-z_]\w*)\s*;", text):
            immutable.setdefault(name.lstrip("_"), rel(hdr))
    if not immutable:
        return
    for path in sources((".m",)):
        for lineno, line in enumerate(open(path, encoding="utf-8", errors="replace"), 1):
            code = line.split("//", 1)[0]
            for name in immutable:
                pat = re.compile(r"(?:self\.%s|\b_%s)\s*\[[^\]]+\]\s*=[^=]" % (re.escape(name), re.escape(name)))
                if pat.search(code):
                    violations.append((rel(path), lineno, "B", "%s[...] = (immutable in %s)" % (name, immutable[name])))


def rule_c():
    """常量 + 常量拼资源名（丢了 side 变量）。"""
    pat = re.compile(r'@"([A-Za-z_]\w*)"\s*stringByAppendingString:\s*@"(_[A-Za-z_]\w*)"')
    for path in sources((".m",)):
        for lineno, line in enumerate(open(path, encoding="utf-8", errors="replace"), 1):
            if line.lstrip().startswith("//"):
                continue
            m = pat.search(line)
            if m:
                violations.append((rel(path), lineno, "C", m.group(0)))


def load_baseline():
    p = os.path.join(ROOT, "tools", "contracts-baseline.txt")
    out = set()
    if os.path.exists(p):
        for line in open(p, encoding="utf-8", errors="replace"):
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            parts = line.split("\t")
            if len(parts) >= 2:
                out.add((parts[0], parts[1]))
    return out


def main():
    rule_a()
    rule_b()
    rule_c()
    baseline = load_baseline()
    real = [v for v in violations if (v[0], v[2]) not in baseline]
    allowed = len(violations) - len(real)

    for path, lineno, rule, detail in violations:
        flag = "BASELINE" if (path, rule) in baseline else "FAIL"
        print("[%s] %s:%d  rule %s  %s" % (flag, path, lineno, rule, detail))

    print("-" * 60)
    print("violations=%d baseline=%d fail=%d" % (len(violations), allowed, len(real)))
    if real:
        print("契约闸未通过：新增违规必须先修掉，或在 tools/contracts-baseline.txt 登记存量。")
        return 1
    print("契约闸通过")
    return 0


if __name__ == "__main__":
    sys.exit(main())
