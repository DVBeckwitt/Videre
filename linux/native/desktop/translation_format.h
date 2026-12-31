#pragma once

#include <QRegularExpression>
#include <QString>

namespace videre {

struct TranslationFormat {
    QString source;
    QString placeholder;

    static TranslationFormat parse(QString english) {
        static const QRegularExpression parameter(R"(\{[a-zA-Z_]\w*\})");
        const auto match = parameter.match(english);
        const QString variable = match.captured();
        if (!variable.isEmpty())
            english.replace(match.capturedStart(), match.capturedLength(), "%1");
        if (english.contains('{') || english.contains('}'))
            return {};
        return {english.replace("''", "'"), variable};
    }

    QString translate(QString text) const {
        static const QRegularExpression qtParameter(R"(%L?(?:\d|n))");
        if (text.trimmed().isEmpty() || text.contains(QChar::Null) || text.contains(qtParameter))
            return {};
        if (!placeholder.isEmpty()) {
            if (text.count(placeholder) != 1)
                return {};
            text.replace(placeholder, "%1");
        }
        if (text.contains('{') || text.contains('}'))
            return {};
        return text.replace("''", "'");
    }
};

}
