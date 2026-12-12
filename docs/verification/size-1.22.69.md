# Videre 1.22.69 Android size verification

The release publishers enable native library compression for the standalone
universal APK. ABI splits and the app bundle keep their existing packaging.
Android extracts compressed libraries for the device's ABI during installation.
On a split APK this adds a second copy of the entire native payload. On the
universal APK the download-size reduction includes all three architectures,
while Android extracts only the libraries it needs. [Android page-size and
packaging guidance](https://developer.android.com/guide/practices/page-sizes#update-packaging)

## APK payload comparison

The controlled comparison rebuilt ZIP containers from the signed Videre 1.22.68
APKs. It preserved every application payload byte except the binary manifest's
`extractNativeLibs` boolean and verified the ELF bytes against the original
entries. Both variants were aligned with Android build-tools 36.0.0 and the
stored JNI entries passed the 16 KiB ZIP alignment check.
All 24 existing 64-bit ELF files had load segment alignment of at least 16 KiB.
The figures below compare the aligned APKs before test signing. The benchmark
APK signature and different ZIP container encoding account for small
differences against the original release artifact byte counts.
[Published release and checksums](https://github.com/DVBeckwitt/Videre/releases/tag/v1.22.68)

| APK | Stored JNI APK bytes | Compressed JNI APK bytes | Download reduction |
| --- | ---: | ---: | ---: |
| ARM64 split | 62,126,394 | 31,061,842 | 50.0% |
| ARMv7 split | 77,774,220 | 40,440,488 | 48.0% |
| x86-64 split | 64,825,062 | 31,338,078 | 51.7% |
| Universal | 194,506,888 | 92,624,424 | 52.4% |

## Android install and launch measurements

A fresh GitHub-hosted Android 16 x86-64 emulator with 4 KiB system pages measured
five counterbalanced pairs after one excluded warm-up pair. For each sample the
runner installed a pre-staged, test-signed APK, measured allocated package-code
blocks immediately, then timed a first launch and a process-cold relaunch with
`am start -W`. Every sample used a fresh app install. Install times exclude
downloading and transferring the APK. Package code directory size excludes
user data. Process-cold launches leave Android's filesystem caches in their
normal state. Launch times cover the activity launch, with no measurement of
network content readiness.

| x86-64 split metric | Stored JNI | Compressed JNI |
| --- | ---: | ---: |
| Signed fixture APK bytes | 64,963,349 | 31,474,453 |
| Extracted native library bytes | 0 | 59,585,152 |
| Allocated code directory, KiB | 63,332 | 88,988 |
| Install median, ms (range) | 2,950 (1,973–3,798) | 4,954 (2,559–6,291) |
| First launch median, ms (range) | 2,482 (1,976–3,414) | 2,664 (2,015–5,195) |
| Cold relaunch median, ms (range) | 2,241 (1,921–2,570) | 2,491 (1,974–3,325) |

Split compression increased allocated code storage by 25,656 KiB and slowed
the install in all five pairs. The small launch sample does not establish a
general startup effect. [Split Android benchmark and samples](https://github.com/DVBeckwitt/Videre/actions/runs/48903438458)

| Universal APK metric | Stored JNI | Compressed JNI |
| --- | ---: | ---: |
| Signed fixture APK bytes | 194,645,175 | 92,765,367 |
| Extracted native library bytes | 0 | 59,585,152 |
| Allocated code directory, KiB | 189,972 | 148,840 |
| Install median, ms (range) | 6,513 (1,932–6,985) | 2,761 (2,004–3,694) |
| First launch median, ms (range) | 3,723 (1,998–4,148) | 2,397 (1,925–2,743) |
| Cold relaunch median, ms (range) | 2,358 (1,293–3,423) | 1,395 (1,336–2,385) |

Universal compression reduced the raw fixture download by 101,879,808 bytes
and on-device package code storage by 41,132 KiB (40.2 MiB). The extracted
bytes matched the twelve x86-64 libraries in the universal APK. Each launch
median improved, with the compressed APK faster in four of five first-launch
pairs and four of five cold-relaunch pairs. Three of five installs were
faster. These timings apply to this Android 16 emulator.

The test-signed stored universal APK updated in place to the same-signer
compressed build and kept its named profile. The installed compressed build's
FFmpegKit encoded and decoded AAC, MP3, and Opus. It also retained a subtitle
cue and two chapters when muxing video and passed a trim-and-join audio
check. ARM and 16 KiB runtime behavior was outside this emulator comparison.
[Universal Android benchmark, upgrade, and FFmpeg evidence](https://github.com/DVBeckwitt/Videre/actions/runs/48903891548)

## Dart AOT investigation

In the published 1.22.68 universal APK, the three `libapp.so` files total
77,384,124 bytes. Flutter engine libraries total 31,107,416 bytes, and the
other native libraries total 80,506,468 bytes. The remaining entries and ZIP
overhead account for 5,512,648 bytes.

The pinned Flutter compiler's local ARM64 AOT profile attributed 11.36 MB to
Videre, 4.92 MB to Flutter, and 2.41 MB to unassigned runtime objects. Within
Videre, Music accounts for 3.92 MB, Player for 1.89 MB, and translations for
0.91 MB. The local baseline matched the published ARM64 AOT byte length and
had a different SHA-256. These attribution figures describe the local build.
The profile did not identify a large removable component that preserved the
same functionality and language coverage.

On the same kernel, the pinned compiler on Windows and Linux measured
25,101,232 AOT bytes normally and 21,562,288 bytes with the extra flags used
by `--split-debug-info`, a 3,538,944-byte reduction. A pinned-Dart throw
fixture showed that this changes readable function names and source line
numbers to addresses. Videre displays and copies the raw trace in App Logs.
Both detached-symbol alternatives that preserve readable traces produced
byte-identical ARM64 code to the baseline. The release preserves readable
local traces.

## Build checks

An Android Gradle Plugin 8.6.0 and Gradle 8.7 fixture using the production DSL
and the published x86-64 `libapp.so` rebuilt in place with the compression
switch off, on, and off again. The packed library used ZIP methods 0, 8, and
0 and the manifest specified extraction only in the middle build. The Windows
release helper passed its 14 checks. The release workflow verifies the
compression method of every native entry, the binary manifest extraction
flag, APK alignment, and signing identity for each APK.
