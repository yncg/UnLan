#!/bin/bash
# 直接调 aapt2 / javac / d8 / apksigner 打包，不需要 Gradle。
set -euo pipefail

cd "$(dirname "$0")"

SDK="${ANDROID_SDK_ROOT:-$HOME/android-sdk}"
BUILD_TOOLS="$SDK/build-tools/35.0.0"
PLATFORM="$SDK/platforms/android-35/android.jar"
export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@21}"
JAVAC="$JAVA_HOME/bin/javac"
KEYTOOL="$JAVA_HOME/bin/keytool"

for tool in aapt2 d8 zipalign apksigner; do
  if [ ! -x "$BUILD_TOOLS/$tool" ]; then
    echo "缺少 $BUILD_TOOLS/$tool，先装 Android SDK build-tools 35.0.0" >&2
    exit 1
  fi
done

VERSION_NAME="$(sed -n 1p ../VERSION)"
VERSION_CODE="$(sed -n 2p ../VERSION)"

OUT=build
KEYSTORE=../.keystore/unlan.jks
KS_PASS=unlanapp
KS_ALIAS=unlan

rm -rf "$OUT"
mkdir -p "$OUT/compiled" "$OUT/gen" "$OUT/classes" "$OUT/dex" ../dist

echo "== 编译资源"
"$BUILD_TOOLS/aapt2" compile --dir res -o "$OUT/compiled/res.zip"

echo "== 链接资源"
"$BUILD_TOOLS/aapt2" link \
  -o "$OUT/base.apk" \
  -I "$PLATFORM" \
  --manifest AndroidManifest.xml \
  --java "$OUT/gen" \
  --min-sdk-version 26 \
  --target-sdk-version 34 \
  --version-code "$VERSION_CODE" \
  --version-name "$VERSION_NAME" \
  "$OUT/compiled/res.zip"

echo "== 编译 Java"
find java "$OUT/gen" -name '*.java' > "$OUT/sources.txt"
"$JAVAC" --release 8 -nowarn -classpath "$PLATFORM" -d "$OUT/classes" @"$OUT/sources.txt"

echo "== 转 dex"
find "$OUT/classes" -name '*.class' > "$OUT/classes.txt"
"$BUILD_TOOLS/d8" --release --min-api 26 --lib "$PLATFORM" --output "$OUT/dex" @"$OUT/classes.txt"

echo "== 打包"
cp "$OUT/base.apk" "$OUT/unsigned.apk"
(cd "$OUT/dex" && zip -q -X "../unsigned.apk" classes.dex)
"$BUILD_TOOLS/zipalign" -f -p 4 "$OUT/unsigned.apk" "$OUT/aligned.apk"

echo "== 签名"
if [ ! -f "$KEYSTORE" ]; then
  mkdir -p "$(dirname "$KEYSTORE")"
  "$KEYTOOL" -genkeypair -keystore "$KEYSTORE" -storetype PKCS12 \
    -alias "$KS_ALIAS" -keyalg RSA -keysize 2048 -validity 10000 \
    -storepass "$KS_PASS" -keypass "$KS_PASS" \
    -dname "CN=UnLan, OU=Local, O=Local, L=Local, ST=Local, C=CN" >/dev/null
  echo "   已生成签名密钥 ${KEYSTORE}（后续升级同一个 app 必须用同一个密钥）"
fi
"$BUILD_TOOLS/apksigner" sign \
  --ks "$KEYSTORE" --ks-pass "pass:$KS_PASS" --key-pass "pass:$KS_PASS" \
  --ks-key-alias "$KS_ALIAS" \
  --out ../dist/unlan.apk "$OUT/aligned.apk"
"$BUILD_TOOLS/apksigner" verify --print-certs ../dist/unlan.apk | head -4

ls -lh ../dist/unlan.apk
echo "完成：dist/unlan.apk"
