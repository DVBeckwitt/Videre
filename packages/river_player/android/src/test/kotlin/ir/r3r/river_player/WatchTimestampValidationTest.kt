package ir.r3r.river_player

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class WatchTimestampValidationTest {
    private val validation = WatchTimestampValidation(48_000)

    private fun sample(
        ms: Int,
        frames: Long,
        speed: Float = 1f,
        route: Int = 7,
        underruns: Int = 0,
        observedMs: Int = ms
    ) = validation.accepts(frames, 1_000_000_000L + ms * 1_000_000L, speed, route, underruns,
        1_000_000_000L + observedMs * 1_000_000L)

    @Test
    fun healthyNativeRatesAreAcceptedAfterEnoughAudioHasPlayed() {
        for (rate in listOf(0.5f, 1f, 2f, 6f, 8f)) {
            validation.reset()
            assertFalse(sample(0, 48_000L, rate))
            assertFalse(sample(15, 48_000L + (15 * 48 * rate).toLong(), rate))
            for (ms in 100..1900 step 100) {
                sample(ms, 48_000L + (ms * 48 * rate).toLong(), rate)
            }
            assertTrue(sample(2000, 48_000L + (2000 * 48 * rate).toLong(), rate))
        }
    }

    @Test
    fun aHealthyClockCanRecoverAtMedia3sSlowPollingInterval() {
        assertFalse(sample(0, 0L))
        assertFalse(sample(500, 20_000L))
        assertTrue(sample(10_500, 500_000L))
        assertTrue(sample(20_500, 980_000L))
    }

    @Test
    fun repeatedCopiesOfOneTimestampCannotValidateAClock() {
        repeat(10) { assertFalse(sample(0, 48_000L)) }
        assertFalse(sample(10, 48_480L))
    }

    @Test
    fun aTrustedRepeatedTimestampRemainsUsableWhileNewPlaybackDataIsPending() {
        for (ms in 0..1900 step 100) sample(ms, 48_000L + ms * 48)
        assertTrue(sample(2000, 144_000L))
        repeat(5) { assertTrue(sample(2000, 144_000L, observedMs = 2000 + it * 20)) }
        assertFalse(sample(2000, 144_000L, observedMs = 2299))
        assertTrue(sample(2300, 158_400L))
    }

    @Test
    fun rejectsAnIsolatedFrameJumpInsideTheTrustedWindow() {
        assertFalse(sample(0, 48_000L))
        assertTrue(sample(250, 60_000L))
        assertFalse(sample(260, 60_480L + 48L * 100))
        assertFalse(sample(260, 60_480L + 48L * 100, observedMs = 265))
        assertTrue(sample(270, 60_960L))
        assertTrue(sample(10_270, 540_960L))
    }

    @Test
    fun trustedSamplesAllowOrdinaryJitterAtDifferentPlaybackRates() {
        for (speed in listOf(0.5f, 1f, 2f, 6f, 8f)) {
            validation.reset()
            assertFalse(sample(0, 48_000L, speed))
            assertTrue(sample(250, 48_000L + (265 * 48 * speed).toLong(), speed))
            assertTrue(sample(290, 48_000L + (276 * 48 * speed).toLong(), speed))
            assertFalse(sample(300, 48_000L + (390 * 48 * speed).toLong(), speed))
            assertTrue(sample(330, 48_000L + (330 * 48 * speed).toLong(), speed))
        }
    }

    @Test
    fun sustainedFivePercentDriftAcrossSlowAndFastPollingIsRejected() {
        for (ms in 0..1900 step 100) sample(ms, 48_000L + ms * 48)
        assertTrue(sample(2000, 144_000L))
        assertFalse(sample(12_000, 600_000L))
        for (ms in 12_010..18_000 step 10) {
            sample(ms, 600_000L + (ms - 12_000) * 456L / 10)
        }
        assertFalse(sample(18_010, 874_056L))
        for (ms in 18_020..22_000 step 10) {
            assertFalse(sample(ms, 874_056L + (ms - 18_010) * 48))
        }
    }

    @Test
    fun sustainedDriftStaysRejectedWhenLaterFramesAdvanceAtTheExpectedRate() {
        for (ms in 0..2000 step 100) {
            sample(ms, 48_000L + ms * 40)
        }
        assertFalse(sample(2100, 132_000L))
        for (ms in 2200..4000 step 100) {
            assertFalse(sample(ms, 132_000L + (ms - 2100) * 48))
        }
    }

    @Test
    fun driftAtSlowPollingCadenceIsConfirmedDuringFastPollingAndStaysRejected() {
        for (ms in 0..1900 step 100) sample(ms, 48_000L + ms * 48)
        assertTrue(sample(2000, 144_000L))
        assertFalse(sample(12_000, 544_000L))
        for (ms in 12_010..14_000 step 10) {
            sample(ms, 544_000L + (ms - 12_000) * 40)
        }
        assertFalse(sample(14_010, 624_400L))
        for (ms in 14_020..16_000 step 10) {
            assertFalse(sample(ms, 624_400L + (ms - 14_010) * 48))
        }
    }

    @Test
    fun oneSuspectWindowFollowedByHealthyAdvancementCanRecover() {
        for (ms in 0..1900 step 100) sample(ms, 48_000L + ms * 48)
        assertTrue(sample(2000, 144_000L))
        assertFalse(sample(12_000, 544_000L))
        for (ms in 12_010..14_000 step 10) {
            sample(ms, 544_000L + (ms - 12_000) * 48)
        }
        assertTrue(sample(14_010, 640_480L))
    }

    @Test
    fun bothSampleTimeAndFramePositionMustAdvanceToValidate() {
        for (ms in 0..1500 step 100) assertFalse(sample(ms, 48_000L))
        validation.reset()
        for (step in 0..15) assertFalse(sample(0, 48_000L + step * 4800L))
    }

    @Test
    fun aRegressingTimestampIsNotUsedAndLaterHealthySamplesRecover() {
        for (ms in 0..1900 step 100) sample(ms, 48_000L + ms * 48)
        assertTrue(sample(2000, 144_000L))
        assertFalse(sample(1500, 120_000L))
        for (ms in 2100..4000 step 100) sample(ms, 48_000L + ms * 48)
        assertTrue(sample(4100, 244_800L))
    }

    @Test
    fun seekOrResumeStartsANewClockWithAnIndependentFrameOrigin() {
        for (ms in 0..2000 step 100) sample(ms, 48_000L + ms * 40)
        assertFalse(sample(2100, 132_000L))
        validation.reset()
        assertFalse(sample(4000, 1200L))
        for (ms in 4100..5900 step 100) sample(ms, 1200L + (ms - 4000) * 48)
        assertTrue(sample(6000, 97_200L))
    }

    @Test
    fun rateRouteAndUnderrunChangesEachRetireThePreviousDriftDecision() {
        for (transition in 0..2) {
            validation.reset()
            for (ms in 0..2000 step 100) sample(ms, 48_000L + ms * 40)
            assertFalse(sample(2100, 132_000L))
            val speed = if (transition == 0) 2f else 1f
            val route = if (transition == 1) 8 else 7
            val underruns = if (transition == 2) 1 else 0
            assertFalse(sample(2200, 136_000L, speed, route, underruns))
            for (ms in 2300..4100 step 100) {
                val frame = 136_000L + ((ms - 2200) * 48 * speed).toLong()
                sample(ms, frame, speed, route, underruns)
            }
            val lastFrame = 136_000L + (2000 * 48 * speed).toLong()
            assertTrue(sample(4200, lastFrame, speed, route, underruns))
        }
    }

    @Test
    fun unsigned32BitRolloverDoesNotPermanentlyRejectAHealthyClock() {
        val start = 0x1_0000_0000L - 72_000
        for (ms in 0..3000 step 100) {
            sample(ms, (start + 48L * ms) and 0xffff_ffffL)
        }
        assertTrue(sample(3100, (start + 48L * 3100) and 0xffff_ffffL))
    }
}
