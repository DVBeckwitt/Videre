package com.github.dvbeckwitt.videre.proxy

import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.CancellationSignal
import android.os.OperationCanceledException
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.system.Os
import android.system.OsConstants
import android.system.StructStat
import androidx.media3.common.C
import androidx.media3.datasource.BaseDataSource
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import java.io.File
import java.io.FileDescriptor
import java.io.FileInputStream
import java.io.IOException
import java.math.BigInteger
import java.nio.ByteBuffer
import java.security.MessageDigest
import okio.ByteString.Companion.toByteString

/** A local candidate may be skipped, but its bytes must never become remote cache spans. */
class LocalDownloadUnavailable : IOException("The saved rendition is unavailable.")

internal data class DownloadedRenditionDescriptor(
    val uri: String,
    val remoteUri: String?,
    val byteLength: Long,
    val sha256: String,
    val folderUri: String?,
) {
    companion object {
        fun parse(value: Any?, sourceUri: String): DownloadedRenditionDescriptor? {
            if (value == null) return null
            val values = value as? Map<*, *> ?: throw LocalDownloadUnavailable()
            val uri = values["uri"] as? String ?: throw LocalDownloadUnavailable()
            val remote = values["remoteUri"] as? String
            val size = values["byteLength"] as? Number ?: throw LocalDownloadUnavailable()
            val bytes = size.toLong()
            val digest = values["sha256"] as? String ?: throw LocalDownloadUnavailable()
            val folder = values["folderUri"] as? String
            if (uri != sourceUri || uri.length !in 1..32768 || (remote != null && remote.length !in 1..32768) ||
                (values.containsKey("remoteUri") && values["remoteUri"] != null && remote == null) ||
                (values.containsKey("folderUri") && values["folderUri"] != null && folder == null) ||
                bytes <= 0 || size.toDouble() != bytes.toDouble() ||
                !Regex("[0-9a-f]{64}").matches(digest) ||
                (folder != null && folder.length !in 1..32768)) throw LocalDownloadUnavailable()
            return DownloadedRenditionDescriptor(uri, remote, bytes, digest, folder)
        }
    }
}

private const val DOWNLOAD_BLOCK_BYTES = 64 * 1024

/** One full hash per selection. Fixed-size block hashes also cover files with coarse timestamps. */
internal class DownloadedRendition(
    private val context: Context,
    private val identity: PlaybackCacheIdentity,
    private val descriptor: DownloadedRenditionDescriptor,
) {
    private var verified: DownloadFileStamp? = null
    private var blockHashes: List<ByteArray> = emptyList()
    internal var verificationCount = 0
        private set

    fun source(admit: () -> Unit): DataSource = object : BaseDataSource(false) {
        private var opened: OpenDownload? = null
        private var position = 0L
        private var remaining = 0L
        private val block = ByteArray(DOWNLOAD_BLOCK_BYTES)
        private val digest = MessageDigest.getInstance("SHA-256")
        private var blockStart = -1L

        override fun open(dataSpec: DataSpec): Long {
            admit()
            if (dataSpec.uri.toString() != descriptor.uri || dataSpec.httpMethod != DataSpec.HTTP_METHOD_GET ||
                dataSpec.position < 0 || dataSpec.position > descriptor.byteLength) throw LocalDownloadUnavailable()
            transferInitializing(dataSpec)
            val handle = openDownload(context, descriptor.uri, descriptor.folderUri,
                identity.profileId, identity.contentId)
            try {
                synchronized(this@DownloadedRendition) {
                    val initial = handle.stamp()
                    if (handle.length != descriptor.byteLength) throw LocalDownloadUnavailable()
                    val previous = verified
                    if (previous == null) {
                        val hashes = mutableListOf<ByteArray>()
                        val fullHash = hashDownload(handle, hashes, admit)
                        if (fullHash != descriptor.sha256 || handle.stamp() != initial) throw LocalDownloadUnavailable()
                        blockHashes = hashes
                        verified = initial
                        verificationCount++
                    } else if (previous != initial) {
                        // A modified document/file is a new source, even if its name is unchanged.
                        throw LocalDownloadUnavailable()
                    }
                }
                admit()
                handle.checkCurrent()
                opened = handle
                blockStart = -1L
                position = dataSpec.position
                remaining = descriptor.byteLength - position
                if (dataSpec.length != C.LENGTH_UNSET.toLong()) remaining = minOf(remaining, dataSpec.length)
                transferStarted(dataSpec)
                return remaining
            } catch (error: Exception) {
                handle.close()
                throw error
            }
        }

        override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
            admit()
            val handle = opened ?: throw LocalDownloadUnavailable()
            handle.checkCurrent()
            if (length == 0) return 0
            if (remaining == 0L) return C.RESULT_END_OF_INPUT
            val withinBlock = (position % DOWNLOAD_BLOCK_BYTES).toInt()
            val start = position - withinBlock
            if (start != blockStart) {
                // Invalidate the previous block before replacing the private buffer.
                blockStart = -1L
                val size = handle.readBlock(block, start, admit)
                digest.update(block, 0, size)
                val expected = blockHashes[(start / DOWNLOAD_BLOCK_BYTES).toInt()]
                if (!MessageDigest.isEqual(expected, digest.digest())) throw LocalDownloadUnavailable()
                blockStart = start
            }
            handle.checkCurrent()
            admit()
            val count = minOf(minOf(length, block.size - withinBlock).toLong(), remaining).toInt()
            block.copyInto(buffer, offset, withinBlock, withinBlock + count)
            position += count
            remaining -= count
            bytesTransferred(count)
            return count
        }

        override fun getUri(): Uri? = if (opened == null) null else Uri.parse(descriptor.uri)

        override fun close() {
            val previous = opened
            opened = null
            blockStart = -1L
            if (previous != null) {
                try { previous.close() } finally { transferEnded() }
            }
        }
    }
}

private data class DownloadFileStamp(
    val device: Long,
    val inode: Long,
    val size: Long,
    val modifiedSeconds: Long,
    val modifiedNanos: Long,
    val changedSeconds: Long,
    val changedNanos: Long,
    val offset: Long,
    val length: Long,
) {
    fun identity(): LocalStorageFileIdentity {
        if (inode == 0L || length <= 0L) throw LocalDownloadUnavailable()
        val fields = ByteBuffer.allocate(9 * Long.SIZE_BYTES)
            .putLong(device).putLong(inode).putLong(size)
            .putLong(modifiedSeconds).putLong(modifiedNanos)
            .putLong(changedSeconds).putLong(changedNanos).putLong(offset).putLong(length)
        val digest = MessageDigest.getInstance("SHA-256").digest(fields.array())
        return LocalStorageFileIdentity(BigInteger(1, digest).toString(16).padStart(64, '0'), length)
    }
}

private fun stamp(stat: StructStat, offset: Long, length: Long): DownloadFileStamp {
    if (!OsConstants.S_ISREG(stat.st_mode) || stat.st_nlink <= 0) throw LocalDownloadUnavailable()
    return DownloadFileStamp(stat.st_dev, stat.st_ino, stat.st_size,
        stat.st_mtime, if (Build.VERSION.SDK_INT >= 27) stat.st_mtim.tv_nsec else 0,
        stat.st_ctime, if (Build.VERSION.SDK_INT >= 27) stat.st_ctim.tv_nsec else 0,
        offset, length)
}

private class OpenDownload(
    private val input: FileInputStream,
    val offset: Long,
    val length: Long,
    private val providerRead: ProviderRead? = null,
    private val checkLocation: () -> Unit,
) {
    private val initial = stamp()
    val fileDescriptor: FileDescriptor get() = input.fd

    fun stamp(): DownloadFileStamp = localStorage { stamp(Os.fstat(input.fd), offset, length) }

    fun checkCurrent() = localStorage {
        checkLocation()
        if (stamp() != initial) throw LocalDownloadUnavailable()
    }

    fun identity(): LocalStorageFileIdentity {
        checkCurrent()
        return initial.identity()
    }

    fun read(bytes: ByteArray, start: Int, count: Int, position: Long): Int = localStorage {
        input.channel.read(ByteBuffer.wrap(bytes, start, count), offset + position)
    }

    fun close() { try { input.close() } catch (_: IOException) {} finally { providerRead?.close() } }
}

private inline fun <T> localStorage(action: () -> T): T = try {
    action()
} catch (error: LocalDownloadUnavailable) {
    throw error
} catch (cancelled: OperationCanceledException) {
    throw cancelled
} catch (_: Exception) {
    // File/provider exceptions can contain local paths and account identifiers.
    throw LocalDownloadUnavailable()
}

private fun openDownload(context: Context, value: String, folderUri: String?,
                         profileId: String, contentId: String): OpenDownload = localStorage {
    val uri = Uri.parse(value)
    when (uri.scheme) {
        "file" -> {
            if (folderUri != null || !Regex("[A-Za-z0-9_-]{1,128}").matches(profileId) ||
                !Regex("[A-Za-z0-9_-]{1,128}").matches(contentId) || !uri.authority.isNullOrEmpty() ||
                uri.query != null || uri.fragment != null) throw LocalDownloadUnavailable()
            val downloads = File(File(context.applicationInfo.dataDir).canonicalFile, "app_flutter/downloads")
            val owner = if (profileId == "default") downloads else File(downloads, "profiles/$profileId")
            val file = File(uri.path ?: throw LocalDownloadUnavailable()).canonicalFile
            if (owner.canonicalFile != owner.absoluteFile || file.parentFile?.canonicalFile != owner.canonicalFile ||
                file.name !in listOf("$contentId.webm", "$contentId.mp4", "$contentId.m4a", "$contentId.mp3", "$contentId.ogg") || !file.isFile)
                throw LocalDownloadUnavailable()
            val fd = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
            val input = ParcelFileDescriptor.AutoCloseInputStream(fd)
            try {
                val original = Os.fstat(input.fd)
                OpenDownload(input, 0, original.st_size) {
                    val current = Os.stat(file.path)
                    if (current.st_dev != original.st_dev || current.st_ino != original.st_ino)
                        throw LocalDownloadUnavailable()
                }
            } catch (error: Exception) { input.close(); throw error }
        }
        "content" -> openDocument(context, uri, folderUri ?: throw LocalDownloadUnavailable())
        else -> throw LocalDownloadUnavailable()
    }
}

private fun requireDocumentGrant(context: Context, uri: Uri, folderValue: String, signal: CancellationSignal?) {
    if (folderValue == SharedMusicDownload.COLLECTION) {
        if (SharedMusicDownload.pending(context, uri, signal) != false) throw LocalDownloadUnavailable()
        return
    }
    val folder = Uri.parse(folderValue)
    if (uri.scheme != "content" || folder.scheme != "content" ||
        !DocumentsContract.isTreeUri(uri) || !DocumentsContract.isTreeUri(folder) ||
        !DocumentsContract.isDocumentUri(context, uri) || uri.authority != folder.authority ||
        DocumentsContract.getTreeDocumentId(uri) != DocumentsContract.getTreeDocumentId(folder))
        throw LocalDownloadUnavailable()
    val tree = DocumentsContract.buildTreeDocumentUri(folder.authority, DocumentsContract.getTreeDocumentId(folder))
    if (context.contentResolver.persistedUriPermissions.none { it.uri == tree && it.isReadPermission })
        throw LocalDownloadUnavailable()
}

private fun openDocument(
    context: Context, uri: Uri, folder: String, signal: CancellationSignal? = null,
): OpenDownload = openDocument(context, uri, signal) { requireDocumentGrant(context, uri, folder, signal) }

private fun openDocument(
    context: Context, uri: Uri, signal: CancellationSignal?, checkLocation: () -> Unit,
): OpenDownload = localStorage {
    checkLocation()
    val providerRead = signal?.let { ProviderRead.open(context, uri, it) }
    val asset = providerRead?.asset ?: context.contentResolver.openAssetFileDescriptor(uri, "r")
        ?: throw LocalDownloadUnavailable()
    val input = try { asset.createInputStream() } catch (error: Exception) {
        if (providerRead == null) asset.close() else providerRead.close()
        throw error
    }
    try {
        val length = if (asset.declaredLength >= 0) asset.declaredLength else Os.fstat(input.fd).st_size - asset.startOffset
        if (asset.startOffset < 0 || length <= 0 || asset.startOffset > Long.MAX_VALUE - length)
            throw LocalDownloadUnavailable()
        OpenDownload(input, asset.startOffset, length, providerRead, checkLocation)
    } catch (error: Exception) {
        try { input.close() } finally { providerRead?.close() }
        throw error
    }
}

/** Storage providers can return a short read before the end of a block. */
private fun OpenDownload.readBlock(buffer: ByteArray, position: Long, admit: () -> Unit): Int {
    val size = minOf(buffer.size.toLong(), length - position).toInt()
    var copied = 0
    while (copied < size) {
        admit()
        if (Thread.currentThread().isInterrupted) throw LocalDownloadUnavailable()
        val count = read(buffer, copied, size - copied, position + copied)
        if (count <= 0) throw LocalDownloadUnavailable()
        copied += count
    }
    return size
}

private fun hashDownload(handle: OpenDownload, blockHashes: MutableList<ByteArray>? = null, admit: () -> Unit): String {
    val digest = MessageDigest.getInstance("SHA-256")
    val blockDigest = blockHashes?.let { MessageDigest.getInstance("SHA-256") }
    if (blockHashes != null && handle.length > Int.MAX_VALUE.toLong() * DOWNLOAD_BLOCK_BYTES) throw LocalDownloadUnavailable()
    val buffer = ByteArray(DOWNLOAD_BLOCK_BYTES)
    var position = 0L
    while (position < handle.length) {
        val count = handle.readBlock(buffer, position, admit)
        digest.update(buffer, 0, count)
        if (blockDigest != null) {
            blockDigest.update(buffer, 0, count)
            blockHashes?.add(blockDigest.digest())
        }
        position += count
    }
    handle.checkCurrent()
    return digest.digest().toByteString().hex()
}

/** Opaque handle identity for local comparisons. Contains no file paths or account information. */
data class LocalStorageFileIdentity(val identity: String, val byteLength: Long)

/** Completion proof for an owned document or shared music file. */
object DownloadDocumentIntegrity {
    fun probe(
        context: Context, uri: String, folderUri: String?, profileId: String, contentId: String,
        expectedSha256: String? = null,
    ): LocalStorageFileIdentity {
        val handle = openDownload(context, uri, folderUri, profileId, contentId)
        return try {
            val identity = handle.identity()
            if (expectedSha256 != null && hashDownload(handle) {} != expectedSha256) throw LocalDownloadUnavailable()
            identity
        } finally {
            handle.close()
        }
    }

    /** Reads only the verified descriptor and checks its ownership and identity again afterward. */
    fun <T> readVerifiedFile(
        context: Context, uri: String, folderUri: String?, profileId: String, contentId: String,
        expectedIdentity: String?, expectedLength: Long?, read: (FileDescriptor, Long, Long) -> T,
    ): Pair<LocalStorageFileIdentity, T> {
        val handle = openDownload(context, uri, folderUri, profileId, contentId)
        return try {
            val identity = handle.identity()
            if ((expectedIdentity != null && identity.identity != expectedIdentity) ||
                (expectedLength != null && identity.byteLength != expectedLength)) throw LocalDownloadUnavailable()
            val data = read(handle.fileDescriptor, handle.offset, handle.length)
            handle.checkCurrent()
            identity to data
        } finally {
            handle.close()
        }
    }

    fun probeDocument(
        context: Context, uri: Uri, folderUri: String, signal: CancellationSignal?,
    ): LocalStorageFileIdentity {
        val handle = openDocument(context, uri, folderUri, signal)
        return try { handle.identity() } finally { handle.close() }
    }

    /** The caller must have verified this URI belongs to the approved current device scan. */
    fun probeIndexedDocument(context: Context, uri: Uri, signal: CancellationSignal): LocalStorageFileIdentity {
        val handle = openDocument(context, uri, signal) {}
        return try { handle.identity() } finally { handle.close() }
    }

    @JvmStatic
    @JvmOverloads
    fun inspect(context: Context, uri: String, folderUri: String, transfer: CancellableDocumentTransfer? = null): Map<String, Any> =
        inspect(context, uri, folderUri, transfer?.signal) { transfer?.checkCurrent() }

    internal fun inspect(
        context: Context, uri: String, folderUri: String, signal: CancellationSignal?, admit: () -> Unit,
    ): Map<String, Any> {
        val handle = openDocument(context, Uri.parse(uri), folderUri, signal)
        return try {
            val digest = hashDownload(handle, admit = admit)
            mapOf("byteLength" to handle.length, "sha256" to digest)
        } finally { handle.close() }
    }
}
