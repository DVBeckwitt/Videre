#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C.UTF-8
export TZ=Etc/UTC
export DEBIAN_FRONTEND=noninteractive

source_dir=$1
input_dir=$2
evidence_dir=$3
harness_dir=$(cd -- "$(dirname -- "$0")" && pwd)
sdk_build_tools="$ANDROID_HOME/build-tools/35.0.0"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
export ANDROID_NDK_ROOT="$ANDROID_HOME/ndk/28.2.13676358"
export ANDROID_KEY_FILE=/tmp/videre-repro-no-signing-key.properties
export PATH="$sdk_build_tools:$ANDROID_HOME/platform-tools:$PATH"

packages=(build-essential autoconf autogen automake libtool cmake pkg-config nasm curl xz-utils bzip2 unzip patch)
case "$REPRO_ENVIRONMENT" in
  fdroid)
    apt-get update
    apt-get install -y --no-install-recommends "${packages[@]}" openjdk-21-jdk-headless apksigcopier
    export JAVA_HOME=/usr/lib/jvm/java-21-openjdk-amd64
    ;;
  ubuntu)
    sudo apt-get update
    sudo apt-get install -y --no-install-recommends "${packages[@]}" apksigcopier
    ;;
  *) echo "Invalid reproduction environment $REPRO_ENVIRONMENT" >&2; exit 1 ;;
esac
export PATH="$JAVA_HOME/bin:$PATH"

[[ ! -e "$ANDROID_KEY_FILE" ]]
[[ ! -e /tmp/build ]]
[[ $(git -c "safe.directory=$source_dir" -C "$source_dir" rev-parse HEAD) == "$SOURCE_SHA" ]]
test -s "$ANDROID_NDK_ROOT/source.properties"
cp -R "$source_dir" /tmp/build
cd /tmp/build
# fdroidserver removes Gradle signing configurations before building. The
# independently signed reference APK supplies the signature after this build.
signing_line='^[[:space:]]*signingConfig signingConfigs\.release[[:space:]]*$'
[[ $(grep -Ec "$signing_line" android/app/build.gradle) == 1 ]]
sed -i "/$signing_line/d" android/app/build.gradle
export PUB_CACHE=/tmp/build/.pub-cache
if [[ "$REPRO_ENVIRONMENT" == fdroid ]]; then
  export SOURCE_DATE_EPOCH
  SOURCE_DATE_EPOCH=$(git log -1 --format=%ct)
fi
flutter=submodules/flutter/bin/flutter

{
  printf 'source_sha=%s\nabi=%s\nenvironment=%s\n' "$SOURCE_SHA" "$ABI" "$REPRO_ENVIRONMENT"
  if [[ "$REPRO_ENVIRONMENT" == fdroid ]]; then printf 'image=%s\n' "$FDROID_IMAGE"; fi
  cat /etc/os-release
  git rev-parse HEAD
  git submodule status
  java -version
  sha256sum tools/ffmpeg_android/sources.lock
  cat "$ANDROID_NDK_ROOT/source.properties"
  cmake --version
  nasm -v
  apksigcopier --version
} >"$evidence_dir/tools.txt" 2>&1

version=$(sed -n 's/^version: //p' pubspec.yaml)
name="${version%+*}"
number="${version##*+}"
[[ "$version" == *+* && "$number" =~ ^[1-9][0-9]*$ ]]
code=$((number * 10 + VERSION_OFFSET))
apk="app-$ABI-release.apk"
upstream_apk="$input_dir/$apk"
unsigned_apk="build/app/outputs/flutter-apk/$apk"
copied_apk=/tmp/videre-signature-copied.apk
certificate=e6f70a6eafad31f11a8d19eaf2458f4dbcbcf1944ea1699ef0598e008af7b3f5

verify_signing() {
  local apk_path=$1
  local log=$2
  apksigner verify --verbose --print-certs "$apk_path" | tee "$log" || return
  python3 tools/verify_apk_signing.py "$certificate" < "$log"
}

verify_identity() {
  local apk_path=$1
  local log=$2
  aapt dump badging "$apk_path" > "$log"
  local package_line
  IFS= read -r package_line < "$log"
  [[ "$package_line" == *"name='com.github.dvbeckwitt.videre'"* ]]
  [[ "$package_line" == *"versionName='$name'"* && "$package_line" == *"versionCode='$code'"* ]]
  local entries actual_abis
  entries=$(unzip -Z1 "$apk_path")
  actual_abis=$(awk -F/ '$1 == "lib" && $3 ~ /\.so$/ {print $2}' <<< "$entries" | LC_ALL=C sort -u)
  [[ "$actual_abis" == "$ABI" ]]
  for library in ffmpegkit ffmpegkit_abidetect avcodec avdevice avfilter avformat avutil swresample swscale; do
    grep -Fxq "lib/$ABI/lib$library.so" <<< "$entries"
  done
}

capture_native_hashes() (
  cd -- "${VIDERE_FFMPEG_DIR:-$PWD/build/ffmpeg-android}/jniLibs/$ABI" || exit
  sha256sum -- lib*.so > "$evidence_dir/ffmpeg-native.sha256" || exit
  strip="$ANDROID_NDK_ROOT/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-strip"
  "$strip" --version > "$evidence_dir/ffmpeg-strip-tool.txt" || exit
  stripped=$(mktemp) || exit
  trap 'rm -f -- "$stripped"' EXIT
  for library in lib*.so; do
    # Use the AGP stripping flags on a temporary copy. The NDK tool version
    # used here is recorded separately, since Gradle can select another one.
    "$strip" --strip-unneeded -o "$stripped" "$library" || exit
    digest=$(sha256sum -- "$stripped") || exit
    printf '%s  %s\n' "${digest%% *}" "$library"
  done > "$evidence_dir/ffmpeg-stripped.sha256"
)

build_apk() {
  local attempt build_status log
  for attempt in 1 2 3; do
    log="$evidence_dir/flutter-build-$attempt.log"
    if "$flutter" build apk --release --split-per-abi --target-platform="$FLUTTER_TARGET" 2>&1 | tee "$log"; then
      return 0
    else
      build_status=$?
    fi
    # Flutter may retry Gradle itself. Only the last failure can justify
    # retrying a command that may have reached a different failure afterward.
    if (( attempt == 3 )) || ! awk '
      /^FAILURE: Build failed with an exception\.$/ { rate_limited = 0 }
      /Could not (GET|HEAD).*https:\/\/repo\.maven\.apache\.org\/maven2\/.*Received status code 429 from server/ { rate_limited = 1 }
      END { exit !rate_limited }
    ' "$log"; then
      return "$build_status"
    fi
    printf 'Maven Central returned HTTP 429. Retrying the APK build in %s seconds.\n' "$((attempt * 30))" >&2
    sleep "$((attempt * 30))"
  done
}

if [[ -n "${ARTIFACT_ID:-}" ]]; then
  verify_signing "$upstream_apk" "$evidence_dir/upstream-signer.txt"
  verify_identity "$upstream_apk" "$evidence_dir/upstream-badging.txt"
fi

bash tools/build_ffmpeg_android.sh fetch
"$flutter" config --no-analytics
"$flutter" pub get --enforce-lockfile
if ! bash tools/build_ffmpeg_android.sh build; then
  for log in /tmp/videre-ffmpeg.*/kit/build.log; do
    if [[ -f "$log" ]]; then cp "$log" "$evidence_dir/ffmpeg-build.log"; fi
  done
  exit 1
fi
capture_native_hashes || printf 'Could not complete FFmpeg native hash diagnostics.\n' >&2
"$flutter" pub run flutter_native_splash:create
build_apk

verify_identity "$unsigned_apk" "$evidence_dir/rebuilt-badging.txt"
if apksigner verify "$unsigned_apk" >/dev/null 2>&1; then
  echo "Expected the independent build to be unsigned" >&2
  exit 1
fi

if [[ -z "${ARTIFACT_ID:-}" ]]; then
  # Failed verification may also mean a bad signature. Check for the actual
  # absence of both JAR signing records and an APK signing block.
  python3 - "$unsigned_apk" <<'PY'
import sys
from apksigcopier import extract_meta, extract_v2_sig

apk = sys.argv[1]
if next(extract_meta(apk), None) is not None or extract_v2_sig(apk, expected=False) is not None:
    sys.exit("Expected no signature metadata in the independent build")
PY
  cp "$unsigned_apk" "$evidence_dir/$apk"
  (cd "$evidence_dir" && sha256sum "$apk") | tee "$evidence_dir/sha256.txt"
  printf '%s (%s) for %s rebuilt unsigned from %s.\n' \
    "$name" "$code" "$ABI" "$SOURCE_SHA" | tee "$evidence_dir/result.txt"
  exit 0
fi

sha256sum "$upstream_apk" "$unsigned_apk" | tee "$evidence_dir/sha256.txt"

if ! apksigcopier copy "$upstream_apk" "$unsigned_apk" "$copied_apk" \
    >"$evidence_dir/signature-copy.txt" 2>&1 ||
   ! verify_signing "$copied_apk" "$evidence_dir/rebuilt-signer.txt" ||
   ! cmp --silent "$upstream_apk" "$copied_apk"; then
  python3 "$harness_dir/compare-apk-entries.py" "$upstream_apk" "$unsigned_apk" \
    | tee "$evidence_dir/entry-differences.txt"
  echo "$ABI rebuild differs from the signed release artifact" >&2
  exit 1
fi

sha256sum "$copied_apk" | tee -a "$evidence_dir/sha256.txt"
printf '%s (%s) for %s rebuilt from %s and is byte-for-byte identical after copying the release signature.\n' \
  "$name" "$code" "$ABI" "$SOURCE_SHA" | tee "$evidence_dir/result.txt"
