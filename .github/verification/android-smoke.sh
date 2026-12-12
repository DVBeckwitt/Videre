#!/usr/bin/env bash
set -euo pipefail

pkg=com.github.dvbeckwitt.videre
apk="$RUNNER_TEMP/app-x86_64-release.apk"
source .github/verification/start-emulator.sh smoke-evidence
activity=$(sed -n "s/^launchable-activity: name='\([^']*\)'.*/\1/p" smoke-evidence/app-x86_64-release-manifest.txt)
[[ -n $activity ]]

capture_failure() {
  adb shell dumpsys window > smoke-evidence/window.txt || true
  adb shell dumpsys activity activities > smoke-evidence/activities.txt || true
  adb shell dumpsys media_session > smoke-evidence/media-session-last.txt || true
  adb logcat -d -b crash > smoke-evidence/crash.log || true
  adb logcat -d -s Flutter flutter ActivityTaskManager AndroidRuntime > smoke-evidence/startup.log || true
  adb exec-out screencap -p > smoke-evidence/timeout.png || true
}

open_and_check() {
  local phase=$1
  adb shell am start -W -n "$pkg/$activity" | tee "smoke-evidence/$phase-launch.txt"
  grep -q '^Status: ok' "smoke-evidence/$phase-launch.txt"
  if ! python3 .github/verification/check-onboarding.py "$phase"; then
    capture_failure
    return 1
  fi
}

adb install "$RUNNER_TEMP/previous.apk"
adb logcat -c
open_and_check old
adb shell am force-stop "$pkg"
adb install -r "$apk"

installed=$(adb shell pm path "$pkg" | tr -d '\r' | sed -n 's/^package://p')
[[ -n $installed && $installed != *$'\n'* ]]
device_hash=$(adb shell sha256sum "$installed" | awk '{print $1}')
[[ $device_hash == "$APK_SHA256" ]]
echo "installed_apk_sha256=$device_hash" >> smoke-evidence/origin.txt
adb logcat -c
open_and_check updated
adb shell dumpsys activity activities > "$RUNNER_TEMP/activity.txt"
grep -E '(mResumedActivity|topResumedActivity|ResumedActivity).*com\.github\.dvbeckwitt\.videre/' "$RUNNER_TEMP/activity.txt" | tee smoke-evidence/foreground.txt
adb shell pidof "$pkg" > smoke-evidence/pid.txt
adb logcat -d -b crash > smoke-evidence/crash.log
if grep -Fq "$pkg" smoke-evidence/crash.log; then
  cat smoke-evidence/crash.log >&2
  exit 1
fi
bash .github/verification/ffmpeg-smoke/run.sh
printf '\nUpgraded %s to the original signed APK %s and retained the profile name. See the attached on-device FFmpeg evidence.\n' "$PREVIOUS_RELEASE" "$device_hash" >> "$GITHUB_STEP_SUMMARY"
if ! python3 .github/verification/check-features.py "$RELEASE_VERSION" "$RUNNER_TEMP/videre-media-fixture"; then
  capture_failure
  exit 1
fi
printf '\nVerified Music instance failover, downloads with Android notification permission withheld and granted, and RSS transcript plus offline playback.\n' >> "$GITHUB_STEP_SUMMARY"
