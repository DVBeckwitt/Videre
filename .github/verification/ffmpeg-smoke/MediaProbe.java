package dev.videre.smoke.ffmpeg;

import android.app.Activity;
import android.app.Instrumentation;
import android.content.Context;
import android.os.Bundle;
import android.util.Log;

import org.json.JSONObject;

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
            evidence.putString("video_mux", verifyVideoMux(execute, inspect, dir));
            evidence.putString("sponsor_audio", verifySponsorTrim(execute, inspect, dir, wav));
            evidence.putString("videre_ffmpeg", "PASS");
            finish(Activity.RESULT_OK, evidence);
        } catch (Throwable failure) {
            evidence.putString("videre_ffmpeg", "FAIL");
            evidence.putString("codec_error", Log.getStackTraceString(failure));
            finish(Activity.RESULT_CANCELED, evidence);
        }
    }

    private static String verifyVideoMux(Method execute, Method inspect, File dir) throws Exception {
        File video = new File(dir, "video-only.mp4");
        File audio = new File(dir, "converted.m4a");
        File caption = new File(dir, "caption.vtt");
        File chapter = new File(dir, "chapters.ffmetadata");
        File muxed = new File(dir, "download.mp4");
        File decodedCaption = new File(dir, "download-caption.vtt");

        run(execute, "-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i",
                "color=c=blue:s=32x32:r=10:d=1", "-c:v", "mpeg4", "-an", video.getPath());
        writeText(caption, "WEBVTT\n\n00:00:00.100 --> 00:00:00.700\nVidere regression cue\n");
        writeText(chapter, ";FFMETADATA1\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND=500\n"
                + "title=Opening\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=500\nEND=1000\ntitle=Closing\n");

        // The app copies video and audio, maps FFMetadata chapters, and converts captions to mov_text for MP4.
        run(execute, "-hide_banner", "-loglevel", "error", "-y",
                "-i", video.getPath(), "-i", audio.getPath(), "-i", caption.getPath(),
                "-f", "ffmetadata", "-i", chapter.getPath(), "-map", "0:v:0", "-map", "1:a:0",
                "-map", "2:s:0", "-c:s", "mov_text", "-metadata:s:s:0", "title=Fixture captions",
                "-metadata:s:s:0", "language=eng", "-map_chapters", "3", "-c:v", "copy",
                "-c:a", "copy", muxed.getPath());

        Object info = probe(inspect, muxed);
        List<?> streams = (List<?>) get(info, "getStreams");
        require(streams.size() >= 3, "Missing video, audio or subtitle stream");
        requireStream(streams.get(0), "video", "mpeg4");
        requireStream(streams.get(1), "audio", "aac");
        requireStream(streams.get(2), "subtitle", "mov_text");
        JSONObject captionTags = (JSONObject) get(streams.get(2), "getTags");
        require("eng".equals(captionTags.optString("language")), "Caption language metadata was lost");
        // MP4 may expose its separate chapter track as a data stream.
        for (int i = 3; i < streams.size(); i++) {
            require("data".equals(get(streams.get(i), "getType")), "Unexpected additional MP4 stream");
        }

        double seconds = Double.parseDouble((String) get(info, "getDuration"));
        require(Math.abs(seconds - 1.0) <= 0.10, "Invalid muxed video duration: " + seconds);
        List<?> chapters = (List<?>) get(info, "getChapters");
        require(chapters.size() == 2, "Expected two muxed chapters");
        requireChapter(chapters.get(0), "Opening", 0.0, 0.5);
        requireChapter(chapters.get(1), "Closing", 0.5, 1.0);
        run(execute, "-hide_banner", "-loglevel", "error", "-y", "-i", muxed.getPath(),
                "-map", "0:s:0", "-f", "webvtt", decodedCaption.getPath());
        require(readText(decodedCaption).contains("Videre regression cue"), "Caption text was lost");
        return "MPEG-4 video + AAC audio + mov_text subtitle, cue retained, 2 verified chapters";
    }

    private static String verifySponsorTrim(Method execute, Method inspect, File dir, File wav)
            throws Exception {
        File cut = new File(dir, "trimmed-sponsor.m4a");
        File pcm = new File(dir, "trimmed-sponsor.pcm");
        String filter = "[0:a:0]asetpts=PTS-STARTPTS,asplit=2[part0][part1];"
                + "[part0]atrim=start=0.000000:end=0.200000,asetpts=PTS-STARTPTS[keep0];"
                + "[part1]atrim=start=0.600000:end=1.000000,asetpts=PTS-STARTPTS[keep1];"
                + "[keep0][keep1]concat=n=2:v=0:a=1[edited]";
        // Keep two spans and re-encode, as the app does when a SponsorBlock edit is requested.
        run(execute, "-hide_banner", "-loglevel", "error", "-y", "-protocol_whitelist", "file",
                "-f", "wav", "-i", wav.getPath(), "-filter_complex", filter, "-map", "[edited]",
                "-c:a", "aac", "-b:a", "96k", "-map_metadata", "-1", "-map_metadata:s", "-1",
                "-map_chapters", "-1", "-f", "ipod", cut.getPath());
        Object info = probe(inspect, cut);
        List<?> streams = (List<?>) get(info, "getStreams");
        require(streams.size() == 1, "Expected one edited audio stream");
        requireStream(streams.get(0), "audio", "aac");
        double seconds = Double.parseDouble((String) get(info, "getDuration"));
        require(Math.abs(seconds - 0.6) <= 0.035, "Invalid trimmed audio duration: " + seconds);
        run(execute, "-hide_banner", "-loglevel", "error", "-y", "-i", cut.getPath(),
                "-map", "0:a:0", "-ac", "1", "-ar", "48000", "-f", "s16le", pcm.getPath());
        require(pcm.length() % 2 == 0, "Non-integral output sample count");
        long samples = pcm.length() / 2;
        require(Math.abs(samples - RATE * 3L / 5) <= 1024,
                "Unexpected sample count after the trim and join: " + samples);
        return "trim and join retained " + seconds + " seconds and decoded to " + samples + " samples";
    }

    private static Object probe(Method inspect, File file) throws Exception {
        Object session = inspect.invoke(null, file.getPath());
        verifySession(session);
        return get(session, "getMediaInformation");
    }

    private static void requireStream(Object stream, String kind, String codec) throws Exception {
        require(kind.equals(get(stream, "getType")) && codec.equals(get(stream, "getCodec")),
                "Unexpected " + kind + " stream, wanted codec " + codec);
    }

    private static void requireChapter(Object chapter, String title, double start, double end)
            throws Exception {
        JSONObject tags = (JSONObject) get(chapter, "getTags");
        require(title.equals(tags.optString("title")), "Chapter title was lost: " + title);
        double startTime = Double.parseDouble((String) get(chapter, "getStartTime"));
        double endTime = Double.parseDouble((String) get(chapter, "getEndTime"));
        require(Math.abs(startTime - start) <= 0.005 && Math.abs(endTime - end) <= 0.005,
                "Unexpected chapter bounds: " + title + " " + startTime + "-" + endTime);
    }

    private static void writeText(File file, String text) throws Exception {
        try (FileOutputStream out = new FileOutputStream(file)) {
            out.write(text.getBytes(StandardCharsets.UTF_8));
        }
    }

    private static String readText(File file) throws Exception {
        require(file.length() > 0 && file.length() < 4096, "Unexpected fixture text length");
        byte[] text = new byte[(int) file.length()];
        try (DataInputStream in = new DataInputStream(new FileInputStream(file))) {
            in.readFully(text);
        }
        return new String(text, StandardCharsets.UTF_8);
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
