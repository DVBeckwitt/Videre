package com.github.dvbeckwitt.videre.proxy

import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Mono PCM16 WAV. Omit the pitch to keep the zero-filled samples silent. */
internal fun pcmWav(seconds: Int, pitchAtSecond: ((Int) -> Int)? = null): ByteArray {
    val rate = 8000
    val frames = seconds * rate
    val length = frames * 2
    return ByteBuffer.allocate(44 + length).order(ByteOrder.LITTLE_ENDIAN).apply {
        put("RIFF".toByteArray()).putInt(36 + length).put("WAVEfmt ".toByteArray())
        putInt(16).putShort(1).putShort(1).putInt(rate).putInt(rate * 2)
        putShort(2).putShort(16).put("data".toByteArray()).putInt(length)
        if (pitchAtSecond != null) {
            repeat(frames) { frame ->
                val period = rate / pitchAtSecond(frame / rate)
                putShort(if (frame % period < period / 2) 4096 else -4096)
            }
        }
    }.array()
}
