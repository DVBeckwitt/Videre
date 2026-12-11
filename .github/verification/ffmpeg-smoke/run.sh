#!/usr/bin/env bash
set -euo pipefail

# Run after the Android smoke installed and verified the signed x86_64 APK.
# The fixture runs in its own sandbox and contains no FFmpeg code or JNI binaries.
src=$(cd "$(dirname "$0")" && pwd)
scratch=$(mktemp -d "${RUNNER_TEMP:-/tmp}/videre-ffmpeg-fixture.XXXXXXXX")
evidence=${SMOKE_EVIDENCE:-smoke-evidence}
mkdir -p "$scratch/classes" "$scratch/dex" "$evidence"
tools="$ANDROID_HOME/build-tools/36.0.0"
platform="$ANDROID_HOME/platforms/android-34/android.jar"
if [[ ! -f "$platform" ]]; then
  sdkmanager --install 'platforms;android-34'
fi
[[ $(adb shell getprop ro.product.cpu.abi | tr -d '\r') == x86_64 ]]
pkg=com.github.dvbeckwitt.videre
installed=$(adb shell pm path "$pkg" | tr -d '\r' | sed -n 's/^package://p')
[[ -n "$installed" && "$installed" != *$'\n'* ]]
installed_hash=$(adb shell sha256sum "$installed" | awk '{print $1}')
[[ "$installed_hash" == "${APK_SHA256:?missing verified APK_SHA256}" ]]

javac -source 8 -target 8 -bootclasspath "$platform" -d "$scratch/classes" "$src/MediaProbe.java"
"$tools/d8" --min-api 24 --lib "$platform" --output "$scratch/dex" \
  "$scratch/classes/dev/videre/smoke/ffmpeg/MediaProbe.class"
"$tools/aapt" package -f -M "$src/AndroidManifest.xml" -I "$platform" -F "$scratch/helper-unsigned.apk"
(cd "$scratch/dex" && "$tools/aapt" add "$scratch/helper-unsigned.apk" classes.dex)
"$tools/zipalign" -f 4 "$scratch/helper-unsigned.apk" "$scratch/helper-aligned.apk"
export FIXTURE_PW
FIXTURE_PW=$(openssl rand -hex 24)
keytool -genkeypair -keystore "$scratch/fixture.jks" -storetype PKCS12 \
  -storepass:env FIXTURE_PW -keypass:env FIXTURE_PW -alias fixture -keyalg RSA -keysize 2048 \
  -dname 'CN=Ephemeral Videre media fixture' -validity 1 >/dev/null
"$tools/apksigner" sign --ks "$scratch/fixture.jks" --ks-pass env:FIXTURE_PW \
  --ks-key-alias fixture --out "$scratch/helper.apk" "$scratch/helper-aligned.apk"
unset FIXTURE_PW
adb install -t "$scratch/helper.apk"
timeout 120 adb shell am instrument -w dev.videre.smoke.ffmpeg/.MediaProbe \
  | tr -d '\r' | tee "$evidence/ffmpeg-runtime.txt"
grep -Fx 'INSTRUMENTATION_RESULT: videre_ffmpeg=PASS' "$evidence/ffmpeg-runtime.txt"
grep -F 'INSTRUMENTATION_RESULT: video_mux=' "$evidence/ffmpeg-runtime.txt"
grep -F 'INSTRUMENTATION_RESULT: sponsor_audio=' "$evidence/ffmpeg-runtime.txt"
grep -Fx "INSTRUMENTATION_RESULT: apk_path=$installed" "$evidence/ffmpeg-runtime.txt"
grep -Fx 'INSTRUMENTATION_CODE: -1' "$evidence/ffmpeg-runtime.txt"
printf '\nFFmpegKit in installed APK `%s` encoded and probed MP3, Opus and AAC, decoded each reference tone, muxed separate video and audio with captions and chapters, and verified SponsorBlock-style audio cuts.\n' \
  "$installed_hash" >> "$GITHUB_STEP_SUMMARY"
