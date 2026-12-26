package com.github.dvbeckwitt.videre

import android.os.Build
import android.system.OsConstants
import android.system.StructStat

internal fun StructStat.isRegularMusicFile() =
    OsConstants.S_ISREG(st_mode) && st_ino != 0L && st_nlink > 0

/** API 24–26 can detect some changes during decoding, but their second-precision
 * timestamps cannot safely key a cache. */
internal fun StructStat.localMusicRevision(allowCoarse: Boolean = false): String? {
    if (!isRegularMusicFile()) return null
    val nanos = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1
    if (!nanos && !allowCoarse) return null
    val modified = if (nanos) st_mtim.tv_nsec else 0
    val changed = if (nanos) st_ctim.tv_nsec else 0
    return "$st_dev/$st_ino/$st_size/$st_mtime/$modified/$st_ctime/$changed"
}
