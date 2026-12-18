package ir.r3r.river_player

import android.graphics.SurfaceTexture
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLExt
import android.opengl.EGLSurface
import android.opengl.GLES11Ext.GL_TEXTURE_EXTERNAL_OES
import android.opengl.GLES20 as GL
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.Log
import android.view.Surface
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.ArrayDeque
import kotlin.math.ceil
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

/** Keeps previously decoded frames without changing the stream or asking the decoder to seek. */
internal class ReverseVideoFrames(
    private val output: Surface,
    private val outputTexture: SurfaceTexture,
    private val onReady: (Surface) -> Unit,
    private val onFailure: () -> Unit,
) {
    private val main = Handler(Looper.getMainLooper())
    private val thread = HandlerThread("Videre video frames").apply { start() }
    private val handler = Handler(thread.looper)
    private val timestamps = FrameTimestamps()
    private val renderer = Renderer()
    private val closeCallbacks = mutableListOf<() -> Unit>()
    private var released = false
    @Volatile private var closed = false
    @Volatile private var failed = false
    @Volatile private var reversing = false
    @Volatile private var reverseGeneration = 0L
    @Volatile private var requestedPositionMs = 0L
    @Volatile private var history: HistoryRange? = null
    @Volatile var captureEnabled = true

    @Volatile var reverseFramePositionMs: Long? = null
        private set

    val historyRangeMs: LongRange?
        get() = history?.milliseconds

    init {
        runOnRenderer {
            renderer.initialize()
            val input = checkNotNull(renderer.inputSurface)
            main.post { if (!closed && !failed) onReady(input) }
        }
    }

    /** Called by the Media3 playback thread before it queues a codec output buffer. */
    fun onVideoFrame(presentationTimeUs: Long, releaseTimeNs: Long) {
        if (captureEnabled && !closed && !failed && presentationTimeUs >= 0 && releaseTimeNs > 0) {
            timestamps.offer(releaseTimeNs, presentationTimeUs)
        }
    }

    fun resize(width: Int, height: Int) {
        if (width > 0 && height > 0) runOnRenderer { renderer.resize(width, height) }
    }

    @Synchronized
    fun beginReverse(positionMs: Long): Boolean {
        val available = history ?: return false
        val positionUs = positionMs * 1_000
        if (closed || failed || reversing || positionUs <= available.firstUs ||
            positionUs - available.lastUs > MAX_START_GAP_US ||
            available.lastUs - available.firstUs < MIN_FRAME_SPACING_US
        ) {
            return false
        }
        reverseGeneration++
        reverseFramePositionMs = null
        reversing = true
        return true
    }

    private val reverseFrame = Runnable {
        val generation = reverseGeneration
        processFrame { if (reversing) renderer.drawReverse(requestedPositionMs, generation) }
    }

    fun renderReverse(positionMs: Long) {
        if (!reversing || closed || failed) return
        requestedPositionMs = positionMs
        handler.removeCallbacks(reverseFrame)
        handler.post(reverseFrame)
    }

    @Synchronized
    fun finishReverse() {
        reversing = false
        reverseFramePositionMs = null
        handler.removeCallbacks(reverseFrame)
    }

    @Synchronized
    private fun reportReverseFrame(generation: Long, positionMs: Long) {
        if (reversing && generation == reverseGeneration) reverseFramePositionMs = positionMs
    }

    fun clearHistory() {
        timestamps.clear()
        // Invalidate availability before the playback thread is told to seek.
        history = null
        runOnRenderer { renderer.clearFrames() }
    }

    /** Prepares an independent input without displacing the frames being shown. */
    fun beginBackfill(onReady: (StagedFrames) -> Unit, onFailure: () -> Unit) {
        val posted = handler.post { renderer.requestStaging(onReady, onFailure) }
        if (!posted) main.post(onFailure)
    }

    /** Transfers a completed backfill after its decoder has released the input. */
    fun adoptBackfill(staging: StagedFrames): Boolean {
        val complete = staging.preparedHistory ?: return false
        if (closed || failed || staging.disposed) return false
        history = complete
        runOnRenderer { renderer.adopt(staging) }
        return true
    }

    @Synchronized
    fun close(onClosed: (() -> Unit)? = null) {
        if (onClosed != null) {
            if (released) main.post(onClosed) else closeCallbacks.add(onClosed)
        }
        if (closed) return
        closed = true
        finishReverse()
        timestamps.clear()
        handler.post {
            try {
                renderer.release()
            } finally {
                thread.quit()
                main.post { reportClose() }
            }
        }
    }

    private fun reportClose() {
        val callbacks = synchronized(this) {
            released = true
            closeCallbacks.toList().also { closeCallbacks.clear() }
        }
        callbacks.forEach { it() }
    }

    private fun runOnRenderer(block: () -> Unit) {
        if (!closed && !failed) handler.post { processFrame(block) }
    }

    private fun processFrame(block: () -> Unit) {
        if (closed || failed) return
        try {
            block()
        } catch (error: RuntimeException) {
            failed = true
            history = null
            Log.w(TAG, "Video frame history is unavailable.", error)
            main.post { if (!closed) onFailure() }
        }
    }

    private inner class Renderer {
        private var display: EGLDisplay = EGL14.EGL_NO_DISPLAY
        private var context: EGLContext = EGL14.EGL_NO_CONTEXT
        private var window: EGLSurface = EGL14.EGL_NO_SURFACE
        private var inputTexture: SurfaceTexture? = null
        var inputSurface: Surface? = null
            private set
        private var externalTexture = 0
        private var framebuffer = 0
        private var externalProgram: DrawProgram? = null
        private var textureProgram: DrawProgram? = null
        private var cacheWidth = 0
        private var cacheHeight = 0
        private var frameLimit = 0
        private var lastDisplayed: Long? = null
        private val frames = ArrayDeque<Frame>()
        private val unusedTextures = ArrayDeque<Int>()
        private var staging: StagedFrames? = null
        private var nextStaging: (() -> Unit)? = null
        private val outputWidth = IntArray(1)
        private val outputHeight = IntArray(1)
        private val transform = FloatArray(16)

        fun initialize() {
            display = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
            check(display != EGL14.EGL_NO_DISPLAY && EGL14.eglInitialize(display, null, 0, null, 0))
            val choices = arrayOfNulls<EGLConfig>(1)
            val count = IntArray(1)
            val attributes = intArrayOf(
                EGL14.EGL_SURFACE_TYPE, EGL14.EGL_WINDOW_BIT,
                EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT,
                EGL14.EGL_RED_SIZE, 8,
                EGL14.EGL_GREEN_SIZE, 8,
                EGL14.EGL_BLUE_SIZE, 8,
                EGL14.EGL_NONE,
            )
            check(EGL14.eglChooseConfig(display, attributes, 0, choices, 0, 1, count, 0) && count[0] > 0)
            val config = checkNotNull(choices[0])
            context = EGL14.eglCreateContext(
                display, config, EGL14.EGL_NO_CONTEXT, intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE), 0,
            )
            check(context != EGL14.EGL_NO_CONTEXT)
            window = EGL14.eglCreateWindowSurface(display, config, output, intArrayOf(EGL14.EGL_NONE), 0)
            check(window != EGL14.EGL_NO_SURFACE && EGL14.eglMakeCurrent(display, window, window, context))
            EGL14.eglSwapInterval(display, 0)
            val id = IntArray(1)
            GL.glGenFramebuffers(1, id, 0)
            framebuffer = id[0]
            externalTexture = newTexture(GL_TEXTURE_EXTERNAL_OES)
            externalProgram = DrawProgram(GL_TEXTURE_EXTERNAL_OES)
            textureProgram = DrawProgram(GL.GL_TEXTURE_2D)
            val texture = SurfaceTexture(externalTexture)
            inputTexture = texture
            inputSurface = Surface(texture)
            texture.setOnFrameAvailableListener({ processFrame { drawForward(texture) } }, handler)
        }

        fun resize(width: Int, height: Int) {
            outputTexture.setDefaultBufferSize(width, height)
            val scale = min(1.0, min(MAX_CACHE_SIDE.toDouble() / maxOf(width, height),
                sqrt(MAX_CACHE_PIXELS / (width.toDouble() * height))))
            val nextWidth = (width * scale).roundToInt().coerceAtLeast(1)
            val nextHeight = (height * scale).roundToInt().coerceAtLeast(1)
            if (cacheWidth != nextWidth || cacheHeight != nextHeight) {
                deleteFrames()
                cacheWidth = nextWidth
                cacheHeight = nextHeight
                frameLimit = min(MAX_FRAMES, MAX_CACHE_BYTES / (cacheWidth * cacheHeight * CACHE_PIXEL_BYTES))
            }
        }

        private fun drawForward(texture: SurfaceTexture) {
            texture.updateTexImage()
            val presentationUs = timestamps.take(texture.timestamp)
            if (reversing) return
            texture.getTransformMatrix(transform)
            if (captureEnabled && presentationUs != null && frameLimit > 0) saveFrame(presentationUs)
            GL.glBindFramebuffer(GL.GL_FRAMEBUFFER, 0)
            setOutputViewport()
            checkNotNull(externalProgram).draw(externalTexture, transform)
            swap()
            lastDisplayed = null
        }

        private fun saveFrame(positionUs: Long) {
            val previousUs = frames.peekLast()?.positionUs
            if (previousUs != null) {
                val distance = positionUs - previousUs
                if (distance < 0 || distance > MAX_HISTORY_GAP_US) clearFrames()
                else if (distance < MIN_FRAME_SPACING_US) return
            }

            while (frames.size >= frameLimit ||
                frames.peekFirst()?.let { positionUs - it.positionUs > MAX_HISTORY_US } == true
            ) {
                unusedTextures.addLast(frames.removeFirst().texture)
            }
            val texture = unusedTextures.pollFirst() ?: allocateFrame(cacheWidth, cacheHeight)
            copyFrame(externalTexture, transform, texture, cacheWidth, cacheHeight)
            frames.addLast(Frame(positionUs, texture))
            history = HistoryRange(frames.first.positionUs, positionUs)
        }

        private fun copyFrame(input: Int, matrix: FloatArray, texture: Int, width: Int, height: Int) {
            GL.glBindFramebuffer(GL.GL_FRAMEBUFFER, framebuffer)
            GL.glFramebufferTexture2D(GL.GL_FRAMEBUFFER, GL.GL_COLOR_ATTACHMENT0, GL.GL_TEXTURE_2D, texture, 0)
            check(GL.glCheckFramebufferStatus(GL.GL_FRAMEBUFFER) == GL.GL_FRAMEBUFFER_COMPLETE)
            GL.glViewport(0, 0, width, height)
            checkNotNull(externalProgram).draw(input, matrix)
        }

        fun requestStaging(onReady: (StagedFrames) -> Unit, onFailure: () -> Unit) {
            if (!closed && !failed && staging != null) {
                // The decoder releases its input asynchronously. Only the newest
                // hold can still need this slot once the old input is disposed.
                nextStaging = { requestStaging(onReady, onFailure) }
                return
            }
            val stage = if (closed || failed || cacheWidth <= 0) null else try {
                createStaging(onFailure)
            } catch (error: RuntimeException) {
                Log.w(TAG, "Could not allocate a reverse video input.", error)
                null
            }
            main.post {
                if (!closed && !failed && stage != null) onReady(stage) else onFailure()
            }
        }

        private fun createStaging(onFailure: () -> Unit): StagedFrames {
            val external = newTexture(GL_TEXTURE_EXTERNAL_OES)
            val texture = SurfaceTexture(external)
            val stage = StagedFrames(texture, external, cacheWidth, cacheHeight)
            staging = stage
            texture.setOnFrameAvailableListener({
                if (!closed && !failed && !stage.disposed) {
                    try {
                        saveStagedFrame(stage)
                    } catch (error: RuntimeException) {
                        Log.w(TAG, "Could not copy a backfilled video frame.", error)
                        stage.disposed = true
                        main.post(onFailure)
                    }
                }
            }, handler)
            return stage
        }

        private fun saveStagedFrame(stage: StagedFrames) {
            stage.texture.updateTexImage()
            val positionUs = stage.pendingPosition() ?: return
            val previous = stage.frames.peekLast()?.positionUs
            if (previous == null || positionUs - previous >= MIN_FRAME_SPACING_US) {
                if (previous != null && positionUs - previous > MAX_HISTORY_GAP_US) deleteStagedFrames(stage)
                val texture = if (stage.frames.size == stage.frameLimit) {
                    stage.frames.removeFirst().texture
                } else {
                    allocateFrame(stage.width, stage.height)
                }
                stage.texture.getTransformMatrix(transform)
                copyFrame(stage.externalTexture, transform, texture, stage.width, stage.height)
                stage.frames.addLast(Frame(positionUs, texture))
            }
            stage.didConsumeFrame()
            stage.completeIfReady()
        }

        fun adopt(stage: StagedFrames) {
            if (staging !== stage || stage.disposed) return
            deleteFrames(resetHistory = false)
            frames.addAll(stage.frames)
            stage.frames.clear()
            cacheWidth = stage.width
            cacheHeight = stage.height
            frameLimit = min(MAX_FRAMES, MAX_CACHE_BYTES / (cacheWidth * cacheHeight * CACHE_PIXEL_BYTES))
            history = stage.preparedHistory
            disposeStaging(stage)
        }

        fun disposeStaging(stage: StagedFrames) {
            if (staging !== stage) return
            staging = null
            stage.disposed = true
            stage.texture.setOnFrameAvailableListener(null)
            stage.surface.release()
            stage.texture.release()
            deleteStagedFrames(stage)
            GL.glDeleteTextures(1, intArrayOf(stage.externalTexture), 0)
            val pending = nextStaging
            nextStaging = null
            pending?.invoke()
        }

        private fun deleteStagedFrames(stage: StagedFrames) {
            val ids = stage.frames.map { it.texture }.toIntArray()
            GL.glDeleteTextures(ids.size, ids, 0)
            stage.frames.clear()
        }

        fun drawReverse(positionMs: Long, generation: Long) {
            val first = frames.peekFirst() ?: return
            val targetUs = positionMs * 1_000
            // Use the same frame for a given media timestamp in either direction.
            val frame = frames.descendingIterator().asSequence().firstOrNull { it.positionUs <= targetUs } ?: first
            if (lastDisplayed != frame.positionUs) {
                GL.glBindFramebuffer(GL.GL_FRAMEBUFFER, 0)
                setOutputViewport()
                checkNotNull(textureProgram).draw(frame.texture, IDENTITY_MATRIX)
                swap()
                lastDisplayed = frame.positionUs
            }
            val shownPosition = if (frame === first && positionMs == 0L && frame.positionUs <= FIRST_FRAME_TOLERANCE_US) {
                0L
            } else {
                frame.positionUs / 1_000
            }
            reportReverseFrame(generation, shownPosition)
        }

        private fun setOutputViewport() {
            check(EGL14.eglQuerySurface(display, window, EGL14.EGL_WIDTH, outputWidth, 0) &&
                EGL14.eglQuerySurface(display, window, EGL14.EGL_HEIGHT, outputHeight, 0))
            GL.glViewport(0, 0, outputWidth[0], outputHeight[0])
        }

        private fun swap() {
            EGLExt.eglPresentationTimeANDROID(display, window, System.nanoTime())
            check(EGL14.eglSwapBuffers(display, window))
        }

        fun clearFrames(resetHistory: Boolean = true) {
            while (frames.isNotEmpty()) unusedTextures.addLast(frames.removeFirst().texture)
            if (resetHistory) history = null
            lastDisplayed = null
        }

        private fun deleteFrames(resetHistory: Boolean = true) {
            clearFrames(resetHistory)
            if (unusedTextures.isNotEmpty()) {
                val ids = unusedTextures.toIntArray()
                GL.glDeleteTextures(ids.size, ids, 0)
                unusedTextures.clear()
            }
        }

        fun release() {
            inputTexture?.setOnFrameAvailableListener(null)
            inputSurface?.release()
            inputTexture?.release()
            if (display == EGL14.EGL_NO_DISPLAY) return
            if (context != EGL14.EGL_NO_CONTEXT && window != EGL14.EGL_NO_SURFACE) {
                staging?.let { disposeStaging(it) }
                deleteFrames()
                GL.glDeleteFramebuffers(1, intArrayOf(framebuffer), 0)
                GL.glDeleteTextures(1, intArrayOf(externalTexture), 0)
                externalProgram?.release()
                textureProgram?.release()
            }
            EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
            if (window != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(display, window)
            if (context != EGL14.EGL_NO_CONTEXT) EGL14.eglDestroyContext(display, context)
            EGL14.eglReleaseThread()
            EGL14.eglTerminate(display)
        }
    }

    private class DrawProgram(private val target: Int) {
        private val vertices = ByteBuffer.allocateDirect(16 * Float.SIZE_BYTES)
            .order(ByteOrder.nativeOrder()).asFloatBuffer().put(
                floatArrayOf(-1f, -1f, 0f, 0f, 1f, -1f, 1f, 0f, -1f, 1f, 0f, 1f, 1f, 1f, 1f, 1f),
            )
        private val program = GL.glCreateProgram()
        private val position: Int
        private val uv: Int
        private val textureMatrix: Int

        init {
            val external = target == GL_TEXTURE_EXTERNAL_OES
            val fragmentShader = if (external) "#extension GL_OES_EGL_image_external : require\n" else ""
            val sampler = if (external) "samplerExternalOES" else "sampler2D"
            val coordinatePrecision = """
                #ifdef GL_FRAGMENT_PRECISION_HIGH
                #define COORD_PRECISION highp
                #else
                #define COORD_PRECISION mediump
                #endif
            """.trimIndent() + "\n"
            val fragment = fragmentShader + coordinatePrecision + """
                precision mediump float;
                varying COORD_PRECISION vec2 imageCoordinate;
                uniform $sampler image;
                void main() { gl_FragColor = texture2D(image, imageCoordinate); }
            """.trimIndent()
            val vertex = coordinatePrecision + """
                attribute vec2 position;
                attribute vec2 uv;
                uniform mat4 textureMatrix;
                varying COORD_PRECISION vec2 imageCoordinate;
                void main() {
                    imageCoordinate = (textureMatrix * vec4(uv, 0.0, 1.0)).xy;
                    gl_Position = vec4(position, 0.0, 1.0);
                }
            """.trimIndent()
            val vertexId = shader(GL.GL_VERTEX_SHADER, vertex)
            val fragmentId = shader(GL.GL_FRAGMENT_SHADER, fragment)
            GL.glAttachShader(program, vertexId)
            GL.glAttachShader(program, fragmentId)
            GL.glLinkProgram(program)
            GL.glDeleteShader(vertexId)
            GL.glDeleteShader(fragmentId)
            val status = IntArray(1)
            GL.glGetProgramiv(program, GL.GL_LINK_STATUS, status, 0)
            check(status[0] == GL.GL_TRUE)
            position = GL.glGetAttribLocation(program, "position")
            uv = GL.glGetAttribLocation(program, "uv")
            textureMatrix = GL.glGetUniformLocation(program, "textureMatrix")
        }

        fun draw(texture: Int, matrix: FloatArray) {
            GL.glUseProgram(program)
            GL.glActiveTexture(GL.GL_TEXTURE0)
            GL.glBindTexture(target, texture)
            GL.glUniformMatrix4fv(textureMatrix, 1, false, matrix, 0)
            vertices.position(0)
            GL.glVertexAttribPointer(position, 2, GL.GL_FLOAT, false, 4 * Float.SIZE_BYTES, vertices)
            vertices.position(2)
            GL.glVertexAttribPointer(uv, 2, GL.GL_FLOAT, false, 4 * Float.SIZE_BYTES, vertices)
            GL.glEnableVertexAttribArray(position)
            GL.glEnableVertexAttribArray(uv)
            GL.glDrawArrays(GL.GL_TRIANGLE_STRIP, 0, 4)
            GL.glDisableVertexAttribArray(position)
            GL.glDisableVertexAttribArray(uv)
        }

        fun release() = GL.glDeleteProgram(program)

        private fun shader(type: Int, source: String): Int {
            val result = GL.glCreateShader(type)
            GL.glShaderSource(result, source)
            GL.glCompileShader(result)
            val status = IntArray(1)
            GL.glGetShaderiv(result, GL.GL_COMPILE_STATUS, status, 0)
            check(status[0] == GL.GL_TRUE) { GL.glGetShaderInfoLog(result) }
            return result
        }
    }

    internal inner class StagedFrames internal constructor(
        internal val texture: SurfaceTexture,
        internal val externalTexture: Int,
        internal val width: Int,
        internal val height: Int,
    ) {
        val surface = Surface(texture)
        internal val frames = ArrayDeque<Frame>()
        internal val frameLimit = min(MAX_STAGED_FRAMES, MAX_STAGED_BYTES / (width * height * CACHE_PIXEL_BYTES))
        private var pending: Long? = null
        private var accepting = true
        private var completion: ((LongRange?) -> Unit)? = null
        private val settleLastFrame = Runnable {
            // A codec released at EOS may discard its final queued buffer.
            didConsumeFrame()
            completeIfReady()
        }

        @Volatile internal var preparedHistory: HistoryRange? = null
            private set
        @Volatile internal var disposed = false

        /** Reserve the single codec buffer before rendering it to [surface]. */
        @Synchronized
        fun tryQueueFrame(positionUs: Long): Boolean {
            if (disposed || !accepting || pending != null) return false
            pending = positionUs
            return true
        }

        fun finish(onComplete: (LongRange?) -> Unit) {
            synchronized(this) { accepting = false }
            handler.post {
                if (disposed || closed || failed) {
                    main.post { onComplete(null) }
                } else {
                    completion = onComplete
                    if (pendingPosition() == null) completeIfReady()
                    else handler.postDelayed(settleLastFrame, 250L)
                }
            }
        }

        fun close() {
            disposed = true
            handler.post { renderer.disposeStaging(this) }
        }

        @Synchronized internal fun pendingPosition() = pending

        @Synchronized internal fun didConsumeFrame() {
            pending = null
        }

        internal fun completeIfReady() {
            if (pendingPosition() != null) return
            val callback = completion ?: return
            completion = null
            handler.removeCallbacks(settleLastFrame)
            val complete = if (frames.size >= 2) HistoryRange(frames.first.positionUs, frames.last.positionUs) else null
            preparedHistory = complete
            main.post { callback(if (disposed || closed || failed) null else complete?.milliseconds) }
        }
    }

    internal data class Frame(val positionUs: Long, val texture: Int)
    internal data class HistoryRange(val firstUs: Long, val lastUs: Long) {
        val milliseconds: LongRange
            get() = (if (firstUs <= FIRST_FRAME_TOLERANCE_US) 0L else ceil(firstUs / 1_000.0).toLong())..(lastUs / 1_000)
    }

    private companion object {
        const val TAG = "VidereReverseVideo"
        const val MAX_CACHE_PIXELS = 320.0 * 180
        const val MAX_CACHE_SIDE = 320
        const val MAX_CACHE_BYTES = 64 * 1024 * 1024
        const val MAX_STAGED_BYTES = 32 * 1024 * 1024
        const val CACHE_PIXEL_BYTES = 2
        const val MAX_FRAMES = 640
        const val MAX_STAGED_FRAMES = 260
        const val MAX_HISTORY_US = 20_000_000L
        const val MAX_HISTORY_GAP_US = 600_000L
        const val MIN_FRAME_SPACING_US = 25_000L
        const val MAX_START_GAP_US = 250_000L
        const val FIRST_FRAME_TOLERANCE_US = 80_000L
        val IDENTITY_MATRIX = floatArrayOf(1f, 0f, 0f, 0f, 0f, 1f, 0f, 0f, 0f, 0f, 1f, 0f, 0f, 0f, 0f, 1f)

        fun allocateFrame(width: Int, height: Int): Int = newTexture(GL.GL_TEXTURE_2D).also {
            // Rewind previews use RGB565 so a longer history fits the same GPU budget.
            GL.glTexImage2D(GL.GL_TEXTURE_2D, 0, GL.GL_RGB, width, height, 0,
                GL.GL_RGB, GL.GL_UNSIGNED_SHORT_5_6_5, null)
        }

        fun newTexture(target: Int): Int {
            val id = IntArray(1)
            GL.glGenTextures(1, id, 0)
            GL.glBindTexture(target, id[0])
            GL.glTexParameteri(target, GL.GL_TEXTURE_MIN_FILTER, GL.GL_LINEAR)
            GL.glTexParameteri(target, GL.GL_TEXTURE_MAG_FILTER, GL.GL_LINEAR)
            GL.glTexParameteri(target, GL.GL_TEXTURE_WRAP_S, GL.GL_CLAMP_TO_EDGE)
            GL.glTexParameteri(target, GL.GL_TEXTURE_WRAP_T, GL.GL_CLAMP_TO_EDGE)
            return id[0]
        }
    }
}

/** A SurfaceTexture latches the latest queued frame, including after it skipped an older buffer. */
internal class FrameTimestamps {
    private val pending = ArrayDeque<Timestamp>()

    @Synchronized
    fun offer(releaseTimeNs: Long, positionUs: Long) {
        if (pending.size >= MAX_PENDING) pending.removeFirst()
        pending.addLast(Timestamp(releaseTimeNs, positionUs))
    }

    @Synchronized
    fun take(releaseTimeNs: Long): Long? {
        val iterator = pending.iterator()
        var matched: Long? = null
        while (iterator.hasNext()) {
            val next = iterator.next()
            if (next.releaseTimeNs > releaseTimeNs) continue
            iterator.remove()
            if (next.releaseTimeNs == releaseTimeNs) matched = next.positionUs
        }
        return matched
    }

    @Synchronized
    fun clear() = pending.clear()

    private data class Timestamp(val releaseTimeNs: Long, val positionUs: Long)

    private companion object {
        const val MAX_PENDING = 16
    }
}
