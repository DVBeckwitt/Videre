#!/usr/bin/env bash
set -euo pipefail

repo_dir=$(cd -- "$(dirname -- "$0")/.." && pwd)
details="$repo_dir/tools/ffmpeg_android"
source_dir=${FFMPEG_ANDROID_SOURCE_DIR:-"$repo_dir/build/ffmpeg-android-sources"}
output_dir=${VIDERE_FFMPEG_DIR:-"$repo_dir/build/ffmpeg-android"}
ndk_revision=28.2.13676358

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

check_checksum() {
    printf '%s  %s\n' "$1" "$2" | sha256sum --check --status
}

fetch() {
    mkdir -p -- "$source_dir"
    local checksum filename locations url download
    local -a urls
    while read -r checksum filename locations; do
        [[ -n "$checksum" && "$checksum" != \#* ]] || continue
        if check_checksum "$checksum" "$source_dir/$filename" 2>/dev/null; then
            continue
        fi
        download=$(mktemp -- "$source_dir/$filename.XXXXXXXX")
        echo "Fetching $filename"
        read -r -a urls <<< "$locations"
        for url in "${urls[@]}"; do
            if curl --fail --location --connect-timeout 12 --max-time 120 \
                --retry 1 --silent --show-error --proto '=https' --proto-redir '=https' \
                --output "$download" "$url" && check_checksum "$checksum" "$download"; then
                mv -f -- "$download" "$source_dir/$filename"
                break
            fi
            printf 'Download or checksum failed for %s\n' "$url" >&2
        done
        if [[ -f "$download" ]]; then
            rm -f -- "$download"
            fail "Unable to download or verify $filename"
        fi
    done < "$details/sources.lock"
}

extract() {
    mkdir -p -- "$2"
    tar --extract --gzip --file "$source_dir/$1" --directory "$2" \
        --strip-components=1 --no-same-owner
}

check_libraries() {
    local readelf="$1"
    local directory="$2"
    shift 2
    local -a abi_dirs=("$directory"/*)
    [[ "${#abi_dirs[@]}" -eq "$#" ]] || fail "Unexpected FFmpegKit ABI directories in $directory."
    local abi machine library elf
    local -a libraries=(libavcodec libavdevice libavfilter libavformat libavutil
        libc++_shared libffmpegkit libffmpegkit_abidetect libswresample libswscale)
    for abi in "$@"; do
        case "$abi" in
            arm64-v8a) machine=AArch64 ;;
            armeabi-v7a) machine=ARM ;;
            x86_64) machine="Advanced Micro Devices X86-64" ;;
        esac
        local -a expected=("${libraries[@]}")
        if [[ "$abi" == armeabi-v7a ]]; then
            expected+=(libavcodec_neon libavdevice_neon libavfilter_neon libavformat_neon
                libavutil_neon libffmpegkit_armv7a_neon libswresample_neon libswscale_neon)
        fi
        for library in "${expected[@]}"; do
            elf="$directory/$abi/$library.so"
            [[ -s "$elf" ]] || fail "Missing $abi/$library.so"
            "$readelf" --file-header "$elf" |
                grep -E "Machine:[[:space:]]+$machine$" >/dev/null ||
                fail "Unexpected ELF architecture: $elf"
            if [[ "$abi" != armeabi-v7a ]]; then
                "$readelf" --program-headers --wide "$elf" |
                    python3 -c 'import sys
alignments = [int(line.split()[-1], 0) for line in sys.stdin if line.split()[:1] == ["LOAD"]]
sys.exit(not alignments or min(alignments) < 16384)' ||
                    fail "Expected 16 KiB ELF alignment: $elf"
            fi
        done
    done
}

build() {
    local -a abis=(arm64-v8a armeabi-v7a x86_64)
    local -a disable_arch=(--disable-x86)
    case "${1:-}" in
        '') ;;
        arm64-v8a)
            abis=(arm64-v8a)
            disable_arch+=(--disable-arm-v7a --disable-arm-v7a-neon --disable-x86-64)
            ;;
        armeabi-v7a)
            abis=(armeabi-v7a)
            disable_arch+=(--disable-arm64-v8a --disable-x86-64)
            ;;
        x86_64)
            abis=(x86_64)
            disable_arch+=(--disable-arm-v7a --disable-arm-v7a-neon --disable-arm64-v8a)
            ;;
        *) fail "Unsupported Android ABI: $1. Use arm64-v8a, armeabi-v7a, or x86_64." ;;
    esac

    [[ "$(uname -s)-$(uname -m)" == Linux-x86_64 ]] ||
        fail 'Building FFmpegKit requires an x86-64 Linux host.'
    local ndk_dir=${ANDROID_NDK_ROOT:-}
    [[ -n "$ndk_dir" && -x "$ndk_dir/ndk-build" ]] ||
        fail "Set ANDROID_NDK_ROOT to Android NDK $ndk_revision."
    ndk_dir=$(realpath -- "$ndk_dir")
    grep -Fx "Pkg.Revision = $ndk_revision" "$ndk_dir/source.properties" >/dev/null ||
        fail "Expected Android NDK $ndk_revision."
    local jobs=${FFMPEG_ANDROID_JOBS:-4}
    [[ "$jobs" =~ ^[1-9][0-9]*$ ]] || fail 'FFMPEG_ANDROID_JOBS must be a positive integer.'
    if [[ -e "$output_dir" ]]; then
        fail "FFmpegKit output already exists at $output_dir. Use a new output path for a rebuild."
    fi
    local checksum filename url
    while read -r checksum filename url; do
        [[ -n "$checksum" && "$checksum" != \#* ]] || continue
        check_checksum "$checksum" "$source_dir/$filename" 2>/dev/null ||
            fail "Missing or invalid $filename. Run $0 fetch."
    done < "$details/sources.lock"

    work_dir=$(mktemp -d /tmp/videre-ffmpeg.XXXXXXXX)
    # Keep the upstream compiler log on a failed build for diagnosis.
    trap 'if [[ $? -eq 0 ]]; then rm -rf -- "$work_dir"; else
        printf "FFmpegKit build log: %s\n" "$work_dir/kit/build.log" >&2
    fi' EXIT
    local kit="$work_dir/kit"
    extract ffmpeg-kit.tar.gz "$kit"
    extract config.tar.gz "$kit/.tmp/source/config"
    extract ffmpeg.tar.gz "$work_dir/ffmpeg"
    mkdir -p -- "$kit/src"
    cp -a -- "$work_dir/ffmpeg" "$kit/src/ffmpeg"
    local library
    for library in cpu-features lame libiconv libilbc libogg libsndfile libvorbis \
        opencore-amr opus shine soxr speex twolame vo-amrwbenc; do
        extract "$library.tar.gz" "$kit/src/$library"
    done
    extract abseil-cpp.tar.gz "$kit/src/libilbc/abseil-cpp"
    python3 "$details/prepare.py" "$kit"

    (
        cd -- "$kit"
        # FFmpegKit logs its build environment. Pass only build variables.
        env -i PATH=/usr/bin:/bin HOME="$work_dir" LC_ALL=C TZ=UTC \
            SOURCE_DATE_EPOCH=1784319761 FFMPEG_ANDROID_JOBS="$jobs" \
            CMAKE_POLICY_VERSION_MINIMUM=3.5 \
            ANDROID_NDK_ROOT="$ndk_dir" ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-$ndk_dir}" \
            VIDERE_PRISTINE_FFMPEG="$work_dir/ffmpeg" \
            bash ./android.sh --no-archive --api-level=24 "${disable_arch[@]}" \
                --enable-twolame --enable-lame --enable-libilbc --enable-libvorbis \
                --enable-opencore-amr --enable-opus --enable-shine --enable-soxr \
                --enable-speex --enable-vo-amrwbenc --enable-android-media-codec \
                --enable-android-zlib
    )

    check_libraries "$ndk_dir/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-readelf" \
        "$kit/android/libs" "${abis[@]}"

    local parent stage notices
    parent=$(dirname -- "$output_dir")
    mkdir -p -- "$parent"
    stage=$(mktemp -d -- "$parent/.ffmpeg-android.XXXXXXXX")
    notices="$stage/assets/ffmpeg/licenses"
    mkdir -p -- "$stage/java" "$notices"
    unzip -q "$source_dir/ffmpeg-kit-audio-sources.jar" 'com/*/*.java' -d "$stage/java"
    cp -a -- "$kit/android/libs" "$stage/jniLibs"
    cp -- "$kit/android/ffmpeg-kit-android-lib/src/main/res/raw"/license*.txt "$notices/"
    cp -- "$work_dir/ffmpeg/COPYING.LGPLv3" "$notices/ffmpeg-lgpl-3.0.txt"
    cp -- "$work_dir/ffmpeg/COPYING.GPLv3" "$notices/gpl-3.0.txt"
    cp -- "$kit/src/libilbc/abseil-cpp/LICENSE" "$notices/abseil-cpp.txt"
    cp -- "$kit/src/libiconv/COPYING.LIB" "$notices/libiconv-lgpl.txt"
    cp -- "$ndk_dir/NOTICE" "$notices/android-ndk.txt"
    cp -- "$details/sources.lock" "$stage/assets/ffmpeg/sources.txt"
    cp -- "$details/sources.lock" "$stage/sources.lock"
    mv --no-clobber --no-target-directory -- "$stage" "$output_dir"
    [[ ! -d "$stage" ]] || fail "FFmpegKit output was created by another build at $output_dir."
    echo "FFmpegKit source build staged in $output_dir"
}

usage="Usage: $0 fetch | build [arm64-v8a|armeabi-v7a|x86_64]"
case "${1:-}" in
    fetch) [[ "$#" -eq 1 ]] || fail "$usage"; fetch ;;
    build) [[ "$#" -le 2 ]] || fail "$usage"; build "${@:2}" ;;
    *) fail "$usage" ;;
esac
