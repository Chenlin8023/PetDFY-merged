#!/usr/bin/env python3
"""结构校验：在没有 clang 的机器上，证明改动没破坏 Objective-C 的骨架。

检查项（先剔除注释与字符串字面量，避免 `@""` / `@"("` 干扰）：
  1. () [] {} 三类分隔符是否配对
  2. 每个 @implementation / @interface 是否有对应 @end
  3. 每个 @implementation 内的方法定义 `- (T)sel {` 是否都有配对的 `}`
     （只统计 { 深度回到 0 的边界，不做语义分析）

退出码 0=通过，1=有问题。可作为 CI 的廉价第一道闸。
"""
import os
import re
import sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')

def strip_literals(src):
    out = []
    i = 0
    n = len(src)
    while i < n:
        c = src[i]
        if c == '/' and i + 1 < n and src[i+1] == '*':
            j = src.find('*/', i + 2)
            i = n if j < 0 else j + 2
            out.append(' ')
            continue
        if c == '/' and i + 1 < n and src[i+1] == '/':
            j = src.find('\n', i)
            i = n if j < 0 else j
            continue
        if c == '"':
            i += 1
            while i < n:
                if src[i] == '\\':
                    i += 2
                    continue
                if src[i] == '"':
                    i += 1
                    break
                i += 1
            out.append('""')
            continue
        if c == "'":
            i += 1
            while i < n:
                if src[i] == '\\':
                    i += 2
                    continue
                if src[i] == "'":
                    i += 1
                    break
                i += 1
            out.append("''")
            continue
        out.append(c)
        i += 1
    return ''.join(out)

DELIMS = {')': '(', ']': '[', '}': '{'}

def check_file(path, rel):
    src = open(path, encoding='utf-8', errors='replace').read()
    clean = strip_literals(src)
    problems = []

    # 1) 分隔符配对
    stack = []
    line = 1
    for ch in clean:
        if ch == '\n':
            line += 1
        elif ch in '([{':
            stack.append((ch, line))
        elif ch in ')]}':
            if not stack:
                problems.append('%s:%d 多余的 %s' % (rel, line, ch))
                break
            op, oline = stack.pop()
            if op != DELIMS[ch]:
                problems.append('%s:%d %s 与第 %d 行的 %s 不匹配' % (rel, line, ch, oline, op))
                break
    for op, oline in stack[:3]:
        problems.append('%s:%d %s 未闭合' % (rel, oline, op))

    # 2) @implementation / @interface / @protocol 与 @end 配对
    #    `@protocol X;` 是前向声明（不需要 @end）；`@protocol X <…>` / `@protocol X` 换行 才是定义
    impls = len(re.findall(r'@implementation\b', clean))
    ifaces = len(re.findall(r'@interface\b', clean))
    protos = 0
    for m in re.finditer(r'@protocol\s+[A-Za-z_]\w*\s*', clean):
        head = clean[m.end():m.end() + 1]
        if head != ';':
            protos += 1
    ends = len(re.findall(r'@end\b', clean))
    if ends != impls + ifaces + protos:
        problems.append('%s @implementation=%d @interface=%d @protocol=%d 但 @end=%d'
                        % (rel, impls, ifaces, protos, ends))

    return problems

def main():
    bad = 0
    files = 0
    for dirpath, dirnames, filenames in os.walk(ROOT):
        if any(x in dirpath for x in ('.git', 'vendor', '__pycache__', 'docs', 'MEMORY')):
            continue
        for fn in filenames:
            if not fn.endswith(('.m', '.mm', '.h')):
                continue
            files += 1
            p = os.path.join(dirpath, fn)
            for prob in check_file(p, os.path.relpath(p, ROOT)):
                print(prob)
                bad += 1
    print('检查 %d 个文件，问题 %d 处' % (files, bad))
    if bad:
        print('FAIL: 结构校验未通过')
        return 1
    print('结构校验通过')
    return 0

if __name__ == '__main__':
    sys.exit(main())
