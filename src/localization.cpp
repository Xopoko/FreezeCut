#include "localization.h"

#include <QApplication>
#include <QDir>
#include <QFile>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLocale>
#include <QTranslator>

#include <algorithm>

namespace i18n {
namespace {

// The release SDK includes Qt Base only. Read the bundled catalogs directly so
// every package, including the store builds, uses the same translations.
class Catalog final : public QTranslator {
public:
    explicit Catalog(const QString &code)
    {
        QFile file(QStringLiteral(":/i18n/%1.json").arg(code));
        if (file.open(QIODevice::ReadOnly))
            messages_ = QJsonDocument::fromJson(file.readAll()).object();
    }

    bool isEmpty() const override { return messages_.isEmpty(); }

    QString translate(const char *context, const char *source, const char *, int) const override
    {
        const QLatin1String name(context);
        if (name != "FreezeCut" && name != "QPlatformTheme" && name != "QMessageBox")
            return {};
        return messages_.value(QString::fromUtf8(source)).toString();
    }

private:
    QJsonObject messages_;
};

} // namespace

QString text(const char *source)
{
    return QCoreApplication::translate("FreezeCut", source);
}

QString languageName(const QString &code)
{
    if (code == QStringLiteral("en"))
        return QStringLiteral("English");
    if (code == QStringLiteral("es"))
        return QStringLiteral("Español");
    if (code == QStringLiteral("id"))
        return QStringLiteral("Bahasa Indonesia");
    if (code == QStringLiteral("zh-Hans"))
        return QStringLiteral("简体中文");
    if (code == QStringLiteral("zh-Hant"))
        return QStringLiteral("繁體中文");
    if (code == QStringLiteral("pt-BR"))
        return QStringLiteral("Português (Brasil)");
    const auto name = QLocale(code).nativeLanguageName();
    return name.first(1).toUpper() + name.mid(1);
}

QStringList languages()
{
    static const QStringList codes = [] {
        auto result = QDir(QStringLiteral(":/i18n")).entryList({QStringLiteral("*.json")}, QDir::Files);
        for (auto &file : result)
            file.chop(5);
        std::sort(result.begin(), result.end(), [](const QString &a, const QString &b) {
            return languageName(a) < languageName(b);
        });
        result.prepend(QStringLiteral("en"));
        return result;
    }();
    return codes;
}

std::unique_ptr<QTranslator> install(const QString &code)
{
    QLocale locale(QLocale::English);
    std::unique_ptr<Catalog> catalog;
    if (code != QStringLiteral("en") && languages().contains(code)) {
        catalog = std::make_unique<Catalog>(code);
        if (QCoreApplication::installTranslator(catalog.get()))
            locale = QLocale(code);
    }
    QLocale::setDefault(locale);
    QApplication::setLayoutDirection(locale.textDirection());
    return catalog;
}

} // namespace i18n
