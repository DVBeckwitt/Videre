"""Adapt the pinned FFmpegKit Android build to the local source archives."""

import sys
from pathlib import Path


def replace(path, old, new):
    source = path.read_text(encoding="utf-8")
    if source.count(old) != 1:
        raise SystemExit(f"FFmpegKit source layout changed: {path}: {old!r}")
    path.write_text(source.replace(old, new), encoding="utf-8")


root = Path(sys.argv[1])
android = root / "android.sh"
function = root / "scripts/function.sh"
android_function = root / "scripts/function-android.sh"
ffmpeg = root / "scripts/android/ffmpeg.sh"
ilbc = root / "scripts/android/libilbc.sh"
iconv = root / "scripts/android/libiconv.sh"
twolame = root / "scripts/android/twolame.sh"
cpu_features_cmake = root / "src/cpu-features/CMakeLists.txt"
ilbc_cmake = root / "src/libilbc/CMakeLists.txt"
speex_configure = root / "src/speex/configure.ac"

# The archive determines the revision. The checksum-verified fetch step
# supplies every source archive, including the iLBC Abseil submodule.
replace(
    android,
    'BUILD_VERSION=$(git describe --tags --always 2>>"${BASEDIR}"/build.log)',
    "BUILD_VERSION=984fa2dba93f93cd768dccb3033e6f175c46d3b5",
)
replace(android, "\ndownload_gnu_config\n", "\n")
replace(android, '\ndownloaded_library_sources "${ENABLED_LIBRARIES[@]}"\n', "\n")
replace(
    android,
    r'''export DETECTED_NDK_VERSION=$(grep -Eo "Revision.*" "${ANDROID_NDK_ROOT}"/source.properties | sed 's/Revision//g;s/=//g;s/ //g')''',
    r'''export DETECTED_NDK_VERSION=$(sed -n 's/^Pkg\.Revision = //p' "${ANDROID_NDK_ROOT}"/source.properties)''',
)
replace(
    ilbc,
    '# INIT SUBMODULES\n'
    '${SED_INLINE} \'s|/abseil/|/arthenica/|g\' '
    '"${BASEDIR}"/src/"${LIB_NAME}"/.gitmodules || return 1\n'
    'git submodule update --init || return 1\n',
    "# Abseil was extracted from its pinned source archive.\n",
)
replace(ilbc, "  -DENABLE_STATIC=1", "  -DBUILD_SHARED_LIBS=OFF \\\n  -DENABLE_STATIC=1")
# iLBC overrides CMAKE_C_FLAGS and CMAKE_CXX_FLAGS. Set the prefix mapping
# as a compile option so RTC_CHECK diagnostics cannot embed the scratch path.
replace(
    ilbc_cmake,
    "set(CMAKE_CXX_STANDARD 14)\n",
    'set(CMAKE_CXX_STANDARD 14)\n'
    'add_compile_options("-ffile-prefix-map=${CMAKE_SOURCE_DIR}=/ffmpeg-kit/src/libilbc")\n',
)

# All libraries build inside the current user's scratch tree. Using sudo
# would also replace PATH and hide the Android target compiler.
for command in ("make distclean", "make -j$(get_cpu_count)", "make install"):
    replace(iconv, f"sudo {command}", command)

# TwoLAME's bootstrap misreads GNU Libtool versions with a Debian suffix.
replace(twolame, "NOCONFIGURE=1 ./autogen.sh", "autoreconf -fi")

# Remove a stray diff marker from the pinned Speex configure macro.
replace(speex_configure, "\n+AC_COMPILE_IFELSE(", "\nAC_COMPILE_IFELSE(")

# Upstream resets the patched FFmpeg files between ABI builds using git.
# Restore the same files from the checked archive instead.
for old, source in (
    ('git checkout "${BASEDIR}/src/ffmpeg/ffbuild"', "ffbuild"),
    ("git checkout libavformat/file.c", "libavformat/file.c"),
    ("git checkout libavformat/protocols.c", "libavformat/protocols.c"),
    ("git checkout libavutil", "libavutil"),
):
    destination = Path(source).parent.as_posix()
    replace(
        ffmpeg,
        old,
        f'cp -a "$VIDERE_PRISTINE_FFMPEG/{source}" "$BASEDIR/src/ffmpeg/{destination}/"',
    )

# Bound the native build's job count and fix the date returned by its JNI API.
replace(function, "echo $(nproc)", 'echo "$FFMPEG_ANDROID_JOBS"')
replace(
    android_function,
    r"""  local cmake=$(find "${ANDROID_SDK_ROOT}"/cmake -path \*/bin/cmake -type f -print -quit)
  if [[ -z ${cmake} ]]; then
    cmake=$(which cmake)
  fi""",
    "  local cmake=$(command -v cmake)",
)
# Only the CPU Features runtime is packaged. Its cross-compiled host tests
# would fetch GoogleTest during CMake configuration.
replace(
    android_function,
    '    -DCMAKE_TOOLCHAIN_FILE="${ANDROID_NDK_ROOT}"/build/cmake/android.toolchain.cmake',
    '    -DBUILD_TESTING=OFF \\\n'
    '    -DCMAKE_TOOLCHAIN_FILE="${ANDROID_NDK_ROOT}"/build/cmake/android.toolchain.cmake',
)
# CPU Features is already compiled when ndk-build links the ABI detector.
replace(
    cpu_features_cmake,
    "project(CpuFeatures VERSION 0.8.0 LANGUAGES C)\n",
    "project(CpuFeatures VERSION 0.8.0 LANGUAGES C)\n\n"
    "add_compile_options(\n"
    '  "-ffile-prefix-map=${CMAKE_SOURCE_DIR}=/ffmpeg-kit/src/cpu-features"\n'
    '  "-ffile-prefix-map=${CMAKE_BINARY_DIR}=/ffmpeg-kit/build/cpu-features"\n'
    '  "-ffile-prefix-map=${CMAKE_ANDROID_NDK}=/android-ndk"\n'
    ")\n",
)
replace(
    android_function,
    '$(date +%Y%m%d 2>>"${BASEDIR}"/build.log)',
    '$(date -u -d "@$SOURCE_DATE_EPOCH" +%Y%m%d)',
)
# The JNI build IDs are computed before NDK strips debug paths.
replace(
    android_function,
    "APP_CFLAGS := -O3 -DANDROID ",
    "APP_CFLAGS := -O3 -DANDROID "
    "-ffile-prefix-map=${BASEDIR}=/ffmpeg-kit "
    "-ffile-prefix-map=${ANDROID_NDK_ROOT}=/android-ndk ",
)
replace(
    android_function,
    "APP_LDFLAGS := -Wl,--hash-style=both",
    "APP_LDFLAGS := -Wl,--hash-style=both -Wl,-z,max-page-size=16384",
)

# pkg-config and pkgconf can emit different trailing whitespace for the same flags.
replace(
    ffmpeg,
    '$(pkg-config --libs --static cpu-features)',
    "$(pkg-config --libs --static cpu-features | sed 's/[[:blank:]]*$//')",
)

# Keep the configure diagnostics and preset search fallback free of scratch paths.
replace(
    ffmpeg,
    "\nif [[ -z ${NO_OUTPUT_REDIRECTION} ]]; then\n",
    """
sed -i -E '/^#define (FFMPEG_(CONFIGURATION|DATADIR)|AVCONV_DATADIR) /s|'"${BASEDIR}"'|/ffmpeg-kit|g;
        /^#define FFMPEG_CONFIGURATION /s|'"${ANDROID_NDK_ROOT}"'|/android-ndk|g;
        /^#define FFMPEG_CONFIGURATION /s|'"${HOST_PKG_CONFIG_PATH}"'|pkg-config|g' config.h || exit 1

if [[ -z ${NO_OUTPUT_REDIRECTION} ]]; then
""",
)
replace(
    ffmpeg,
    'export CFLAGS="${HIGH_PRIORITY_INCLUDES} ${CFLAGS}"',
    'export CFLAGS="${HIGH_PRIORITY_INCLUDES} ${CFLAGS} -ffile-prefix-map=${BASEDIR}=/ffmpeg-kit"',
)
replace(
    ffmpeg,
    'export LDFLAGS+=" -L${ANDROID_NDK_ROOT}',
    'export LDFLAGS+=" -Wl,-z,max-page-size=16384 -L${ANDROID_NDK_ROOT}',
)
