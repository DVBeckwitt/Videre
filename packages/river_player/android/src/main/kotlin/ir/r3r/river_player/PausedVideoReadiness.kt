package ir.r3r.river_player

import androidx.media3.common.TrackSelectionParameters

/** Readiness belongs to the real output surface of this one prepared source. */
internal class PausedVideoReadiness {
    private var configuredSource = false
    private var output: Any? = null
    private var renderedOutput: Any? = null
    private var preparing = false

    val hasOutput: Boolean get() = output != null
    val hasRenderedFrame: Boolean get() = renderedOutput != null && renderedOutput === output

    fun configureSource() {
        configuredSource = true
    }

    fun attachOutput(surface: Any?) {
        if (output !== surface) {
            output = surface
            renderedOutput = null
        }
    }

    /** Only dispatch Media3 prepare once the source and real output are available. */
    fun beginPreparation(): Boolean {
        if (preparing || !configuredSource || !hasOutput) return false
        preparing = true
        return true
    }

    fun recordRenderedFrame() {
        if (preparing) renderedOutput = output
    }
}

/** During a manual-quality preview, keep the requested height until selected playback advances. */
internal class PausedDashHeightFloor(normal: TrackSelectionParameters, private val height: Int) {
    private val previousMinWidth = normal.minVideoWidth
    private val previousMinHeight = normal.minVideoHeight
    private var exactHeightAvailable = true

    /** Preserve the ordinary lower-rendition fallback if this source lacks the requested height. */
    fun allowNormalFallback(supportedHeights: List<Int>): Boolean {
        if (!exactHeightAvailable || supportedHeights.isEmpty() || height in supportedHeights) return false
        exactHeightAvailable = false
        return true
    }

    fun acceptsDecodedHeight(decodedHeight: Int): Boolean =
        decodedHeight > 0 && (if (exactHeightAvailable) decodedHeight == height else decodedHeight <= height)

    fun select(
        parameters: TrackSelectionParameters,
        declaredHeights: List<Int> = emptyList(),
    ): TrackSelectionParameters {
        // A validated inline MPD already describes all available pixel sizes.
        // If it lacks an exact manual height, start with ordinary adaptive
        // parameters immediately instead of selecting twice during loading.
        allowNormalFallback(declaredHeights)
        return if (exactHeightAvailable) {
            parameters.buildUpon().setMinVideoSize(previousMinWidth, height).build()
        } else parameters
    }

    fun restore(parameters: TrackSelectionParameters): TrackSelectionParameters =
        parameters.buildUpon().setMinVideoSize(previousMinWidth, previousMinHeight).build()
}
