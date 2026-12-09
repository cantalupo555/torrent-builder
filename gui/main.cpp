#include "main_window.hpp"
#include "version.hpp"

#include <QApplication>
#include <QDebug>
#include <QFile>
#include <QIcon>
#include <QMetaType>
#include <QTimer>

#include <cstdio>
#include <cstring>

int main(int argc, char* argv[]) {
    // The Linux and Windows packagers probe the GUI version the same way they
    // probe the CLI version, before any Qt/platform init, so a stale GUI
    // binary inside a --no-build tree cannot be published under a new version
    // name. (macOS checks the bundle version through its plist instead.)
    for (int i = 1; i < argc; ++i) {
        if (std::strcmp(argv[i], "--version") == 0) {
            std::printf("torrent-builder-gui %s\n", TORRENT_BUILDER_VERSION);
            return 0;
        }
    }

    QApplication app(argc, argv);
    app.setApplicationName(QStringLiteral("torrent-builder-gui"));
    app.setOrganizationName(QStringLiteral("torrent-builder"));
    // Wayland derives the window app_id from the desktop file name, so it must
    // match the installed torrent-builder.desktop entry (StartupWMClass only
    // covers X11).
    QGuiApplication::setDesktopFileName(QStringLiteral("torrent-builder"));

    // Match the name of the .desktop entry shipped in the Linux packages so
    // desktops can associate the window with it.
    app.setDesktopFileName(QStringLiteral("torrent-builder"));
    app.setWindowIcon(QIcon(QStringLiteral(":/icons/torrent-builder.png")));

    // Qt 6 registers only types declared with Q_DECLARE_METATYPE for queued
    // connections; register the progress payload before MainWindow connects it.
    qRegisterMetaType<QtProgress>("QtProgress");

    MainWindow window;
    window.show();

    // Headless startup check for CTest gui_smoke
    // (QT_QPA_PLATFORM=offscreen): build and show the window, then quit on
    // the first event-loop tick. The exit code fails the test when the window
    // never reaches a visible state, so dropping show() cannot pass silently.
    if (app.arguments().contains(QStringLiteral("--smoke-test"))) {
        // Fail when the packaged icon resource is missing or the alias drifted:
        // the window would still show, but without the installed app icon.
        // QFile::exists is checked explicitly because QIcon::isNull semantics
        // differ across platform plugins; the resource is the actual contract.
        if (QApplication::windowIcon().isNull()
            || !QFile::exists(QStringLiteral(":/icons/torrent-builder.png"))) {
            qCritical("gui_smoke: window icon resource is missing");
            return 1;
        }
        if (!window.isVisible()) {
            qCritical("gui_smoke: main window is not visible after show()");
            return 1;
        }
        if (QGuiApplication::desktopFileName() != QStringLiteral("torrent-builder")) {
            qCritical("gui_smoke: desktop file name is '%s', expected 'torrent-builder'",
                      qPrintable(QGuiApplication::desktopFileName()));
            return 1;
        }
        QTimer::singleShot(0, &app, [] { QCoreApplication::quit(); });
    }

    return app.exec();
}
