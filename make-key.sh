#!/bin/bash
# Makes the secret that pairs the Mac app with the TV app. Runs once, before the first build.
set -euo pipefail
cd "$(dirname "$0")"
K=tv/assets/key.bin
[ -f $K ] && exit 0
mkdir -p tv/assets
(umask 077; openssl rand 32 > $K)
echo "made a new pairing key"
