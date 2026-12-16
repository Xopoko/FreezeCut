#include "imageactions.h"

#include "localization.h"
#include "platform/reducedmotion.h"
#include "theme.h"

#include <QApplication>
#include <QClipboard>
#include <QFutureWatcher>
#include <QHBoxLayout>
#include <QLabel>
#include <QLocale>
#include <QMenu>
#include <QMouseEvent>
#include <QPainter>
#include <QShortcut>
#include <QVariantAnimation>
#include <QtConcurrentRun>

#include <algorithm>
#include <limits>
#include <optional>

// A child of the image canvas, never part of the image that gets saved or shared.
class ImageActions::TextOverlay final : public QWidget {
public:
    TextOverlay(QWidget *canvas, QSize pixels, Button *copySelection)
        : QWidget(canvas), pixels_(pixels), copySelection_(copySelection)
    {
        setAccessibleName(i18n::text("Recognized text"));
        setCursor(Qt::BusyCursor);
        setGeometry(canvas->rect());
        canvas->installEventFilter(this);
        show();

        connect(new QShortcut(QKeySequence::SelectAll, this), &QShortcut::activated, this, [this] {
            select(0, words_.size() - 1);
        });
        if (!prefersReducedMotion()) {
            sweep_.setDuration(620);
            sweep_.setStartValue(0.);
            sweep_.setEndValue(1.);
            connect(&sweep_, &QVariantAnimation::valueChanged, this, [this] { update(); });
            sweep_.start();
        }
    }

    void setLines(const QVector<TextScan::Line> &lines)
    {
        for (const auto &line : lines) {
            bool first = true;
            for (const auto &word : line) {
                words_.append({word.text, word.bounds, first});
                first = false;
            }
        }
        setCursor(ready() ? Qt::IBeamCursor : Qt::ArrowCursor);
        update();
    }

    bool ready() const { return !words_.isEmpty(); }
    bool hasSelection() const { return first_ >= 0; }

    QString text(bool all) const
    {
        if (!ready() || (!all && !hasSelection()))
            return {};
        const auto first = all ? 0 : first_;
        const auto last = all ? words_.size() - 1 : last_;
        QString text;
        for (auto i = first; i <= last; ++i) {
            const auto &word = words_.at(i);
            if (i != first)
                text += word.startsLine ? u'\n' : u' ';
            text += word.text;
        }
        return text;
    }

protected:
    bool eventFilter(QObject *watched, QEvent *event) override
    {
        if (watched == parentWidget() && event->type() == QEvent::Resize)
            setGeometry(parentWidget()->rect());
        return false;
    }

    void paintEvent(QPaintEvent *) override
    {
        QPainter painter(this);
        painter.setRenderHint(QPainter::Antialiasing);
        const auto area = visibleRegion().boundingRect();
        const bool sweeping = sweep_.state() == QAbstractAnimation::Running;
        const qreal y = area.top() + area.height() * sweep_.currentValue().toReal();
        const auto zoom = transform();
        const QColor ink(84, 125, 255);
        QRectF run;
        bool selected = false;
        const auto paintRun = [&] {
            if (run.isEmpty())
                return;
            painter.setBrush(theme::withAlpha(ink, selected ? 0.46 : 0.12));
            painter.setPen(theme::withAlpha(ink, selected ? 0.98 : 0.52));
            painter.drawRoundedRect(run.adjusted(-2, -2, 2, 2), 3, 3);
        };
        for (qsizetype i = 0; i < words_.size(); ++i) {
            const auto &word = words_.at(i);
            const QRectF box = zoom.mapRect(word.bounds);
            const bool highlight = i >= first_ && i <= last_;
            if (sweeping && box.center().y() > y)
                continue;
            // Keep nearby words on one line together, leaving gaps between columns clear.
            if (word.startsLine || highlight != selected || !run.adjusted(-box.height(), 0, box.height(), 0).intersects(box)) {
                paintRun();
                run = {};
            }
            selected = highlight;
            run |= box;
        }
        paintRun();
        if (sweeping) {
            const qreal trail = std::min(86., area.height() * 0.28);
            QLinearGradient glow(0, y - trail, 0, y);
            glow.setColorAt(0, theme::withAlpha(ink, 0));
            glow.setColorAt(1, theme::withAlpha(ink, 0.32));
            painter.fillRect(QRectF(area.left(), y - trail, area.width(), trail), glow);
            painter.fillRect(QRectF(area.left(), y - 1, area.width(), 2), ink);
            painter.fillRect(QRectF(area.left(), y - 1, area.width(), 1), theme::overlayAccent);
        }
    }

    void mousePressEvent(QMouseEvent *event) override
    {
        event->accept();
        if (event->button() != Qt::LeftButton || !ready())
            return;
        press_ = event->position();
        anchor_ = nearestWord(*press_, false);
        select(anchor_, anchor_);
    }

    void mouseMoveEvent(QMouseEvent *event) override
    {
        event->accept();
        if (event->buttons() & Qt::LeftButton)
            extendSelection(event->position());
    }

    void mouseReleaseEvent(QMouseEvent *event) override
    {
        event->accept();
        if (event->button() == Qt::LeftButton) {
            extendSelection(event->position());
            press_.reset();
        }
    }

private:
    struct Word {
        QString text;
        QRectF bounds;
        bool startsLine;
    };
    QSize pixels_;
    Button *copySelection_;
    QVariantAnimation sweep_;
    QVector<Word> words_;
    std::optional<QPointF> press_;
    qsizetype anchor_ = -1;
    qsizetype first_ = -1;
    qsizetype last_ = -1;

    QTransform transform() const
    {
        return QTransform::fromScale(qreal(width()) / pixels_.width(), qreal(height()) / pixels_.height());
    }

    qsizetype nearestWord(QPointF point, bool dragging, const QRectF &crossed = {}) const
    {
        const auto zoom = transform();
        qreal best = dragging ? std::numeric_limits<qreal>::max() : 64;
        qreal bestRow = std::numeric_limits<qreal>::max();
        qsizetype index = -1;
        for (qsizetype i = 0; i < words_.size(); ++i) {
            const auto box = zoom.mapRect(words_.at(i).bounds);
            if (!crossed.isEmpty() && !crossed.intersects(box))
                continue;
            const auto dx = point.x() - std::clamp(point.x(), box.left(), box.right());
            const auto dy = point.y() - std::clamp(point.y(), box.top(), box.bottom());
            const auto distance = dx * dx + 4 * dy * dy;
            // Dragging past a short line should stay on that line, even when a
            // word on the next line is closer to the pointer horizontally.
            const auto row = std::max(0., std::abs(dy) - 2.);
            if (dragging ? (row < bestRow || (row == bestRow && distance < best)) : distance < best) {
                bestRow = row;
                best = distance;
                index = i;
            }
        }
        return index;
    }

    void extendSelection(QPointF point)
    {
        if (!press_)
            return;
        if (anchor_ < 0) {
            if ((point - *press_).manhattanLength() < QApplication::startDragDistance())
                return;
            const auto crossed = QRectF(*press_, point).normalized().adjusted(-1, -1, 1, 1);
            anchor_ = nearestWord(*press_, true, crossed);
            if (anchor_ < 0)
                return;
        }
        select(anchor_, nearestWord(point, true));
    }

    void select(qsizetype from, qsizetype to)
    {
        if (!ready())
            return;
        const auto [first, last] = std::minmax(from, to);
        if (first_ == first && last_ == last)
            return;
        sweep_.stop();
        first_ = first;
        last_ = last;
        copySelection_->setEnabled(hasSelection());
        update();
    }
};

ImageActions::ImageActions(QWidget *parent) : QWidget(parent)
{
    setSizePolicy(QSizePolicy::Fixed, QSizePolicy::Fixed);
    auto *row = new QHBoxLayout(this);
    row->setContentsMargins(0, 0, 0, 0);
    row->setSpacing(6);

    scan_ = new Button(Button::Ghost, Icon::ScanText, i18n::text("Scan text"), this);
    copy_ = new Button(Button::Tonal, Icon::Copy, i18n::text("Copy"), this);
    save_ = new Button(Button::Primary, Icon::Save, i18n::text("Save"), this);
    const auto copyKeys = QKeySequence(QKeySequence::Copy).toString(QKeySequence::NativeText);
    const auto saveKeys = QKeySequence(QKeySequence::Save).toString(QKeySequence::NativeText);
    scan_->setToolTip(i18n::text("Scan text  ·  T"));
    copy_->setToolTip(i18n::text("Copy to clipboard") + QStringLiteral("  ·  ") + copyKeys);
    save_->setToolTip(i18n::text("Save as PNG") + QStringLiteral("  ·  ") + saveKeys);
    connect(scan_, &Button::clicked, this, &ImageActions::scanRequested);
    connect(copy_, &Button::clicked, this, &ImageActions::copyRequested);
    connect(save_, &Button::clicked, this, &ImageActions::saveRequested);

    status_ = theme::label({}, "muted", this);
    language_ = new Button(Button::Ghost, Icon::None, {}, this);
    language_->setAccessibleName(i18n::text("Recognition language"));
    language_->setToolTip(i18n::text("Scan again in another language"));
    connect(language_, &Button::clicked, this, &ImageActions::chooseLanguage);
    copySelection_ = new Button(Button::Tonal, Icon::Copy, i18n::text("Copy selection"), this);
    copyAll_ = new Button(Button::Primary, Icon::Copy, i18n::text("Copy all text"), this);
    done_ = new Button(Button::Ghost, Icon::Check, i18n::text("Done"), this);
    done_->setToolTip(i18n::text("Exit text scan  ·  Esc"));
    copySelection_->setToolTip(i18n::text("Copy selected text") + QStringLiteral("  ·  ") + copyKeys);
    copyAll_->setToolTip(i18n::text("Copy all recognized text"));
    connect(done_, &Button::clicked, this, &ImageActions::stopScan);
    connect(copyAll_, &Button::clicked, this, [this] { copyText(true); });
    connect(copySelection_, &Button::clicked, this, [this] { copyText(false); });
    row->addWidget(scan_);
    row->addWidget(copy_);
    row->addWidget(save_);
    row->addWidget(status_);
    row->addWidget(language_);
    row->addWidget(done_);
    row->addWidget(copySelection_);
    row->addWidget(copyAll_);
    updateButtons();

    auto *scanShortcut = new QShortcut(QKeySequence(Qt::Key_T), this);
    scanShortcut->setAutoRepeat(false);
    connect(scanShortcut, &QShortcut::activated, this, [this] {
        if (!stopScan())
            emit scanRequested();
    });
    connect(new QShortcut(QKeySequence::Copy, this), &QShortcut::activated, this, [this] {
        if (overlay_)
            copyText(false);
        else
            emit copyRequested();
    });
}

void ImageActions::setCompact(bool compact)
{
    scan_->setCompact(compact);
    copySelection_->setCompact(compact);
    done_->setCompact(compact);
}

void ImageActions::updateButtons()
{
    const bool ready = overlay_ && overlay_->ready();
    scan_->setVisible(!scanning());
    copy_->setVisible(!scanning());
    save_->setVisible(!scanning());
    status_->setVisible(scanning() && !ready);
    language_->setVisible(scanning() && languages_.size() > 1);
    done_->setVisible(scanning());
    copyAll_->setVisible(ready);
    copySelection_->setVisible(ready);
    copySelection_->setEnabled(ready && overlay_->hasSelection());
}

void ImageActions::chooseLanguage()
{
    auto *menu = new QMenu(language_);
    menu->setAttribute(Qt::WA_DeleteOnClose);
    for (const auto &tag : languages_) {
        const auto name = QLocale(tag).nativeLanguageName();
        auto *action = menu->addAction(name.isEmpty() ? tag : name + QStringLiteral(" (") + tag + u')');
        action->setCheckable(true);
        action->setChecked(tag == languages_.first());
        connect(action, &QAction::triggered, this, [this, tag] {
            if (tag != languages_.value(0) && stopScan()) {
                languages_ = {tag};
                emit scanRequested();
            }
        });
    }
    menu->popup(language_->mapToGlobal(QPoint(0, language_->height())));
}

void ImageActions::scan(QWidget *canvas, const QImage &image, TextScan::Recognizer recognize)
{
    if (image.isNull() || scanning())
        return;

    overlay_ = new TextOverlay(canvas, image.size(), copySelection_);
    status_->setText(i18n::text("Scanning text…"));
    updateButtons();
    emit scanModeChanged();

    // The overlay owns its watcher. Ignore results queued just before a scan was dismissed.
    auto *watcher = new QFutureWatcher<TextScan::Result>(overlay_);
    connect(watcher, &QFutureWatcherBase::finished, this, [this, watcher, overlay = overlay_] {
        if (overlay_ != overlay)
            return;
        const auto result = watcher->result();
        watcher->deleteLater();
        if (!result.error.isEmpty() || (result.lines.isEmpty() && result.languages.size() < 2)) {
            stopScan();
            if (result.error.isEmpty())
                emit notice(i18n::text("No text found"), Icon::ScanText);
            else
                emit notice(result.error, Icon::Warning);
            return;
        }
        languages_ = result.languages;
        if (languages_.size() > 1)
            language_->setText(languages_.first().section(u'-', 0, 0).toUpper() + QStringLiteral(" ▾"));
        if (result.lines.isEmpty())
            status_->setText(i18n::text("No text found"));
        overlay_->setLines(result.lines);
        updateButtons();
    });
    watcher->setFuture(QtConcurrent::run(recognize, image, languages_.value(0)));
}

bool ImageActions::stopScan()
{
    if (!overlay_)
        return false;
    overlay_->hide();
    overlay_->deleteLater();
    overlay_ = nullptr;
    languages_.clear();
    updateButtons();
    emit scanModeChanged();
    return true;
}

void ImageActions::copyText(bool all)
{
    const auto text = overlay_->text(all);
    if (!text.isEmpty()) {
        QApplication::clipboard()->setText(text);
        emit notice(i18n::text("Text copied"), Icon::Check);
    }
}
