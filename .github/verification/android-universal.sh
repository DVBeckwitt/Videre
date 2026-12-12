#!/usr/bin/env bash
set -euo pipefail

pkg=com.github.dvbeckwitt.videre
export SMOKE_EVIDENCE=smoke-evidence
source .github/verification/start-emulator.sh "$SMOKE_EVIDENCE"

apk="$RUNNER_TEMP/release-apks/app-release.apk"
APK_SHA256=$(jq -er '.apks[] | select(.apk=="app-release.apk") | .sha256' smoke-evidence/signed-apks.json)
export APK_SHA256
[[ $APK_SHA256 =~ ^[0-9a-f]{64}$ ]]
printf '%s  %s\n' "$APK_SHA256" "$apk" | sha256sum -c -
adb install "$apk"

installed=$(adb shell pm path "$pkg" | tr -d '\r' | sed -n 's/^package://p')
[[ -n $installed && $installed != *$'\n'* ]]
device_hash=$(adb shell sha256sum "$installed" | awk '{print $1}')
[[ $device_hash == "$APK_SHA256" ]]
echo "installed_apk_sha256=$device_hash" >> smoke-evidence/origin.txt
adb shell dumpsys package "$pkg" | tr -d '\r' > smoke-evidence/universal-package.txt
grep -Fxq '    primaryCpuAbi=x86_64' smoke-evidence/universal-package.txt
adb shell stat -c 'base_apk_bytes=%s' "$installed" > smoke-evidence/universal-code-storage.txt
native_dir="${installed%/base.apk}/lib"
adb shell "if test -d '$native_dir'; then du -sk '$native_dir'; else echo native_library_directory_absent; fi" \
  >> smoke-evidence/universal-code-storage.txt
activity=$(sed -n "s/^launchable-activity: name='\([^']*\)'.*/\1/p" smoke-evidence/app-release-manifest.txt)
[[ -n $activity ]]
adb shell am start -W -n "$pkg/$activity" | tee smoke-evidence/universal-launch.txt
grep -q '^Status: ok' smoke-evidence/universal-launch.txt
python3 - <<'PY'
from runpy import run_path

check = run_path(".github/verification/check-onboarding.py")
check["wait_for_screen"]("universal-welcome", ["Profiles", "Choose how to connect"])
PY
bash .github/verification/ffmpeg-smoke/run.sh
adb logcat -d -b crash > smoke-evidence/universal-crash.log
if grep -Fq "$pkg" smoke-evidence/universal-crash.log; then
  cat smoke-evidence/universal-crash.log >&2
  exit 1
fi
printf '\nThe original signed universal APK `%s` installed and launched as x86_64 and passed the FFmpeg probe.\n' "$device_hash" >> "$GITHUB_STEP_SUMMARY"
