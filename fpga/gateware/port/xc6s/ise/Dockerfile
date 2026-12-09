# ISE 14.7 reduced to the Spartan-6 implementation flow (ngdbuild, map, par, trce, bitgen).
# Xilinx's licence does not allow redistributing ISE: build this image from your own install
# and keep it in a private registry. Build context: the output directory of reduce.sh.
#   docker build -t archet-ise:14.7 -f Dockerfile <reduce.sh output>
# The WebPACK licence is mounted at run time on /root/.Xilinx (see build_xc6s.py --lic).
FROM ubuntu:20.04
# Links the package to the repository (GitHub Container Registry, Actions access).
LABEL org.opencontainers.image.source=https://github.com/Otatiaro/Archet
COPY opt/Xilinx /opt/Xilinx
SHELL ["/bin/bash", "-c"]
WORKDIR /w
