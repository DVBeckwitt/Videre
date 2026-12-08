package ir.r3r.river_player

/** The selected rewind position keeps moving independently of decoded frames. */
internal class RewindHoldClock(
    startMs: Long,
    private val rate: Double,
    private val startedAtNanos: Long,
) {
    private val startUs = startMs * 1_000L

    fun positionUs(nowNanos: Long): Long {
        val elapsedNanos = (nowNanos - startedAtNanos).coerceAtLeast(0L)
        return (startUs - (elapsedNanos * rate / 1_000).toLong()).coerceAtLeast(0L)
    }

    fun positionMs(nowNanos: Long): Long = positionUs(nowNanos) / 1_000L

    fun settlePositionMs(nowNanos: Long, lastFrameMs: Long?, commitTarget: Boolean): Long? =
        if (commitTarget) positionMs(nowNanos) else lastFrameMs
}
