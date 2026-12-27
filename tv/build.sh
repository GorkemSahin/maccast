#!/bin/bash
# Builds MacCast.apk. Uses the newest build tools and platform in ANDROID_HOME,
# or set SDK_BT (build-tools folder) and SDK_PF (platform folder with android.jar).
set -euo pipefail
cd "$(dirname "$0")"
H=${ANDROID_HOME:-$HOME/Library/Android/sdk}
SDK_BT=${SDK_BT:-$(ls -d "$H"/build-tools/* 2>/dev/null | sort -V | tail -1)}
SDK_PF=${SDK_PF:-$(ls -d "$H"/platforms/android-* 2>/dev/null | sort -V | tail -1)}
[ -x "$SDK_BT/aapt2" ] && [ -f "$SDK_PF/android.jar" ] || { echo "Android SDK not found. Set ANDROID_HOME, or SDK_BT and SDK_PF."; exit 1; }
../make-key.sh
O=$(mktemp -d)
"$SDK_BT/aapt2" compile --dir res -o "$O/res.zip"
"$SDK_BT/aapt2" link -o "$O/a.apk" -I "$SDK_PF/android.jar" --manifest AndroidManifest.xml -A assets --java "$O" "$O/res.zip"
mkdir "$O/cls"
javac -nowarn -Xlint:-options -source 8 -target 8 -bootclasspath "$SDK_PF/android.jar:$SDK_BT/core-lambda-stubs.jar" -d "$O/cls" src/local/maccast/*.java "$O/local/maccast/R.java"
"$SDK_BT/d8" --release --min-api 26 --lib "$SDK_PF/android.jar" --output "$O" "$O"/cls/local/maccast/*.class
(cd "$O" && zip -q a.apk classes.dex)
"$SDK_BT/zipalign" -f 4 "$O/a.apk" "$O/b.apk"
[ -f signing.jks ] || (umask 077; keytool -genkeypair -keystore signing.jks -storepass android -keypass android -alias k -keyalg RSA -keysize 2048 -validity 10000 -dname CN=MacCast 2>/dev/null)
"$SDK_BT/apksigner" sign --ks signing.jks --ks-pass pass:android --out ../MacCast.apk "$O/b.apk"
echo "built MacCast.apk"
