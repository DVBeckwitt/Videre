package ir.r3r.river_player

import kotlin.math.abs
import kotlin.math.max

/** Determines whether Android's timestamp advances at the rate Media3 will extrapolate. */
internal class WatchTimestampValidation(private val sampleRate: Int) {
    private var anchorNs = 0L
    private var anchorFrames = 0L
    private var lastNs = 0L
    private var lastFrames = 0L
    private var lastUpdateObservedNs = 0L
    private var speed = 0f
    private var route = 0
    private var underruns = 0
    private var trusted = false
    private var suspect = false
    private var rejected = false

    fun reset() {
        rejected = false
        unavailable()
    }

    fun unavailable() {
        trusted = false
        suspect = false
        anchorNs = 0L
        lastNs = 0L
    }

    fun accepts(
        positionFrames: Long, timestampNs: Long, speed: Float, routeId: Int, underruns: Int,
        observedNs: Long
    ): Boolean {
        if (speed != this.speed || routeId != route || underruns != this.underruns) {
            reset()
            this.speed = speed
            route = routeId
            this.underruns = underruns
        }
        if (rejected || timestampNs <= 0L || !speed.isFinite() || speed <= 0f) return false
        val frames = positionFrames and FRAME_MASK
        if (lastNs == timestampNs && lastFrames == frames) {
            return trusted && observedNs - lastUpdateObservedNs < MIN_WINDOW_NS
        }
        lastUpdateObservedNs = observedNs
        if (lastNs != 0L && (timestampNs <= lastNs || ((frames - lastFrames) and FRAME_MASK) > FRAME_MASK / 2)) {
            unavailable()
        }
        val stationary = lastNs != 0L && lastFrames == frames
        if (anchorNs == 0L || stationary && timestampNs > lastNs) {
            anchorNs = timestampNs
            anchorFrames = frames
            trusted = false
            suspect = false
        }
        lastFrames = frames
        lastNs = timestampNs
        if (stationary) return false
        val elapsedNs = timestampNs - anchorNs
        val windowNs = if (suspect) CONFIRMATION_WINDOW_NS else MIN_WINDOW_NS
        if (elapsedNs < windowNs) return trusted
        val elapsedFrames = (frames - anchorFrames) and FRAME_MASK
        val expectedFrames = elapsedNs * (sampleRate * speed.toDouble() / 1_000_000_000)
        // Allow 15 ms of observation jitter. At Media3's 10 s poll interval, 1.5% allows 150 ms drift.
        val tolerance = max(sampleRate * speed.toDouble() * 0.015, expectedFrames * 0.015)
        val drift = abs(elapsedFrames - expectedFrames) > tolerance
        rejected = suspect && drift
        suspect = drift
        trusted = !drift
        anchorNs = timestampNs
        anchorFrames = frames
        return trusted
    }

    private companion object {
        const val MIN_WINDOW_NS = 250_000_000L
        const val CONFIRMATION_WINDOW_NS = 1_000_000_000L
        const val FRAME_MASK = 0xffff_ffffL
    }
}
