#pragma once

#include <QStringList>
#include <QTranslator>

#include <memory>

namespace i18n {

// The English source text is also the fallback for missing translations.
QString text(const char *source);
QStringList languages();
QString languageName(const QString &code);
[[nodiscard]] std::unique_ptr<QTranslator> install(const QString &code);

} // namespace i18n
