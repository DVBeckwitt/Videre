#include "transcript.h"

#include <QApplication>
#include <QClipboard>
#include <QComboBox>
#include <QDialogButtonBox>
#include <QFileDialog>
#include <QLabel>
#include <QPushButton>
#include <QRegularExpression>
#include <QSaveFile>
#include <QVBoxLayout>

namespace videre::lyrics {
namespace {

QString clockText(qint64 ms, bool comma = false) {
    return QString("%1:%2:%3%4%5")
        .arg(ms / 3600000, 2, 10, QChar('0'))
        .arg(ms / 60000 % 60, 2, 10, QChar('0'))
        .arg(ms / 1000 % 60, 2, 10, QChar('0'))
        .arg(comma ? ',' : '.')
        .arg(ms % 1000, 3, 10, QChar('0'));
}

QString namePart(QString value, int length) {
    static const QRegularExpression invalid(R"([\\/:*?"<>|\x00-\x1f])");
    static const QRegularExpression prefix(R"(^[.\s]+)");
    value.replace(invalid, "_").remove(prefix).truncate(length);
    if (!value.isEmpty() && value.at(value.size() - 1).isHighSurrogate())
        value.chop(1);
    return value.trimmed();
}

class TranscriptDialog final : public QDialog {
public:
    TranscriptDialog(App &app, const MediaItem &item, const QJsonArray &lines, const QString &language)
        : QDialog(QApplication::activeWindow()), lines(lines), name(transcriptName(item.title, language)) {
        setObjectName("transcriptExport");
        setWindowTitle(tr("Export transcript"));
        setAttribute(Qt::WA_DeleteOnClose);
        auto *layout = new QVBoxLayout(this);
        auto *label = new QLabel(name);
        label->setTextFormat(Qt::PlainText);
        label->setWordWrap(true);
        layout->addWidget(label);
        format = new QComboBox;
        format->setAccessibleName(tr("Transcript format"));
        format->addItem(tr("Text with timestamps"), int(Format::Timed));
        format->addItem(tr("Plain text"), int(Format::Plain));
        format->addItem(tr("WebVTT subtitles (.vtt)"), int(Format::WebVtt));
        format->addItem(tr("SubRip subtitles (.srt)"), int(Format::SubRip));
        layout->addWidget(format);
        status = new QLabel;
        status->setWordWrap(true);
        layout->addWidget(status);
        auto *actions = new QDialogButtonBox(QDialogButtonBox::Close);
        auto *copy = actions->addButton(tr("Copy"), QDialogButtonBox::ActionRole);
        copy->setObjectName("copyTranscript");
        auto *save = actions->addButton(tr("Save as…"), QDialogButtonBox::ActionRole);
        save->setObjectName("saveTranscript");
        layout->addWidget(actions);
        connect(format, &QComboBox::currentIndexChanged, status, &QLabel::clear);
        connect(actions, &QDialogButtonBox::rejected, this, &QDialog::reject);
        connect(copy, &QPushButton::clicked, this, [this] {
            const auto text = render();
            if (text.isEmpty())
                return;
            QApplication::clipboard()->setText(text);
            status->setText(tr("Copied to the clipboard."));
        });
        connect(save, &QPushButton::clicked, this, &TranscriptDialog::saveAs);
        connect(&app.store(), &Store::profileAboutToChange, this, &QDialog::reject);
        connect(&app, &QObject::destroyed, this, &QDialog::reject);
    }

private:
    QJsonArray lines;
    QString name;
    QComboBox *format;
    QLabel *status;

    Format selection() const { return Format(format->currentData().toInt()); }

    QString render() {
        const auto text = formatTranscript(lines, selection());
        if (text.isEmpty())
            status->setText(tr("Missing or invalid caption times. Try a text format."));
        return text;
    }

    void saveAs() {
        const auto text = render();
        if (text.isEmpty())
            return;
        const QString suffix = selection() == Format::SubRip   ? "srt"
                               : selection() == Format::WebVtt ? "vtt"
                                                               : "txt";
        auto *picker = new QFileDialog(this, tr("Save transcript"));
        picker->setAttribute(Qt::WA_DeleteOnClose);
        picker->setAcceptMode(QFileDialog::AcceptSave);
        picker->setDefaultSuffix(suffix);
        picker->setSupportedSchemes({"file"});
        picker->setNameFilter(tr("Transcript (*.%1)").arg(suffix));
        picker->selectFile(name + "." + suffix);
        connect(this, &QDialog::finished, picker, &QFileDialog::reject);
        connect(picker, &QFileDialog::fileSelected, this, [this, text](const QString &path) {
            if (!isVisible() || path.isEmpty())
                return;
            QSaveFile target(path);
            const auto utf8 = text.toUtf8();
            if (!target.open(QIODevice::WriteOnly) ||
                !target.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner) ||
                target.write(utf8) != utf8.size() || !target.commit())
                status->setText(tr("Could not save the transcript. Choose another location."));
            else
                status->setText(tr("Transcript saved."));
        });
        picker->open();
    }
};

}

QString formatTranscript(const QJsonArray &lines, Format format) {
    const bool subRip = format == Format::SubRip;
    const bool captions = subRip || format == Format::WebVtt;
    QString output;
    QString previous;
    int count = 0;
    qint64 last = -1;
    for (const auto &entry : lines) {
        const auto line = entry.toObject();
        const auto text = line["text"].toString().simplified();
        if (text.isEmpty() || (format == Format::Plain && previous == text))
            continue;
        const auto begin = line["startMs"].toInteger(-1);
        const auto end = line["endMs"].toInteger(-1);
        if (format != Format::Plain && begin < 0)
            return {};
        if (captions && (end <= begin || begin < last))
            return {};
        if (!count && format == Format::WebVtt)
            output = "WEBVTT\n\n";
        if (count++)
            output += captions ? "\n\n" : "\n";
        if (captions) {
            if (subRip)
                output += QString::number(count) + '\n';
            output += clockText(begin, subRip) + " --> " + clockText(end, subRip) + '\n';
            auto escaped = text;
            output += escaped.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;");
        } else {
            if (format == Format::Timed)
                output += '[' + clockText(begin) + "] ";
            output += text;
        }
        previous = text;
        last = begin;
    }
    return output;
}

QString transcriptName(const QString &title, const QString &language) {
    auto name = namePart(title, 42);
    const auto label = namePart(language, 18);
    if (name.isEmpty())
        name = QObject::tr("Transcript");
    if (!label.isEmpty())
        name += " - " + label;
    return name;
}

void exportTranscript(App &app, const MediaItem &item, const QJsonArray &lines, const QString &language) {
    if (!lines.isEmpty())
        (new TranscriptDialog(app, item, lines, language))->show();
}

}
