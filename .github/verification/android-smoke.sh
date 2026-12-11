#!/usr/bin/env bash
set -euo pipefail

pkg=com.github.dvbeckwitt.videre
apk="$RUNNER_TEMP/app-x86_64-release.apk"
export ANDROID_SERIAL=emulator-5554
export PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$ANDROID_HOME/cmdline-tools/latest/bin:$PATH"
export ANDROID_USER_HOME="$RUNNER_TEMP/videre-smoke-android"
export ANDROID_EMULATOR_HOME="$ANDROID_USER_HOME"
export ANDROID_AVD_HOME="$ANDROID_USER_HOME/avd"
mkdir -p "$ANDROID_AVD_HOME"
image='system-images;android-34;google_apis;x86_64'
sdkmanager --install emulator platform-tools "$image"
avd_path="$ANDROID_AVD_HOME/videre-smoke.avd"
printf 'no\n' | avdmanager create avd --name videre-smoke --path "$avd_path" --package "$image" --device pixel_5
test -s "$avd_path/config.ini"
# Pin the emulator's lookup path even with differing SDK and emulator home defaults.
printf 'avd.ini.encoding=UTF-8\npath=%s\ntarget=android-34\n' "$avd_path" > "$ANDROID_AVD_HOME/videre-smoke.ini"
emulator -list-avds | grep -Fx videre-smoke
# The hosted runner supports hardware virtualization. Grant access only in this ephemeral VM.
sudo chmod 666 /dev/kvm
emulator -accel-check
emulator -avd videre-smoke -port 5554 -accel on -cores 2 -memory 2048 -no-window -no-audio -no-boot-anim -no-snapshot -camera-back none -gpu swiftshader_indirect > smoke-evidence/emulator.log 2>&1 &
emulator_pid=$!
trap 'adb emu kill >/dev/null 2>&1 || true' EXIT
booted=false
for ((attempt=0; attempt<160; attempt++)); do
  if ! kill -0 "$emulator_pid"; then cat smoke-evidence/emulator.log; exit 1; fi
  if adb devices | grep -q '^emulator-5554[[:space:]]\+device' && [[ $(adb shell getprop sys.boot_completed | tr -d '\r') == 1 ]]; then
    booted=true
    break
  fi
  sleep 2
done
[[ $booted == true ]]
adb shell settings put system screen_off_timeout 1800000
adb shell svc power stayon true
adb shell input keyevent KEYCODE_WAKEUP
adb shell wm dismiss-keyguard
adb shell input keyevent KEYCODE_HOME
for ((attempt=0; attempt<30; attempt++)); do
  if adb shell dumpsys window | grep -E 'mCurrentFocus=.*launcher'; then break; fi
  sleep 1
done
adb shell wm size 1080x1920
adb shell wm density 420
for setting in window_animation_scale transition_animation_scale animator_duration_scale; do
  adb shell settings put global "$setting" 0
done
adb shell getprop ro.build.fingerprint > smoke-evidence/emulator-fingerprint.txt
adb shell getprop ro.product.cpu.abi
activity=$(sed -n "s/^launchable-activity: name='\([^']*\)'.*/\1/p" smoke-evidence/app-x86_64-release-manifest.txt)
[[ -n $activity ]]

capture_failure() {
  adb shell dumpsys window > smoke-evidence/window.txt || true
  adb shell dumpsys activity activities > smoke-evidence/activities.txt || true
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

adb install -g "$RUNNER_TEMP/previous.apk"
adb logcat -c
open_and_check old
adb shell am force-stop "$pkg"
adb install -r -g "$apk"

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
printf '\nUpgraded v1.22.67 to the original signed APK %s and retained the profile name. See the attached on-device FFmpeg evidence.\n' "$device_hash" >> "$GITHUB_STEP_SUMMARY"
