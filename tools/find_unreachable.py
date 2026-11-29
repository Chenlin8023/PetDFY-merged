#!/usr/bin/env python3
"""找出「方法体内 return 之后还有代码」的位置（还原时常见的错位写法）。

判据（先剔除注释与字符串）：
  · 在某个方法体（最外层 {}）里，深度 1 处出现 `return …;`
  · 该 return 之前同一层不是 if/else/for/while/switch 的条件分支
  · return 语句之后、方法体结束之前仍有非空代码

这类代码永远不会执行，通常意味着「原版这里做的事被吞掉了」——例如
PDPetView -initWithResourceURL: 里 return self; 之后的 200 行
（interactionView 安装、手势 allowableMovement、帧回调）。
"""
import os
import re
import sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')

def strip_literals(src):
    out = []
    i, n = 0, len(src)
    while i < n:
        c = src[i]
        if c == '/' and i + 1 < n and src[i+1] == '*':
            j = src.find('*/', i + 2)
            seg = src[i:(n if j < 0 else j + 2)]
            out.append('\n' * seg.count('\n'))
            i = n if j < 0 else j + 2
            continue
        if c == '/' and i + 1 < n and src[i+1] == '/':
            j = src.find('\n', i)
            i = n if j < 0 else j
            continue
        if c in '"\'':
            quote = c
            i += 1
            while i < n:
                if src[i] == '\\':
                    i += 2
                    continue
                if src[i] == quote:
                    i += 1
                    break
                if src[i] == '\n':
                    out.append('\n')
                i += 1
            out.append('""')
            continue
        out.append(c)
        i += 1
    return ''.join(out)

METHOD = re.compile(r'^[ \t]*[-+]\s*\(', re.M)

def method_bodies(clean):
    """产出 (起始行, 方法体文本)。方法体以‘签名后第一个 {’开始，配平到 0。"""
    for m in METHOD.finditer(clean):
        i = m.end() - 1
        depth = 0
        while i < len(clean):
            c = clean[i]
            if c == '(':
                depth += 1
            elif c == ')':
                depth -= 1
            elif c in '{;' and depth <= 0:
                break
            i += 1
        if i >= len(clean) or clean[i] != '{':
            continue                      # 只有声明
        start = i
        d, j = 0, i
        while j < len(clean):
            if clean[j] == '{':
                d += 1
            elif clean[j] == '}':
                d -= 1
                if d == 0:
                    j += 1
                    break
            j += 1
        yield clean.count('\n', 0, start) + 1, clean[start:j], clean[m.start():start].strip()[:70]

COND_BEFORE = re.compile(r'(if|else|for|while|switch|case)\b[^{;]*$')

def scan(path, rel):
    src = open(path, encoding='utf-8', errors='replace').read()
    clean = strip_literals(src)
    hits = []
    for body_line, body, sig in method_bodies(clean):
        depth = 0
        i = 0
        n = len(body)
        while i < n:
            c = body[i]
            if c == '{':
                depth += 1
            elif c == '}':
                depth -= 1
            elif depth == 1 and body.startswith('return', i) and (i == 0 or not (body[i-1].isalnum() or body[i-1] == '_')):
                # 找到这条 return 语句的结尾
                k = i
                while k < n and body[k] != ';':
                    k += 1
                stmt_end = k + 1
                # 判断前面是否处于条件分支
                head = body[max(0, i - 200):i]
                tail = body[stmt_end:]
                if not COND_BEFORE.search(head):
                    if re.search(r'\S', tail.rstrip()[:-1] if tail.rstrip().endswith('}') else tail.rstrip()):
                        line = body_line + body.count('\n', 0, i)
                        dead_lines = len([x for x in tail.splitlines() if x.strip()])
                        if dead_lines > 1:
                            hits.append((line, dead_lines, sig))
                i = stmt_end
                continue
            i += 1
    return [(rel, l, d, s) for l, d, s in hits]

def main():
    total = 0
    for dirpath, dirnames, filenames in os.walk(ROOT):
        if any(x in dirpath for x in ('.git', 'vendor', '__pycache__')):
            continue
        for fn in filenames:
            if not fn.endswith(('.m', '.mm')):
                continue
            p = os.path.join(dirpath, fn)
            for rel, line, dead, sig in scan(p, os.path.relpath(p, ROOT)):
                print('%-52s %5d  return 之后仍有 %d 行非空代码' % (rel, line, dead))
                total += 1
    print('\n合计 %d 处' % total)
    return 0

if __name__ == '__main__':
    sys.exit(main())
