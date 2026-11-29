"""patch-prompt.py — 原版 PetDFY.dylib 人格提示词等长补丁（fullmod 变体用）

原理：人格文本以 UTF-16LE 常量嵌在 __TEXT 里。等长（码元数相同）原地替换
不移动任何后续字节，二进制结构零风险；只改措辞不改结构。

替换对（码元数逐一校验）：
  一次尽量说一两句，            → 一次说完整个答案，
  简洁自然；较长内容也可以分段表达。 → 内容完整不省略；较长内容可分小段。
  （繁体变体按逐处上下文同规则处理）

用法：python3 patch-prompt.py <dylib路径>   （就地修改，改前打印每处命中）
"""
import struct
import sys

PAIRS = [
    ("一次尽量说一两句，", "一次说完整个答案，"),
    ("简洁自然；较长内容也可以分段表达。", "内容完整不省略；较长内容可分小段。"),
    # 繁体（按相同语义构造，长度必须与原句逐一校验）
    ("一次盡量說一兩句，", "一次說完整個答案，"),
    ("簡潔自然；較長內容也可以分段表達。", "內容完整不省略；較長內容可分小段。"),
]

def main(path):
    data = bytearray(open(path, "rb").read())
    total = 0
    for old, new in PAIRS:
        src = old.encode("utf-16-le")
        dst = new.encode("utf-16-le")
        assert len(src) == len(dst), f"长度不等: {old!r}({len(src)}) vs {new!r}({len(dst)})"
        off = 0
        while True:
            i = data.find(src, off)
            if i < 0:
                break
            data[i:i + len(src)] = dst
            print(f"  patched @0x{i:x}: {old} -> {new}")
            total += 1
            off = i + len(dst)
    open(path, "wb").write(bytes(data))
    print(f"total patched: {total}")
    # 校验：确认替换后无残留原句
    data2 = open(path, "rb").read()
    for old, _ in PAIRS:
        assert data2.find(old.encode("utf-16-le")) < 0, f"残留: {old}"
    print("verify: no residue OK")

if __name__ == "__main__":
    main(sys.argv[1])
