#!/usr/bin/env bash
set -euo pipefail

source_apk=$(realpath "${1:?Published Videre APK required}")
result=$(realpath -m "${2:?Evidence directory required}")
build_tools=${3:-"${ANDROID_SDK_ROOT:-${ANDROID_HOME:?Android SDK not configured}}/build-tools/36.0.0"}
tools_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
package=com.github.dvbeckwitt.videre
activity="$package/.MainActivity"

if [[ ${VIDERE_DISPOSABLE_SIZE_AVD:-} != yes ]]; then
  echo 'Set VIDERE_DISPOSABLE_SIZE_AVD=yes only for the dedicated hosted benchmark emulator.' >&2
  exit 2
fi
if adb shell pm path "$package" | grep -q '^package:'; then
  echo 'Expected a clean hosted AVD. The existing installation was preserved.' >&2
  exit 2
fi
if [[ $(adb shell getprop ro.kernel.qemu | tr -d '\r') != 1 ]]; then
  echo 'Expected an Android emulator.' >&2
  exit 2
fi

mkdir -p "$result"
temp=$(mktemp -d)
device_dir="/data/local/tmp/videre-size-$(basename "$temp")"
fixture_installed=0
device_dir_created=0
cleanup() {
  if [[ $fixture_installed == 1 ]]; then
    adb uninstall "$package" >/dev/null || :
  fi
  if [[ $device_dir_created == 1 ]]; then
    adb shell rm -r "$device_dir" >/dev/null || :
  fi
  rm -r -- "$temp"
}
trap cleanup EXIT

python3 "$tools_dir/apk_compression_fixture.py" "$source_apk" "$temp"
cp "$temp/archive.json" "$result/archive.json"
expected_extracted=$(python3 - "$source_apk" <<'PY'
import sys
import zipfile

with zipfile.ZipFile(sys.argv[1]) as apk:
    print(sum(entry.file_size for entry in apk.infolist()
              if entry.filename.startswith('lib/x86_64/') and entry.filename.endswith('.so')))
PY
)
[[ $(adb shell getprop ro.product.cpu.abi | tr -d '\r') == x86_64 && $expected_extracted -gt 0 ]]

export VIDERE_BENCHMARK_KEY_PASSWORD
VIDERE_BENCHMARK_KEY_PASSWORD=$(openssl rand -hex 24)
keytool -genkeypair -keystore "$temp/measurement.p12" -storetype PKCS12 -alias benchmark \
  -storepass:env VIDERE_BENCHMARK_KEY_PASSWORD -keyalg RSA -keysize 2048 -validity 2 \
  -dname 'CN=Videre Compression Test' >/dev/null 2>&1

adb shell mkdir "$device_dir"
device_dir_created=1
printf 'variant\tapk_bytes\tapk_sha256\n' > "$result/signed-apks.tsv"
for variant in stored deflate; do
  "$build_tools/zipalign" -P 16 -f 4 "$temp/$variant-input.apk" "$temp/$variant-aligned.apk"
  "$build_tools/apksigner" sign --ks "$temp/measurement.p12" --ks-key-alias benchmark \
    --ks-pass env:VIDERE_BENCHMARK_KEY_PASSWORD --v4-signing-enabled false \
    --out "$temp/$variant.apk" "$temp/$variant-aligned.apk"
  "$build_tools/apksigner" verify --verbose "$temp/$variant.apk" > "$result/$variant-signing.txt"
  "$build_tools/zipalign" -c -P 16 -v 4 "$temp/$variant.apk" > "$result/$variant-alignment.txt"
  "$build_tools/aapt" dump xmltree "$temp/$variant.apk" AndroidManifest.xml |
    grep 'extractNativeLibs' > "$result/$variant-manifest.txt"
  sha=$(sha256sum "$temp/$variant.apk")
  printf '%s\t%s\t%s\n' "$variant" "$(stat -c %s "$temp/$variant.apk")" "${sha%% *}" >> "$result/signed-apks.tsv"
  adb push "$temp/$variant.apk" "$device_dir/$variant.apk" >/dev/null
done
unset VIDERE_BENCHMARK_KEY_PASSWORD

{
  adb shell getprop ro.build.fingerprint
  adb shell getprop ro.build.version.sdk
  adb shell getprop ro.product.cpu.abilist
  adb shell getconf PAGE_SIZE
  uname -smr
  python3 --version
} | tr -d '\r' > "$result/environment.txt"
printf 'pair\torder\tvariant\tinstall_ms\tbase_apk_bytes\textracted_library_bytes\tcode_dir_kib\tfirst_launch_ms\tcold_relaunch_ms\n' > "$result/samples.tsv"

launch() {
  adb shell am force-stop "$package"
  adb shell am start -W -n "$activity" | tr -d '\r' > "$1"
  if ! grep -Fxq 'Status: ok' "$1" || ! grep -Fxq 'LaunchState: COLD' "$1"; then
    echo "Expected a successful process-cold launch. See $1" >&2
    return 2
  fi
  awk '/^TotalTime: / {print $2; found=1} END {if (!found) exit 2}' "$1"
}

measure() {
  local pair=$1 order=$2 variant=$3 wall_start wall_end path code_dir
  local stat_lines base_bytes extracted_bytes blocks first_launch cold_launch
  local prefix="$result/$pair-$order-$variant"
  wall_start=$(date +%s%3N)
  adb shell pm install "$device_dir/$variant.apk" | tr -d '\r' > "$prefix-install.txt"
  wall_end=$(date +%s%3N)
  grep -Fxq 'Success' "$prefix-install.txt"
  fixture_installed=1
  path=$(adb shell pm path "$package" | tr -d '\r')
  [[ $path == package:*/base.apk ]]
  path=${path#package:}
  code_dir=${path%/base.apk}
  stat_lines=$(adb shell "stat -c %s '$path'; du -sk '$code_dir'; if test -d '$code_dir/lib'; then find '$code_dir/lib' -type f -name '*.so' -exec stat -c %s {} +; fi" | tr -d '\r')
  base_bytes=$(awk 'NR == 1 {print $1}' <<< "$stat_lines")
  blocks=$(awk 'NR == 2 {print $1}' <<< "$stat_lines")
  extracted_bytes=$(awk 'NR > 2 {total += $1} END {printf "%.0f\n", total}' <<< "$stat_lines")
  if [[ $variant == stored ]]; then
    [[ $extracted_bytes == 0 ]]
  else
    [[ $extracted_bytes == "$expected_extracted" ]]
  fi
  first_launch=$(launch "$prefix-first-launch.txt")
  cold_launch=$(launch "$prefix-cold-relaunch.txt")
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$pair" "$order" "$variant" "$((wall_end - wall_start))" "$base_bytes" "$extracted_bytes" \
    "$blocks" "$first_launch" "$cold_launch" >> "$result/samples.tsv"
  adb uninstall "$package" | tr -d '\r' > "$prefix-uninstall.txt"
  grep -Fxq 'Success' "$prefix-uninstall.txt"
  fixture_installed=0
}

# Discard the warmup pair, then alternate A/B and B/A across five pairs.
for pair in warmup 1 2 3 4 5; do
  if [[ $pair == 2 || $pair == 4 ]]; then
    measure "$pair" 1 deflate
    measure "$pair" 2 stored
  else
    measure "$pair" 1 stored
    measure "$pair" 2 deflate
  fi
done

python3 - "$result/samples.tsv" <<'PY'
import csv
import statistics
import sys

with open(sys.argv[1], newline='') as samples:
    rows = list(csv.DictReader(samples, delimiter='\t'))
for variant in ('stored', 'deflate'):
    print(variant)
    for field in ('install_ms', 'extracted_library_bytes', 'code_dir_kib', 'first_launch_ms', 'cold_relaunch_ms'):
        values = [int(row[field]) for row in rows if row['pair'] != 'warmup' and row['variant'] == variant]
        print(f'  {field}: {statistics.median(values)} median, {min(values)}–{max(values)} range, n={len(values)}')
PY

if [[ ${VIDERE_SIZE_TEST_UPGRADE:-} == yes ]]; then
  mkdir -p smoke-evidence "$result/ffmpeg"
  adb shell pm install "$device_dir/stored.apk" | tr -d '\r' | tee "$result/upgrade-stored-install.txt"
  grep -Fxq 'Success' "$result/upgrade-stored-install.txt"
  fixture_installed=1
  launch "$result/upgrade-stored-launch.txt"
  python3 "$tools_dir/check-onboarding.py" old
  adb shell am force-stop "$package"
  adb shell pm install -r "$device_dir/deflate.apk" | tr -d '\r' | tee "$result/upgrade-deflate-install.txt"
  grep -Fxq 'Success' "$result/upgrade-deflate-install.txt"
  launch "$result/upgrade-deflate-launch.txt"
  python3 "$tools_dir/check-onboarding.py" updated
  APK_SHA256=$(awk '$1 == "deflate" { print $3 }' "$result/signed-apks.tsv") \
    SMOKE_EVIDENCE="$result/ffmpeg" bash "$tools_dir/ffmpeg-smoke/run.sh"
fi
