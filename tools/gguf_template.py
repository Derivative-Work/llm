"""Print tokenizer.chat_template from a GGUF file's metadata."""
import struct, sys
f = open(sys.argv[1], "rb")
def rd(fmt): return struct.unpack("<" + fmt, f.read(struct.calcsize("<" + fmt)))[0]
def rstr(): return f.read(rd("Q")).decode("utf-8", "replace")
SIZES = {0: "B", 1: "b", 2: "H", 3: "h", 4: "I", 5: "i", 6: "f", 7: "?", 10: "Q", 11: "q", 12: "d"}
def rval(t):
    if t == 8: return rstr()
    if t == 9:
        et, n = rd("I"), rd("Q")
        if et == 8:
            for _ in range(n): f.seek(rd("Q"), 1)
        else:
            f.seek(n * struct.calcsize("<" + SIZES[et]), 1)
        return None
    return rd(SIZES[t])
assert f.read(4) == b"GGUF"; rd("I"); rd("Q"); nkv = rd("Q")
for _ in range(nkv):
    k = rstr(); v = rval(rd("I"))
    if k == "tokenizer.chat_template":
        sys.stdout.write(v); break
