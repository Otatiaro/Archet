"""Summarise the critical paths of a nextpnr log: one line per hop (cell, delay)."""
import re, sys

lines = open(sys.argv[1]).read().splitlines()
want = sys.argv[2] if len(sys.argv) > 2 else None
i = 0
while i < len(lines):
    m = re.search(r"Critical path report for (clock|cross-domain path) (.*):", lines[i])
    if m and (want is None or want in m.group(2)):
        print("==", m.group(2))
        i += 1
        while i < len(lines) and "ns routing" not in lines[i]:
            h = re.match(r"Info:\s+(clk-to-q|routing|logic|setup|source)\s+([\d.]+)\s+([\d.]+)\s+(Net|Source)\s+(\S+)", lines[i])
            if h and h.group(1) != "routing":
                print(f"  {h.group(1):8} {h.group(2):>5} {h.group(3):>6}  {h.group(5)[:90]}")
            i += 1
        print("  ", lines[i].replace("Info: ", ""))
    i += 1
