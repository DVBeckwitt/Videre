package dev.videre.smoke.ffmpeg;

import android.app.Activity;
import android.app.Instrumentation;
import android.content.Context;
import android.os.Bundle;
import android.util.Log;

import java.io.DataInputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.lang.reflect.Method;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.util.List;

/** Exercise the actual FFmpegKit Java and JNI runtime shipped inside the installed APK. */
public final class MediaProbe extends Instrumentation {
    private static final String VIDERE = "com.github.dvbeckwitt.videre";
    private static final String KIT = "com.antonkarpenko.ffmpegkit.";
    private static final int RATE = 48000;

    @Override public void onCreate(Bundle arguments) {
        super.onCreate(arguments);
        start();
    }

    @Override public void onStart() {
        Bundle evidence = new Bundle();
        try {
            Context fixture = getTargetContext();
            Context app = fixture.createPackageContext(VIDERE,
                    Context.CONTEXT_INCLUDE_CODE | Context.CONTEXT_IGNORE_SECURITY);
            ClassLoader loader = app.getClassLoader();
            Class<?> ffmpeg = Class.forName(KIT + "FFmpegKit", true, loader);
            Class<?> ffprobe = Class.forName(KIT + "FFprobeKit", true, loader);
            require(ffmpeg.getClassLoader() == loader && ffprobe.getClassLoader() == loader,
                    "The installed target did not supply FFmpegKit and FFprobeKit.");
            Method execute = ffmpeg.getMethod("executeWithArguments", String[].class);
            Method inspect = ffprobe.getMethod("getMediaInformation", String.class);

            File dir = fixture.getCacheDir();
            File wav = new File(dir, "reference.wav");
            writeTone(wav);
            evidence.putString("apk_path", app.getApplicationInfo().sourceDir);
            evidence.putString("reference", "48000 Hz mono, 1 second, 440 Hz tone");
            for (String[] format : new String[][] {
                    {"mp3", "libmp3lame", "mp3"}, {"opus", "libopus", "opus"}, {"m4a", "aac", "aac"}}) {
                File encoded = new File(dir, "converted." + format[0]);
                run(execute, "-hide_banner", "-loglevel", "error", "-y", "-i", wav.getPath(),
                        "-map", "0:a:0", "-c:a", format[1], "-b:a", "96k", encoded.getPath());
                require(encoded.length() > 128, "Empty " + format[0] + " output");

                Object session = inspect.invoke(null, encoded.getPath());
                verifySession(session);
                Object info = get(session, "getMediaInformation");
                List<?> streams = (List<?>) get(info, "getStreams");
                require(streams.size() == 1, "Expected one audio stream: " + format[0]);
                Object stream = streams.get(0);
                require("audio".equals(get(stream, "getType")) && format[2].equals(get(stream, "getCodec")),
                        "Incorrect codec or stream type: " + format[0]);
                double seconds = Double.parseDouble((String) get(info, "getDuration"));
                require(seconds >= 0.95 && seconds <= 1.10, "Invalid encoded duration: " + seconds);
                require("48000".equals(get(stream, "getSampleRate")), "Incorrect encoded sample rate");

                File pcm = new File(dir, "decoded.pcm");
                run(execute, "-hide_banner", "-loglevel", "error", "-y", "-i", encoded.getPath(),
                        "-map", "0:a:0", "-ac", "1", "-ar", "48000", "-f", "s16le", pcm.getPath());
                int cycles = verifyDecodedTone(pcm);
                evidence.putString(format[0], format[1] + " -> " + format[2] + ", " + seconds
                        + " s, " + encoded.length() + " bytes, decoded cycles=" + cycles);
            }
            evidence.putString("videre_ffmpeg", "PASS");
            finish(Activity.RESULT_OK, evidence);
        } catch (Throwable failure) {
            evidence.putString("videre_ffmpeg", "FAIL");
            evidence.putString("codec_error", Log.getStackTraceString(failure));
            finish(Activity.RESULT_CANCELED, evidence);
        }
    }

    private static void run(Method execute, String... args) throws Exception {
        Object session = execute.invoke(null, (Object) args);
        verifySession(session);
    }

    private static Object get(Object value, String method) throws Exception {
        return value.getClass().getMethod(method).invoke(value);
    }

    private static void verifySession(Object session) throws Exception {
        Object result = get(session, "getReturnCode");
        if (result == null || !Integer.valueOf(0).equals(get(result, "getValue"))) {
            throw new IllegalStateException("FFmpegKit failed: " + get(session, "getFailStackTrace")
                    + " " + get(session, "getOutput"));
        }
    }

    private static void writeTone(File wav) throws Exception {
        ByteBuffer bytes = ByteBuffer.allocate(44 + RATE * 2).order(ByteOrder.LITTLE_ENDIAN);
        bytes.put("RIFF".getBytes(StandardCharsets.US_ASCII)).putInt(36 + RATE * 2);
        bytes.put("WAVEfmt ".getBytes(StandardCharsets.US_ASCII)).putInt(16);
        bytes.putShort((short) 1).putShort((short) 1).putInt(RATE).putInt(RATE * 2);
        bytes.putShort((short) 2).putShort((short) 16);
        bytes.put("data".getBytes(StandardCharsets.US_ASCII)).putInt(RATE * 2);
        for (int i = 0; i < RATE; i++) {
            bytes.putShort((short) Math.round(10000 * Math.sin(2 * Math.PI * i * 440 / RATE)));
        }
        try (FileOutputStream out = new FileOutputStream(wav)) { out.write(bytes.array()); }
    }

    private static int verifyDecodedTone(File pcm) throws Exception {
        long length = pcm.length();
        require(length % 2 == 0 && length >= RATE * 1.9 && length <= RATE * 2.2,
                "Invalid decoded PCM size: " + length);
        byte[] bytes = new byte[(int) length];
        try (DataInputStream in = new DataInputStream(new FileInputStream(pcm))) { in.readFully(bytes); }
        ByteBuffer samples = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN);
        int cycles = 0;
        boolean below = false;
        long squareSum = 0;
        while (samples.hasRemaining()) {
            int sample = samples.getShort();
            squareSum += (long) sample * sample;
            if (sample < -1000) {
                below = true;
            } else if (sample > 1000 && below) {
                cycles++;
                below = false;
            }
        }
        double rms = Math.sqrt((double) squareSum / (length / 2));
        require(rms >= 5000 && rms <= 9000 && cycles >= 430 && cycles <= 450,
                "Decoded signal differs from reference: " + rms + " RMS, " + cycles + " cycles");
        return cycles;
    }

    private static void require(boolean condition, String message) {
        if (!condition) throw new IllegalStateException(message);
    }
}
