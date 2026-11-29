#!/usr/bin/env python3
"""Static gate: UIKit-only selectors sent to CALayer-typed values.

build.42 shipped `-[CAShapeLayer layer]: unrecognized selector` because the
thinking dots are CAShapeLayers but three call sites treated them as UIViews.
That class of bug only fires when the path first executes, so it survives to a
device and lands SpringBoard in safe mode. This gate catches it at build time.

Rules (receiver is a known CALayer-typed value):
  layer          : UIView-only
  superview, window, isFirstResponder, becomeFirstResponder
  addSubview:, insertSubview:*, bringSubviewToFront:, setNeedsLayout,
  layoutIfNeeded, sizeToFit, setContentMode:, setCenter:, center, alpha
  (backgroundColor/frame/bounds/hidden/opacity are valid on both — ignored)

Known-layer values are collected from:
  * `@property ... (CALayer|CAShapeLayer|CATextLayer|... ) * name;` in headers
  * ivars `CALayer * _name;`
  * local/property assignments `Name *x = [CAShapeLayer layer];`
  * `static CALayer *Fn(id)` helpers returning a layer are not modelled

Exit code 0 when clean, 1 on violations.
"""
import os
import re
import sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")

LAYER_TYPES = r'(?:CALayer|CAShapeLayer|CATextLayer|CAGradientLayer|CAReplicatorLayer|CAEmitterLayer|CALayer\s*\*)'
UIKIT_ONLY_MSG = {
    'layer': 'CALayer 没有 -layer（它本身就是层）',
    'superview': 'CALayer 没有 -superview',
    'window': 'CALayer 没有 -window',
    'isFirstResponder': 'CALayer 没有响应链',
    'becomeFirstResponder': 'CALayer 没有响应链',
    'addSubview:': 'CALayer 用 addSublayer:',
    'insertSubview:atIndex:': 'CALayer 用 insertSublayer:atIndex:',
    'bringSubviewToFront:': 'CALayer 没有子视图排序 API',
    'setNeedsLayout': 'CALayer 没有 layout 机制',
    'layoutIfNeeded': 'CALayer 没有 layout 机制',
    'sizeToFit': 'CALayer 没有 sizeToFit',
    'setContentMode:': 'CALayer 用 contentsGravity',
    'setCenter:': 'CALayer 用 position',
    'center': 'CALayer 用 position',
    'alpha': 'CALayer 用 opacity',
}

def strip_comments(t):
    t = re.sub(r'/\*.*?\*/', '', t, flags=re.S)
    t = re.sub(r'//[^\n]*', '', t)
    return t

def collect_layer_names(files):
    names = set()
    prop = re.compile(r'@property\s*\([^)]*\)\s*' + LAYER_TYPES + r'\s*\*?\s*([A-Za-z_]\w*)')
    ivar = re.compile(r'^\s*' + LAYER_TYPES + r'\s*\*?\s*(_\w+)\s*;', re.M)
    assign = re.compile(r'\b(' + LAYER_TYPES + r'\s*\*)\s*([A-Za-z_]\w*)'
                        r'|([A-Za-z_]\w*)\s*=\s*\[\s*(?:CALayer|CAShapeLayer|CATextLayer|CAGradientLayer)\s+layer\]')
    for path in files:
        try:
            src = strip_comments(open(path, encoding='utf-8', errors='replace').read())
        except OSError:
            continue
        for m in prop.finditer(src):
            names.add(m.group(1))
            names.add('_' + m.group(1))
        for m in ivar.finditer(src):
            names.add(m.group(1))
        for m in assign.finditer(src):
            if m.group(2):
                names.add(m.group(2))
            if m.group(3):
                names.add(m.group(3))
    return names

def main():
    files = []
    for dirpath, dirnames, filenames in os.walk(ROOT):
        if any(x in dirpath for x in ('/.git', '\\vendor', '/vendor', '__pycache__')):
            continue
        for fn in filenames:
            if fn.endswith(('.m', '.h', '.mm')):
                files.append(os.path.join(dirpath, fn))

    layers = collect_layer_names(files)
    # 只保留“看着像层”的名字，避免通用名误报
    layers = {n for n in layers if n and n not in ('self', 'view', 'layer', 'l', 'p')}
    violations = []
    for path in files:
        if not path.endswith(('.m', '.mm')):
            continue
        src = strip_comments(open(path, encoding='utf-8', errors='replace').read())
        for name in layers:
            for sel, why in UIKIT_ONLY_MSG.items():
                dot = re.escape(name) + r'\s*\.\s*' + re.escape(sel.rstrip(':'))
                brk = r'\[\s*' + re.escape(name) + r'\s+' + re.escape(sel)
                selfdot = r'\.' + re.escape(name.lstrip('_')) + r'\s*\.\s*' + re.escape(sel.rstrip(':'))
                selfbrk = r'\[\s*self\s*\.\s*' + re.escape(name.lstrip('_')) + r'\s+' + re.escape(sel)
                for pat in (dot, brk, selfdot, selfbrk):
                    for m in re.finditer(pat, src):
                        line = src[:m.start()].count('\n') + 1
                        violations.append((os.path.relpath(path, ROOT), line, name, sel, why))

    seen = set()
    uniq = []
    for v in violations:
        if v in seen:
            continue
        seen.add(v)
        uniq.append(v)

    for rel, line, name, sel, why in uniq:
        print('%s:%d: %s 收到 UIKit-only 选择器 %s（%s）' % (rel, line, name, sel, why))
    print('layer-type 名: %d  违规: %d' % (len(layers), len(uniq)))
    if uniq:
        print('\nFAIL: CALayer/UIView 混用（实机上就是 unrecognized selector → SAFE MODE）')
        return 1
    print('layer 类型闸通过')
    return 0

if __name__ == '__main__':
    sys.exit(main())
