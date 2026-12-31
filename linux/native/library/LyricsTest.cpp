#include "FileRevision.h"
#include "LocalLyrics.h"
#include "MusicMetadata.h"

#include <QCoreApplication>
#include <QFile>
#include <QTemporaryDir>
#include <QtEndian>
#include <stdexcept>

using namespace videre::library;

namespace {

void check(bool ok, const char *message) {
    if (!ok)
        throw std::runtime_error(message);
}

void save(const QString &path, const QByteArray &bytes) {
    QFile file(path);
    check(file.open(QIODevice::WriteOnly) && file.write(bytes) == bytes.size(), "write local fixture");
}

QByteArray utf16(const QString &text, bool littleEndian) {
    QByteArray data = littleEndian ? QByteArray("\xff\xfe") : QByteArray("\xfe\xff");
    data.resize(text.size() * 2 + 2);
    if (littleEndian)
        qToLittleEndian<quint16>(text.utf16(), text.size(), data.data() + 2);
    else
        qToBigEndian<quint16>(text.utf16(), text.size(), data.data() + 2);
    return data;
}

void verifyWord(const LyricLine &line, int index, qint64 time, const QString &word) {
    check(index >= 0 && index < line.words.size(), "word exists");
    const auto &highlight = line.words.at(index);
    check(highlight.startMs == time && line.text.mid(highlight.offset, highlight.length) == word,
          "word timing and UTF-16 text span");
}

void lrc() {
    const auto text = QString::fromUtf8("[ti:Example]\n[offset:+100]\n"
                                        "[00:01.20][00:03.20]<00:01.20>One <00:01.500>𝄞two\n[00:00.02]Zero");
    auto lines = parseTimedLyrics(text, "lrc");
    check(lines.size() == 3 && lines.at(0).startMs == 0 && lines.at(1).startMs == 1100 &&
              lines.at(2).startMs == 3100,
          "LRC offsets, repeated timestamps and ordering");
    verifyWord(lines[1], 0, 1100, "One");
    verifyWord(lines[1], 1, 1400, QString::fromUtf8("𝄞two"));
    verifyWord(lines[2], 1, 3400, QString::fromUtf8("𝄞two"));
    lines = parseTimedLyrics("[00:01.5]<00:02.1>A <00:01.7>B", "lrc");
    check(lines.size() == 1 && lines.first().text == "A B" && lines.first().words.isEmpty(),
          "invalid word order falls back to line timing");
    check(parseTimedLyrics("[offset:300]\n[offset:1]\n[00:02.0]Ambiguous", "lrc").isEmpty(),
          "reject conflicting offsets");
    check(parseTimedLyrics("[00:62.0]Bad", "lrc").isEmpty(), "reject invalid seconds");
    check(parseTimedLyrics(QString("[00:01]").repeated(3000) + QString(10000, 'A'), "lrc").isEmpty(),
          "cap repeated lyric expansion");
    check(parseTimedLyrics(QString("[00:01]x\n").repeated(3001), "lrc").isEmpty(), "cap lyric lines");
    check(parseTimedLyrics(QString(maxLyricLength + 1, 'A'), "lrc").isEmpty(), "cap input text");
    check(parseTimedLyrics("[00:00]a" + QString(QChar::Null) + 'b', "lrc").isEmpty(), "reject NUL");
}

void subtitles() {
    auto cues = parseTimedLyrics("2\n00:00:03.125 --> 00:00:04.999 X1:1 X2:2 Y1:1 Y2:2\n"
                                 "<font color=\"blue\">Second</font>\n\n1\n00:00:01,000 --> 00:00:02,000\n"
                                 "<b>First</b><br/>line\n<i>continued</i>\n",
                                 "srt");
    check(cues.size() == 2 && cues[0].text == "First\nline\ncontinued" && cues[1].text == "Second" &&
              cues[0].startMs == 1000 && cues[0].endMs == 2000 && cues[1].startMs == 3125 &&
              cues[1].endMs == 4999,
          "SRT timestamps, sorting and formatting");
    check(parseTimedLyrics("00:00:09,000 --> 00:00:01,000\nNegative", "srt").isEmpty(), "SRT duration");
    check(parseTimedLyrics("00:00:00,000 --> 00:00:01,000\nOne\n\nbad", "srt").isEmpty(),
          "malformed SRT tail");
}

void ttml() {
    const QString data = R"(<tt xmlns="http://www.w3.org/ns/ttml" xml:lang="en"
        xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
        <head><metadata><ttm:agent xml:id="s"><ttm:name>Speaker</ttm:name></ttm:agent></metadata></head>
        <body begin="1s"><div begin="500ms">
          <p begin="1.25s" dur="2s" ttm:agent="s"><span begin="0s">Hello</span>
            <span begin="0.25s">world</span><br/>again<span ttm:role="x-translation">Bonjour</span></p>
          <p begin="1.25s" ttm:role="translation" xml:lang="it">Ciao</p>
        </div></body></tt>)";
    const auto cues = parseTimedLyrics(data, "ttml");
    check(cues.size() == 1 && cues[0].text == "Hello world\nagain" && cues[0].voice == "Speaker" &&
              cues[0].language == "en" && cues[0].startMs == 2750 && cues[0].endMs == 4750,
          "TTML relative timing, speaker and language");
    check(cues[0].translations == QStringList({"Bonjour", "Ciao"}), "TTML inline and separate translations");
    verifyWord(cues[0], 0, 2750, "Hello");
    verifyWord(cues[0], 1, 3000, "world");
    const auto apple = parseTimedLyrics(R"(<tt xmlns:it="http://itunes.apple.com/lyric-ttml-extensions">
        <body><p begin="2.25" end="4.5"><span begin="2.5">Absolute</span></p></body></tt>)",
                                        "ttml");
    check(apple.size() == 1 && apple[0].startMs == 2250 && apple[0].endMs == 4500,
          "absolute Apple TTML timing");
    verifyWord(apple[0], 0, 2500, "Absolute");
    for (const auto &xml :
         {"<!DOCTYPE tt><tt><body><p begin='1s'>X</p></body></tt>",
          "<tt><body><p begin='2s' end='1s'>X</p></body></tt>", "<tt><body><p begin='1s'>X</p>",
          "<tt><body><p begin='1s' timeContainer='seq'>X</p></body></tt>",
          "<tt><body><p begin='999h'>X</p></body></tt>"}) {
        check(parseTimedLyrics(xml, "ttml").isEmpty(), "reject unsafe or malformed TTML");
    }
}

void sidecars(const QTemporaryDir &dir) {
    const auto path = dir.filePath("01. Local #1.mp3");
    const auto stem = dir.filePath("01. Local #1");
    const auto silence = (QByteArray::fromHex("fffb9000") + QByteArray(413, '\0')).repeated(40);
    save(path, silence);
    auto track = readMetadata(path);
    check(track.has_value() && localLyrics(*track).text.isEmpty(), "MP3 without lyrics");
    check(writeEmbeddedLyrics(*track, "[00:02.0]Embedded"), "write generated USLT");
    track = readMetadata(path);
    check(track.has_value(), "read generated MP3");
    const auto embedded = localLyrics(*track);
    check(embedded.lines.size() == 1 && embedded.lines.first().startMs == 2000 &&
              embedded.lines.first().text == "Embedded",
          "embedded lyrics fallback");

    save(stem + ".lrc", "Stem");
    save(path + ".LRC", utf16(QString::fromUtf8("[00:00.5]Étoile\r\n"), true));
    auto result = localLyrics(*track);
    check(result.source == "01. Local #1.mp3.LRC" && result.lines.size() == 1 &&
              result.lines.first().text == QString::fromUtf8("Étoile"),
          "full name precedes stem and UTF-16LE");
    save(path + ".srt", utf16("1\r\n00:00:01,000 --> 00:00:02,000\r\nSubtitle", false));
    result = localLyrics(*track);
    check(result.lines.size() == 1 && result.lines[0].text == "Subtitle" && result.lines[0].endMs == 2000,
          "UTF-16BE subtitle and CRLF");
    save(path + ".ttml", "<tt><body><p begin='1s'>Timed</p></body></tt>");
    result = localLyrics(*track);
    check(result.lines.size() == 1 && result.lines[0].text == "Timed", "TTML priority");
    save(path + ".ttml", "<tt>");
    save(path + ".srt", "broken");
    save(path + ".lrc", "Ambiguous");
    check(localLyrics(*track).text == "Stem", "skip duplicate case variants and malformed candidates");
    save(stem + ".ogg", "second audio");
    check(localLyrics(*track).text == embedded.text, "avoid shared stem when audio names collide");
    check(QFile::remove(path + ".LRC") && QFile::remove(path + ".lrc"), "remove exact candidates");
    check(QFile::link(stem + ".lrc", path + ".lrc"), "make linked sidecar");
    check(localLyrics(*track).text == embedded.text, "reject linked lyric file");
    check(QFile::remove(path + ".lrc"), "remove link");
    save(path + ".lrc", QByteArray(maxLyricLength + 1, 'a'));
    check(localLyrics(*track).text == embedded.text, "oversized sidecar falls back to embedded lyrics");
    save(path + ".lrc", QByteArray("\xff\xfe\0", 3));
    check(localLyrics(*track).text == embedded.text, "truncated Unicode falls back to embedded lyrics");
    auto cue = *track;
    cue.cueStartUs = 100000;
    check(!localLyrics(cue).error.isEmpty(), "avoid exposing unrelated lyrics for a virtual track");
    cue.cueEndUs = 600000;
    cue.cuePath = stem + ".cue";
    save(cue.cuePath, "FILE \"01. Local #1.mp3\" MP3\nTRACK 01 AUDIO\nINDEX 01 00:00:08\n");
    cue.cueRevision = fileRevision(cue.cuePath);
    save(path + ".lrc", "[00:00]Before\n[00:00.25]<00:00.25>In <00:00.4>clip\n[00:00.6]After\n");
    const auto segment = localLyrics(cue);
    check(segment.lines.size() == 1 && segment.lines[0].startMs == 150 &&
              segment.lines[0].text == "In clip" && segment.lines[0].words[1].startMs == 300 &&
              segment.text == "[00:00.150]In clip",
          "CUE-relative line and word timing");
    save(cue.cuePath, "changed CUE");
    check(!localLyrics(cue).error.isEmpty(), "reject stale CUE lyrics");
    save(path, "changed audio");
    result = localLyrics(*track);
    check(!result.error.isEmpty() && result.text.isEmpty() && result.lines.isEmpty(),
          "reject stale metadata");
}

void invalidWordOrder() {
    const auto lines = parseTimedLyrics(R"(<tt><body><p begin="1s"><span begin="2s">A</span>
        <span begin="1s">B</span></p></body></tt>)",
                                        "ttml");
    check(lines.size() == 1 && lines[0].text == "A B" && lines[0].words.isEmpty(),
          "descending TTML word times must preserve only line timing");
}

}

int main(int argc, char **argv) {
    QCoreApplication app(argc, argv);
    QTemporaryDir dir;
    try {
        check(dir.isValid(), "temporary directory");
        lrc();
        subtitles();
        ttml();
        sidecars(dir);
        invalidWordOrder();
    } catch (const std::exception &failure) {
        fprintf(stderr, "Local lyrics: %s\n", failure.what());
        return 1;
    }
    return 0;
}
