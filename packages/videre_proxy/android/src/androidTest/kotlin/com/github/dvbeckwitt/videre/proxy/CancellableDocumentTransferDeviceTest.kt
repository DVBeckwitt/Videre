package com.github.dvbeckwitt.videre.proxy

import android.content.Intent
import android.content.res.AssetFileDescriptor
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.provider.DocumentsContract
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.UUID
import java.util.concurrent.Callable
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import org.junit.After
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class CancellableDocumentTransferDeviceTest {
    private val worker = Executors.newSingleThreadExecutor()
    private val canceller = Executors.newSingleThreadExecutor()
    private val operation = CancellableDocumentTransfer()

    @After fun closeWorkers() {
        worker.shutdownNow()
        canceller.shutdownNow()
    }

    @Test fun cancelsEmptyReadPipeWhilePeerKeepsItOpen() {
        val (readFd, writeFd) = ParcelFileDescriptor.createPipe()
        ParcelFileDescriptor.AutoCloseOutputStream(writeFd).use { peer ->
            peer.write(42)
            val received = CountDownLatch(1)
            val result = worker.submit {
                AssetFileDescriptor(readFd, 0, -1).use { asset ->
                    operation.run {
                        operation.read(asset, object : ByteArrayOutputStream() {
                            override fun write(bytes: ByteArray, offset: Int, length: Int) {
                                super.write(bytes, offset, length)
                                received.countDown()
                            }
                        })
                    }
                }
            }
            assertTrue(received.await(3, TimeUnit.SECONDS))
            operation.cancel(canceller)
            assertThrows(ExecutionException::class.java) { result.get(3, TimeUnit.SECONDS) }
            assertFalse(readFd.fileDescriptor.valid())
        }
    }

    @Test fun cancelsFullWritePipeWhilePeerKeepsItOpen() {
        val (readFd, writeFd) = ParcelFileDescriptor.createPipe()
        ParcelFileDescriptor.AutoCloseInputStream(readFd).use { peer ->
            val result = worker.submit {
                AssetFileDescriptor(writeFd, 0, -1).use { asset ->
                    operation.run { operation.write(asset, ByteArrayInputStream(ByteArray(2 * 1024 * 1024) { 42 })) }
                }
            }
            assertEquals(42, peer.read())
            operation.cancel(canceller)
            assertThrows(ExecutionException::class.java) { result.get(3, TimeUnit.SECONDS) }
            assertFalse(writeFd.fileDescriptor.valid())
            // An interrupted job on this pool must not poison a subsequent job.
            assertTrue(worker.submit(Callable { CancellableDocumentTransfer().run {
                !Thread.currentThread().isInterrupted
            } }).get(3, TimeUnit.SECONDS))
        }
    }

    @Test fun cooperativeProviderCancelsDuringOpen() = stalledOpen(ignoreCancel = false)

    @Test fun uncooperativeProviderRetainsOwnershipUntilOpenReturns() = stalledOpen(ignoreCancel = true)

    @Test fun cancellationReachesVerificationProvider() = stalledOpen(ignoreCancel = false, verify = true)

    @Test fun cancellationBeforeWorkerRegistrationNeverOpensProvider() {
        operation.cancel(canceller)
        val result = worker.submit { operation.run { fail("Cancelled work ran") } }
        val error = assertThrows(ExecutionException::class.java) { result.get(3, TimeUnit.SECONDS) }
        assertTrue(error.cause is android.os.OperationCanceledException)
    }

    @Test fun cancellationDoesNotAcknowledgeWhileResourceCloseIsBlocked() = stalledCleanup(flush = false)
    @Test fun cancellationDoesNotAcknowledgeWhileFlushIsBlocked() = stalledCleanup(flush = true)

    @Test fun cancellationDuringFingerprintReadCannotReturnCompletionProof() =
        stalledOpen(ignoreCancel = true, verify = true, betweenBlocks = true)

    private fun stalledCleanup(flush: Boolean) {
        val closing = CountDownLatch(1)
        val release = CountDownLatch(1)
        val (readFd, writeFd) = ParcelFileDescriptor.createPipe()
        ParcelFileDescriptor.AutoCloseOutputStream(writeFd).use { it.write(42) }
        try {
            val result = worker.submit {
                operation.run {
                    AssetFileDescriptor(readFd, 0, -1).use { asset ->
                        object : ByteArrayOutputStream() {
                            private fun waitForRelease() {
                                closing.countDown()
                                while (true) {
                                    try {
                                        if (release.await(3, TimeUnit.SECONDS)) break
                                        throw AssertionError("timed out waiting to release test close")
                                    } catch (_: InterruptedException) {
                                        // Simulate a provider that ignores cancellation during close.
                                    }
                                }
                            }
                            override fun close() { if (!flush) waitForRelease(); super.close() }
                            override fun flush() { if (flush) waitForRelease(); super.flush() }
                        }.use { operation.read(asset, it) }
                    }
                }
            }
            assertTrue(closing.await(3, TimeUnit.SECONDS))
            operation.cancel(canceller)
            assertThrows(java.util.concurrent.TimeoutException::class.java) { result.get(200, TimeUnit.MILLISECONDS) }
            release.countDown()
            assertThrows(ExecutionException::class.java) { result.get(3, TimeUnit.SECONDS) }
        } finally { release.countDown() }
    }

    private fun stalledOpen(ignoreCancel: Boolean, verify: Boolean = false, betweenBlocks: Boolean = false) {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        check(context.packageName != "com.github.dvbeckwitt.videre")
        val folder = File(context.filesDir, "rendition-provider").apply { mkdirs() }
        val prefix = if (betweenBlocks) "fingerprint-" else if (ignoreCancel) "ignore-cancel-" else "wait-open-"
        val document = File(folder, "$prefix${UUID.randomUUID()}.webm").apply {
            writeBytes(if (betweenBlocks) ByteArray(256 * 1024) { 42 } else byteArrayOf(1))
        }
        val started = File(folder, document.name + ".started")
        val release = File(folder, document.name + ".release")
        val tree = DocumentsContract.buildTreeDocumentUri("${context.packageName}.saved-downloads", "root")
        val uri = DocumentsContract.buildDocumentUriUsingTree(tree, document.name)
        val grant = Intent.FLAG_GRANT_READ_URI_PERMISSION
        context.grantUriPermission(context.packageName, tree,
            grant or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or Intent.FLAG_GRANT_PREFIX_URI_PERMISSION)
        context.contentResolver.takePersistableUriPermission(tree, grant)
        try {
            val result = worker.submit { operation.run {
                when {
                    betweenBlocks -> {
                        var reads = 0
                        DownloadDocumentIntegrity.inspect(context, uri.toString(), tree.toString(), operation.signal) {
                            if (++reads == 2) {
                                // One block has been read and hashed. Hold the next read until explicitly released.
                                started.createNewFile()
                                val deadline = SystemClock.elapsedRealtime() + 5000
                                while (!release.exists() && SystemClock.elapsedRealtime() < deadline) SystemClock.sleep(10)
                            }
                            operation.checkCurrent()
                        }
                    }
                    verify -> DownloadDocumentIntegrity.inspect(context, uri.toString(), tree.toString(), operation)
                    else -> operation.read(context, uri) { ByteArrayOutputStream() }
                }
            } }
            val deadline = SystemClock.elapsedRealtime() + 3000
            while (!started.exists() && SystemClock.elapsedRealtime() < deadline) SystemClock.sleep(10)
            assertTrue("provider reached the selected stall", started.exists())
            operation.cancel(canceller)
            if (ignoreCancel) {
                assertThrows(java.util.concurrent.TimeoutException::class.java) { result.get(200, TimeUnit.MILLISECONDS) }
                release.createNewFile()
            }
            val error = assertThrows(ExecutionException::class.java) { result.get(3, TimeUnit.SECONDS) }
            if (betweenBlocks) assertTrue(error.cause is android.os.OperationCanceledException)
        } finally {
            release.createNewFile()
            worker.shutdown()
            worker.awaitTermination(3, TimeUnit.SECONDS)
            context.contentResolver.releasePersistableUriPermission(tree, grant)
            context.revokeUriPermission(tree, grant)
            listOf(document, started, release).forEach { it.delete() }
        }
    }
}
