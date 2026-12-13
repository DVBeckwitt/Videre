package com.github.dvbeckwitt.videre.proxy

import android.content.Context
import android.content.ContentProviderClient
import android.content.res.AssetFileDescriptor
import android.net.Uri
import android.os.CancellationSignal
import android.os.OperationCanceledException
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.system.StructPollfd
import java.io.FileDescriptor
import java.io.Closeable
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.util.concurrent.Executor
import java.util.concurrent.atomic.AtomicBoolean

/** One provider request. Only its worker owns/closes the descriptors. */
class CancellableDocumentTransfer {
    val signal = CancellationSignal()
    private val cancelled = AtomicBoolean()
    private var worker: Thread? = null

    fun checkCurrent() {
        if (cancelled.get()) throw OperationCanceledException()
    }

    fun cancel(background: Executor) {
        if (!cancelled.compareAndSet(false, true)) return
        // Cancellation may itself call into the provider over Binder.
        background.execute {
            synchronized(this) { worker?.interrupt() }
            signal.cancel()
        }
    }

    fun <T> run(action: () -> T): T {
        synchronized(this) {
            checkCurrent()
            worker = Thread.currentThread()
        }
        try {
            return action().also { checkCurrent() }
        } finally {
            synchronized(this) {
                worker = null
                if (cancelled.get()) Thread.interrupted()
            }
        }
    }

    fun write(context: Context, uri: Uri, source: InputStream) {
        checkCurrent()
        val asset = context.contentResolver.openAssetFileDescriptor(uri, "wt", signal) ?: throw IOException()
        asset.use { write(it, source) }
    }

    fun read(context: Context, uri: Uri, openDestination: () -> OutputStream) {
        checkCurrent()
        ProviderRead.open(context, uri, signal).use { document ->
            checkCurrent()
            openDestination().use { read(document.asset, it) }
        }
    }

    internal fun write(asset: AssetFileDescriptor, source: InputStream) {
        checkCurrent()
        asset.createOutputStream().use { output ->
            copy(source, output, pipePoll(asset.fileDescriptor, OsConstants.POLLOUT), writing = true)
        }
    }

    internal fun read(asset: AssetFileDescriptor, destination: OutputStream) {
        checkCurrent()
        asset.createInputStream().use { input ->
            copy(input, destination, pipePoll(asset.fileDescriptor, OsConstants.POLLIN), writing = false)
        }
    }

    private fun pipePoll(descriptor: FileDescriptor, event: Int): Array<StructPollfd>? =
        if (OsConstants.S_ISFIFO(Os.fstat(descriptor).st_mode)) arrayOf(StructPollfd().apply {
            fd = descriptor
            events = event.toShort()
        }) else null

    private fun awaitPipe(pipe: Array<StructPollfd>) {
        while (true) {
            checkCurrent()
            try {
                if (Os.poll(pipe, 100) > 0) return
            } catch (error: ErrnoException) {
                if (error.errno != OsConstants.EINTR) throw error
            }
        }
    }

    private fun copy(input: InputStream, output: OutputStream, pipe: Array<StructPollfd>?, writing: Boolean) {
        // A pipe with POLLOUT accepts a PIPE_BUF-sized write without waiting
        // for the provider to drain a large buffer. A stalled peer can then
        // be cancelled without touching an fd currently used by another thread.
        val buffer = ByteArray(if (pipe != null && writing) 4096 else 64 * 1024)
        while (true) {
            checkCurrent()
            if (pipe != null && !writing) awaitPipe(pipe)
            val count = input.read(buffer)
            if (count == -1) break
            checkCurrent()
            if (pipe != null && writing) awaitPipe(pipe)
            output.write(buffer, 0, count)
        }
        checkCurrent()
        output.flush()
    }
}

/** ContentResolver's read path requests a typed wildcard; DocumentsProvider
 * delegates that wildcard to an open without the caller's CancellationSignal.
 * Ask the provider for the owned document directly and retain its client until close.
 */
internal class ProviderRead private constructor(
    val asset: AssetFileDescriptor,
    private val client: ContentProviderClient,
) : Closeable {
    override fun close() { try { asset.close() } finally { client.close() } }

    companion object {
        fun open(context: Context, uri: Uri, signal: CancellationSignal): ProviderRead {
            signal.throwIfCanceled()
            val client = context.contentResolver.acquireContentProviderClient(uri) ?: throw IOException()
            try {
                val asset = client.openAssetFile(uri, "r", signal) ?: throw IOException()
                return ProviderRead(asset, client)
            } catch (failure: Throwable) {
                client.close()
                throw failure
            }
        }
    }
}
