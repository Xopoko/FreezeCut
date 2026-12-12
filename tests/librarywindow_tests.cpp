#include "imageactions.h"
#include "libraryclient.h"
#include "librarywindow.h"

#include <QLabel>
#include <QListView>
#include <QPushButton>
#include <QTemporaryDir>
#include <QTest>

class LibraryWindowTests final : public QObject {
    Q_OBJECT

private slots:
    void navigationDuringRefresh();
    void closeClearsScannedText();
};

void LibraryWindowTests::navigationDuringRefresh()
{
    const QTemporaryDir directory;
    QVERIFY(directory.isValid());
    LibraryClient client(directory.path(), {});
    QImage image(16, 12, QImage::Format_RGB32);
    image.fill(Qt::blue);
    const auto now = QDateTime::currentDateTimeUtc();
    QVERIFY(!client.enqueue(image, QStringLiteral("region"), now.addSecs(-2)).isEmpty());
    QVERIFY(!client.enqueue(image, QStringLiteral("full"), now.addSecs(-1)).isEmpty());
    QVERIFY(client.flushPendingWrites());

    LibraryWindow window(client);
    window.show();
    auto *grid = window.findChild<QListView *>();
    auto *title = window.findChild<QLabel *>(QStringLiteral("viewerTitle"));
    QVERIFY(grid && title);
    QTRY_COMPARE(grid->model()->rowCount(), 2);

    QPushButton *refresh = nullptr;
    QPushButton *next = nullptr;
    QPushButton *back = nullptr;
    for (auto *button : window.findChildren<QPushButton *>()) {
        if (button->accessibleName() == QStringLiteral("Refresh"))
            refresh = button;
        if (button->accessibleName() == QStringLiteral("Next screenshot"))
            next = button;
        if (button->text() == QStringLiteral("Library"))
            back = button;
    }
    QVERIFY(refresh && next && back);

    QVERIFY(!client.enqueue(image, QStringLiteral("region"), now).isEmpty());
    QVERIFY(client.flushPendingWrites());
    refresh->click();
    QVERIFY(!refresh->isEnabled());
    grid->activated(grid->model()->index(0, 0));
    QCOMPARE(title->text(), QStringLiteral("Full screen"));

    QTRY_VERIFY(refresh->isEnabled());
    QVERIFY(next->isVisible() && next->isEnabled());
    next->click();
    QCOMPARE(title->text(), QStringLiteral("Region"));
    QVERIFY(!next->isEnabled());

    back->click();
    QTRY_COMPARE(grid->model()->rowCount(), 3);
    QCOMPARE(grid->currentIndex().row(), 2);
}

void LibraryWindowTests::closeClearsScannedText()
{
    const QTemporaryDir directory;
    QVERIFY(directory.isValid());
    LibraryClient client(directory.path(), {});
    QImage image(16, 12, QImage::Format_RGB32);
    image.fill(Qt::white);
    QVERIFY(!client.enqueue(image, QStringLiteral("full"), QDateTime::currentDateTimeUtc()).isEmpty());
    QVERIFY(client.flushPendingWrites());

    LibraryWindow window(client);
    window.show();
    auto *grid = window.findChild<QListView *>();
    auto *actions = window.findChild<ImageActions *>();
    QVERIFY(grid && actions);
    QTRY_COMPARE(grid->model()->rowCount(), 1);
    grid->activated(grid->model()->index(0, 0));
    QTRY_VERIFY(actions->isEnabled());
    QWidget *preview = nullptr;
    for (auto *widget : window.findChildren<QWidget *>()) {
        if (widget->accessibleName() == QStringLiteral("Screenshot preview")) {
            preview = widget;
            break;
        }
    }
    QVERIFY(preview && preview->isVisible());

    for (bool waitForResult : {true, false}) {
        actions->scan(preview, image, [](const QImage &, const QString &) {
            TextScan::Result result;
            result.lines = {{{QStringLiteral("Example"), {2, 2, 8, 8}}}};
            return result;
        });
        if (waitForResult) {
            QPushButton *copyAll = nullptr;
            for (auto *button : actions->findChildren<QPushButton *>()) {
                if (button->text() == QStringLiteral("Copy all text")) {
                    copyAll = button;
                    break;
                }
            }
            QVERIFY(copyAll);
            QTRY_VERIFY(copyAll->isVisible());
        }
        QVERIFY(actions->scanning());
        QVERIFY(window.close());
        QVERIFY(!actions->scanning());
        window.show();
        QVERIFY(preview->isVisible());
        QVERIFY(!actions->scanning());
    }
}

QTEST_MAIN(LibraryWindowTests)
#include "librarywindow_tests.moc"
