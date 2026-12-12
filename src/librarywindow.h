#pragma once

#include <QMainWindow>

#include <memory>

class LibraryClient;
class QCloseEvent;
class QShowEvent;

class LibraryWindow final : public QMainWindow {
    Q_OBJECT

public:
    explicit LibraryWindow(LibraryClient &client, QWidget *parent = nullptr, LibraryClient *shared = nullptr);
    ~LibraryWindow() override;

signals:
    void settingsRequested();

protected:
    void closeEvent(QCloseEvent *event) override;
    void showEvent(QShowEvent *event) override;

private:
    struct Ui;
    std::unique_ptr<Ui> ui;
};
