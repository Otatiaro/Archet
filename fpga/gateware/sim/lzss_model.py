"""Reference model of the LZSS compressor (rtl/lzss_enc.v), bit for bit: heatshrink format
(window 2^10, lookahead 2^5), so that every chunk decodes with the standard heatshrink decoder.

Hardware search, one input byte per cycle: a hash table of 2^HB buckets of N entries, read and
written once per position (every position is inserted, inside matches too, most recent first; the
table starts with zeros, as the block RAM). An entry holds the position modulo 2^11 and the first two
bytes of its key; the third is implied by the bucket (hash3). A candidate needs the same key and a
distance 1 <= d <= min(1024, position in the chunk); the match is then verified against the history
from its first byte, on all candidates at once; the longest wins, the first of the bucket on a tie.
Minimum 3, maximum 32. Below 3 bytes (an entry older than 2^11 positions names a wrong distance) the
bytes passed become literals. The table is not cleared between chunks (positions are absolute); the
distance bound keeps every reference inside its chunk.

Cycles: one per byte, plus a bubble after each back-reference that a mismatch ends (the next search
starts on the byte that broke it, whose window reads come a cycle late), two after a failed start of
two bytes.

Usage: python lzss_model.py --vectors DIR    writes lzss_in.hex and lzss_out.hex for sim/tb_lzss.v
(synthetic data; with the heatshrink2 package installed, every chunk is also decoded back).
"""
import os, random, struct, sys

W, LK = 10, 5
WIN, MAXLEN, MINLEN = 1 << W, 1 << LK, 3
POS = 11                                        # stored position bits
N_WAYS, HB = 4, 9                               # as rtl/lzss_enc.v


def rotl8(x, k):
    return ((x << k) | (x >> (8 - k))) & 0xFF


def hash3(b0, b1, b2, hb):
    """Bucket of a key; b2 is recovered from the bucket, b0 and b1."""
    h = b2 ^ rotl8(b1, 3) ^ rotl8(b0, 5)
    if hb > 8:
        h |= (((b0 >> 6) ^ b1) & ((1 << (hb - 8)) - 1)) << 8
    return h & ((1 << hb) - 1)


class Encoder:
    def __init__(self, n_ways=N_WAYS, hb=HB):
        self.n, self.hb = n_ways, hb
        # most recent first: (position mod 2^POS, b0, b1); the block RAM starts with zeros
        self.table = [[(0, 0, 0)] * n_ways for _ in range(1 << hb)]
        self.base = 0                                # absolute position of the chunk start
        self.bubbles = 0

    def tokens(self, data):
        """Tokens of one chunk: ('L', byte) or ('B', distance, length)."""
        out, n, i, m = [], len(data), 0, (1 << POS) - 1

        def insert(j):
            if j + 2 < n:
                b = self.table[hash3(data[j], data[j + 1], data[j + 2], self.hb)]
                b.insert(0, ((self.base + j) & m, data[j], data[j + 1]))
                del b[self.n:]

        while i < n:
            cands = []
            if i + 2 < n:
                for p, k0, k1 in self.table[hash3(data[i], data[i + 1], data[i + 2], self.hb)]:
                    d = (self.base + i - p) & m
                    if (k0, k1) == (data[i], data[i + 1]) and 1 <= d <= min(WIN, i):
                        cands.append(d)
            insert(i)
            if cands:
                best_len, best_d = 0, None
                for d in cands:
                    ln = 0
                    while ln < MAXLEN and i + ln < n and data[i - d + ln] == data[i + ln]:
                        ln += 1
                    if ln > best_len:
                        best_len, best_d = ln, d
                if best_len >= MINLEN:
                    out.append(("B", best_d, best_len))
                else:
                    out += [("L", data[j]) for j in range(i, i + max(best_len, 1))]
                step = max(best_len, 1)
                if best_len >= 1 and best_len < MAXLEN and i + best_len < n:
                    self.bubbles += 2 if best_len == 2 else 1
                for j in range(i + 1, i + step):
                    insert(j)
                i += step
            else:
                out.append(("L", data[i]))
                i += 1
        self.base += n
        return out

    def compress(self, data):
        return encode(self.tokens(data))


def encode(toks):
    """heatshrink bit stream: literal 1 + 8 bits, back-reference 0 + (distance - 1) on W bits +
    (length - 1) on LK bits, most significant bit first, last byte padded with zeros."""
    acc, nb, out = 0, 0, bytearray()
    for t in toks:
        if t[0] == "L":
            acc, nb = (acc << 9) | 0x100 | t[1], nb + 9
        else:
            acc, nb = (acc << (1 + W + LK)) | ((t[1] - 1) << LK) | (t[2] - 1), nb + 1 + W + LK
        while nb >= 8:
            nb -= 8
            out.append((acc >> nb) & 0xFF)
        acc &= (1 << nb) - 1
    if nb:
        out.append((acc << (8 - nb)) & 0xFF)
    return bytes(out)


def synthetic(seed=3):
    """Test data: records with timestamps (as the event and SWO streams), text, runs, random bytes."""
    rnd = random.Random(seed)
    out = []
    recs, t, lv = bytearray(), 0, 0
    for _ in range(6000):                       # event-like records, a few patterns
        t = (t + rnd.choice((5, 5, 25, 50, rnd.randrange(8192)))) & 0x1FFF
        lv ^= 1 << rnd.randrange(3)
        recs += struct.pack("<I", (t << 16) | lv)
    out.append(bytes(recs))
    words = [b"swd", b"read", b"block", b"0x2000", b"ok", b"wait", b"ack", b"\r\n"]
    out.append(b" ".join(rnd.choice(words) for _ in range(5000)))
    out.append(bytes([7] * 3000) + bytes(range(256)) * 8)
    out.append(bytes(rnd.randrange(256) for _ in range(6000)))
    out.append(bytes(rnd.choice(b"\x00\x01\xff") for _ in range(6000)))
    return out


def vectors(path):
    enc = Encoder()
    try:
        import heatshrink2
    except ImportError:
        heatshrink2 = None
    sizes = [1, 2, 3, 4, 5, 40, 528, 1100, 3000, 16384]
    k = 0
    with open(os.path.join(path, "lzss_in.hex"), "w") as fi, open(os.path.join(path, "lzss_out.hex"), "w") as fo:
        for d in synthetic():
            at = 0
            for s in sizes:
                c = d[at:at + s]
                at += s
                if not c:
                    continue
                z = enc.compress(c)
                if heatshrink2 and heatshrink2.decompress(z, window_sz2=W, lookahead_sz2=LK) != c:
                    raise SystemExit(f"model output does not decode (chunk {k})")
                fi.write("".join(f"1{b:02x}\n" for b in c) + "200\n")
                fo.write("".join(f"1{b:02x}\n" for b in z) + "200\n")
                k += 1
    print(f"{k} chunks, {enc.base} bytes, {enc.bubbles} bubbles"
          + ("" if heatshrink2 else " (heatshrink2 not installed: decoding not checked)"))


if __name__ == "__main__":
    if "--vectors" in sys.argv:
        vectors(sys.argv[sys.argv.index("--vectors") + 1])
