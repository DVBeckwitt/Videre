# Source only on a fresh GitHub-hosted runner to configure Android and install its cleanup trap.
[[ ${GITHUB_ACTIONS:-} == true && -n ${RUNNER_TEMP:-} ]]
evidence=${1:?Provide the Android evidence directory}
mkdir -p "$evidence"

export ANDROID_SERIAL=emulator-5554
export PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$ANDROID_HOME/cmdline-tools/latest/bin:$PATH"
export ANDROID_USER_HOME="$RUNNER_TEMP/videre-smoke-android"
export ANDROID_EMULATOR_HOME="$ANDROID_USER_HOME"
export ANDROID_AVD_HOME="$ANDROID_USER_HOME/avd"
mkdir -p "$ANDROID_AVD_HOME"
image='system-images;android-36;google_apis;x86_64'
sdkmanager --install emulator platform-tools "$image"
avd_path="$ANDROID_AVD_HOME/videre-smoke.avd"
printf 'no\n' | avdmanager create avd --name videre-smoke --path "$avd_path" --package "$image" --device pixel_5
test -s "$avd_path/config.ini"
# Pin the emulator's lookup path even with differing SDK and emulator home defaults.
printf 'avd.ini.encoding=UTF-8\npath=%s\ntarget=android-36\n' "$avd_path" > "$ANDROID_AVD_HOME/videre-smoke.ini"
emulator -list-avds | grep -Fx videre-smoke
# The hosted runner supports hardware virtualization. Grant access only in this ephemeral VM.
sudo chmod 666 /dev/kvm
emulator -accel-check
emulator -avd videre-smoke -port 5554 -accel on -cores 2 -memory 2048 -no-window -no-audio -no-boot-anim -no-snapshot -camera-back none -gpu swiftshader_indirect > "$evidence/emulator.log" 2>&1 &
emulator_pid=$!
trap 'adb emu kill >/dev/null 2>&1 || true' EXIT
booted=false
for ((attempt=0; attempt<160; attempt++)); do
  if ! kill -0 "$emulator_pid"; then cat "$evidence/emulator.log"; exit 1; fi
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
adb shell getprop ro.build.fingerprint > "$evidence/emulator-fingerprint.txt"
adb shell getprop ro.product.cpu.abi
