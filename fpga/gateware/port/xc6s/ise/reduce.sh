#!/bin/bash
# Copy the part of an ISE 14.7 lin64 install that the Spartan-6 flow needs (ngdbuild, map,
# par, trce, bitgen) into DEST, keeping the /opt/Xilinx layout. Run in a Linux container
# with the full install mounted on /opt/Xilinx:
#   docker run --rm -v <ISE>/opt/Xilinx:/opt/Xilinx:ro -v <dest>:/out -v <this dir>:/s:ro \
#       ubuntu:20.04 bash /s/reduce.sh /s/files.txt /out
# files.txt lists the paths the flow opened (strace, see trace.sh); whole directories
# below are kept too, so that primitives the design does not use yet stay available.
set -euo pipefail
LIST=$1
DEST=$2
ISE=/opt/Xilinx/14.7/ISE_DS
DIRS="ISE/bin/lin64 ISE/spartan6 ISE/msg"

copy() {   # copy one path (file, symlink or directory entry) with its parents
    local p
    p=$(realpath -sm "$1")
    [ -e "$p" ] || [ -L "$p" ] || return 0
    if [ -d "$p" ] && [ ! -L "$p" ]; then
        mkdir -p "$DEST$p"
    else
        cp -a --parents "$p" "$DEST"
        if [ -L "$p" ]; then copy "$(realpath -m "$p")"; fi
    fi
}

while read -r f; do copy "$f"; done < "$LIST"
for d in $DIRS; do mkdir -p "$DEST$ISE/$d"; cp -a "$ISE/$d/." "$DEST$ISE/$d/"; done
# ISE/data without cse (iMPACT, 332 MB): ~50 MB, some of it read without a trace in strace
# (the filter schemas of edif2ngd, for one).
mkdir -p "$DEST$ISE/ISE/data"
find "$ISE/ISE/data" -mindepth 1 -maxdepth 1 ! -name cse -exec cp -a {} "$DEST$ISE/ISE/data/" \;
# Environment scripts (settings64.sh and the hidden ones it sources).
find "$ISE" -maxdepth 3 \( -name 'settings64.sh' -o -name '.settings64.sh' \) | while read -r f; do copy "$f"; done
du -sh "$DEST"
