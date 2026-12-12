#include "textscan.h"

#include <QFile>
#include <QScopeGuard>
#include <QTemporaryDir>
#include <QTest>

class LinuxTextScanTests final : public QObject {
    Q_OBJECT

private slots:
    void retriesTightText();
};

void LinuxTextScanTests::retriesTightText()
{
    QTemporaryDir directory;
    QVERIFY(directory.isValid());
    QFile fake(directory.filePath(QStringLiteral("tesseract")));
    QVERIFY(fake.open(QIODevice::WriteOnly));
    const QByteArray script = R"(#!/bin/sh
if [ "$1" = "--list-langs" ]; then
    printf 'List of available languages (1):\neng\n'
    exit 0
fi
/bin/cat >/dev/null
printf 'level\tpage_num\tblock_num\tpar_num\tline_num\tword_num\tleft\ttop\twidth\theight\tconf\ttext\n'
case "$6" in
    11) ;;
    7) printf '5\t1\t1\t1\t1\t1\t13\t11\t22\t12\t94\t42\n5\t1\t1\t1\t1\t2\t37\t11\t5\t12\t54\to\n' ;;
    *) exit 1 ;;
esac
)";
    QCOMPARE(fake.write(script), script.size());
    fake.close();
    QVERIFY(fake.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner));

    const auto previousPath = qgetenv("PATH");
    const auto restorePath = qScopeGuard([&] { qputenv("PATH", previousPath); });
    qputenv("PATH", QFile::encodeName(directory.path()));

    QImage tight(40, 16, QImage::Format_RGB32);
    tight.fill(Qt::black);
    tight.setDevicePixelRatio(2);
    const auto scanned = TextScan::recognize(tight);
    QVERIFY2(scanned.error.isEmpty(), qPrintable(scanned.error));
    QCOMPARE(scanned.lines.size(), 1);
    QCOMPARE(scanned.lines.first().size(), 1);
    QCOMPARE(scanned.lines.first().first().text, QStringLiteral("42"));
    QCOMPARE(scanned.lines.first().first().bounds, QRectF(3, 1, 22, 12));

    QImage large(600, 400, QImage::Format_RGB32);
    large.fill(Qt::black);
    const auto blank = TextScan::recognize(large);
    QVERIFY2(blank.error.isEmpty(), qPrintable(blank.error));
    QVERIFY(blank.lines.isEmpty());

    // A hit on the first pass has the same padding, but no fallback confidence filter.
    auto sparse = script;
    sparse.replace("11) ;;", "11) printf '5\\t1\\t1\\t1\\t1\\t1\\t14\\t12\\t20\\t10\\t76\\tOK\\n' ;;");
    QVERIFY(fake.open(QIODevice::WriteOnly | QIODevice::Truncate));
    QCOMPARE(fake.write(sparse), sparse.size());
    fake.close();
    const auto first = TextScan::recognize(tight);
    QCOMPARE(first.lines.size(), 1);
    QCOMPARE(first.lines.first().first().text, QStringLiteral("OK"));
    QCOMPARE(first.lines.first().first().bounds, QRectF(4, 2, 20, 10));
}

QTEST_GUILESS_MAIN(LinuxTextScanTests)
#include "linux_textscan_tests.moc"
