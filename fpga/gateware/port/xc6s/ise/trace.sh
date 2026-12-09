#!/bin/bash
# Run the ISE flow under strace on an existing build directory (archet.edf, archet.ucf from
# build_xc6s.py) mounted on /w, and list every path opened under /opt/Xilinx in
# /w/trace/files.txt. The list feeds reduce.sh. Full ISE install mounted on /opt/Xilinx,
# WebPACK licence on /root/.Xilinx.
set -e
apt-get update -qq >/dev/null || true
apt-get install -y -qq strace >/dev/null
source /opt/Xilinx/14.7/ISE_DS/settings64.sh >/dev/null
# Work on a clean copy: with an up-to-date .ngo, ngdbuild skips edif2ngd and its files.
rm -rf /tmp/t && mkdir -p /tmp/t/trace && cp /w/archet.edf /w/archet.ucf /tmp/t && cd /tmp/t
P=xc6slx9-2-tqg144
T="strace -f -qq -e trace=open,openat,execve,stat,access,readlink -o /tmp/t/trace/t"
$T.ngd ngdbuild -quiet -p $P -uc archet.ucf archet.edf archet.ngd > ngdbuild.log 2>&1
$T.map map -w -p $P -ol high -t 1 -o archet_map.ncd archet.ngd archet.pcf > map.log 2>&1
$T.par par -w -ol high archet_map.ncd archet_s1.ncd archet.pcf > par_s1.log 2>&1
$T.trce trce -v 20 -u 20 archet_s1.ncd archet.pcf -o archet_s1.twr > trce.log 2>&1
$T.bit bitgen -w -g Binary:Yes archet_s1.ncd archet_s1.bit archet.pcf > bitgen_s1.log 2>&1
cat trace/t.* | grep -v ENOENT | grep -o '"/opt/Xilinx[^"]*"' | tr -d '"' | sed 's#//*#/#g' \
    | sort -u > trace/files.txt
mkdir -p /w/trace && cp trace/files.txt /w/trace/ && ls -la archet_s1.bit && wc -l trace/files.txt
