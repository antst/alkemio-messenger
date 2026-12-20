#include "platform/linux/LinuxPlatformShim.h"
#include "platform/linux/LinuxSecureStore.h"

#include <QAction>
#include <QCoreApplication>
#include <QDesktopServices>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QGuiApplication>
#include <QIcon>
#include <QMenu>
#include <QSaveFile>
#include <QStandardPaths>
#include <QStyleHints>
#include <QtDBus/QDBusConnection>
#include <QtDBus/QDBusConnectionInterface>
#include <QtDBus/QDBusInterface>
#include <QtDBus/QDBusMessage>
#include <QtDBus/QDBusPendingCallWatcher>
#include <QtDBus/QDBusPendingReply>
#include <QtDBus/QDBusReply>

namespace alkemio::platform {

namespace {

constexpr auto kPortalService = "org.freedesktop.portal.Desktop";
constexpr auto kPortalPath = "/org/freedesktop/portal/desktop";
constexpr auto kPortalSettingsIface = "org.freedesktop.portal.Settings";
constexpr auto kPortalNotificationIface = "org.freedesktop.portal.Notification";
constexpr auto kPortalBackgroundIface = "org.freedesktop.portal.Background";
constexpr auto kAppearanceNamespace = "org.freedesktop.appearance";

bool isRunningInFlatpak() {
    return QFile::exists(QStringLiteral("/.flatpak-info"));
}

bool isServiceRegisteredOnSessionBus(const QString &serviceName) {
    const auto bus = QDBusConnection::sessionBus();
    return bus.isConnected() && bus.interface() && bus.interface()->isServiceRegistered(serviceName);
}

QVariant unwrapDBusVariant(const QVariant &v) {
    if (v.canConvert<QDBusVariant>()) {
        return unwrapDBusVariant(v.value<QDBusVariant>().variant());
    }
    return v;
}

} // namespace

LinuxAppearanceShim::LinuxAppearanceShim(QObject *parent) : AppearanceShim(parent) {
    if (auto *hints = QGuiApplication::styleHints()) {
        m_prefersDark = (hints->colorScheme() == Qt::ColorScheme::Dark);
        connect(hints, &QStyleHints::colorSchemeChanged, this, [this](Qt::ColorScheme scheme) {
            const bool dark = (scheme == Qt::ColorScheme::Dark);
            if (dark != m_prefersDark) {
                m_prefersDark = dark;
                emit appearanceChanged();
            }
        });
    }

    queryPortalSettings();

    auto bus = QDBusConnection::sessionBus();
    if (bus.isConnected()) {
        bus.connect(
            QString::fromLatin1(kPortalService),
            QString::fromLatin1(kPortalPath),
            QString::fromLatin1(kPortalSettingsIface),
            QStringLiteral("SettingChanged"),
            this,
            SLOT(onPortalSettingChanged(QString, QString, QDBusVariant)));
    }
}

void LinuxAppearanceShim::queryPortalSettings() {
    // Non-blocking: only query if xdg-desktop-portal is already running on the session bus
    // (avoids 25s D-Bus activation timeout on headless / CI sessions).
    if (!isServiceRegisteredOnSessionBus(QString::fromLatin1(kPortalService))) {
        return;
    }

    auto bus = QDBusConnection::sessionBus();
    auto readSettingAsync = [this, bus](const QString &ns,
                                        const QString &key,
                                        std::function<void(const QVariant &)> onValue) {
        QDBusMessage msg = QDBusMessage::createMethodCall(
            QString::fromLatin1(kPortalService),
            QString::fromLatin1(kPortalPath),
            QString::fromLatin1(kPortalSettingsIface),
            QStringLiteral("Read"));
        msg << ns << key;
        auto *watcher = new QDBusPendingCallWatcher(bus.asyncCall(msg), this);
        connect(watcher, &QDBusPendingCallWatcher::finished, this,
                [watcher, onValue = std::move(onValue)]() {
                    const QDBusPendingReply<QDBusVariant> reply = *watcher;
                    if (reply.isValid()) {
                        onValue(unwrapDBusVariant(reply.value().variant()));
                    }
                    watcher->deleteLater();
                });
    };

    readSettingAsync(QString::fromLatin1(kAppearanceNamespace), QStringLiteral("color-scheme"),
                     [this](const QVariant &val) {
                         const uint scheme = val.toUInt();
                         if (scheme == 1 || scheme == 2) {
                             const bool dark = (scheme == 1);
                             if (dark != m_prefersDark) {
                                 m_prefersDark = dark;
                                 emit appearanceChanged();
                             }
                         }
                     });

    readSettingAsync(QString::fromLatin1(kAppearanceNamespace), QStringLiteral("contrast"),
                     [this](const QVariant &val) {
                         const bool hc = (val.toUInt() == 1);
                         if (hc != m_prefersHighContrast) {
                             m_prefersHighContrast = hc;
                             emit appearanceChanged();
                         }
                     });

    readSettingAsync(QStringLiteral("org.gnome.desktop.interface"), QStringLiteral("enable-animations"),
                     [this](const QVariant &val) {
                         const bool reduced = !val.toBool();
                         if (reduced != m_prefersReducedMotion) {
                             m_prefersReducedMotion = reduced;
                             emit appearanceChanged();
                         }
                     });
}

void LinuxAppearanceShim::onPortalSettingChanged(const QString &ns,
                                                 const QString &key,
                                                 const QDBusVariant &value) {
    const QVariant unwrapped = unwrapDBusVariant(value.variant());
    bool changed = false;
    if (ns == QLatin1String(kAppearanceNamespace) && key == QLatin1String("color-scheme")) {
        const uint scheme = unwrapped.toUInt();
        if (scheme == 1 || scheme == 2) {
            const bool dark = (scheme == 1);
            if (dark != m_prefersDark) {
                m_prefersDark = dark;
                changed = true;
            }
        }
    } else if (ns == QLatin1String(kAppearanceNamespace) && key == QLatin1String("contrast")) {
        const bool hc = (unwrapped.toUInt() == 1);
        if (hc != m_prefersHighContrast) {
            m_prefersHighContrast = hc;
            changed = true;
        }
    } else if (ns == QLatin1String("org.gnome.desktop.interface") && key == QLatin1String("enable-animations")) {
        const bool reduced = !unwrapped.toBool();
        if (reduced != m_prefersReducedMotion) {
            m_prefersReducedMotion = reduced;
            changed = true;
        }
    }

    if (changed) {
        emit appearanceChanged();
    }
}

LinuxNotificationShim::LinuxNotificationShim(QObject *parent) : NotificationShim(parent) {
    auto bus = QDBusConnection::sessionBus();
    if (!bus.isConnected()) {
        return;
    }
    // Flatpak portal Notification signals
    bus.connect(
        QString::fromLatin1(kPortalService),
        QString::fromLatin1(kPortalPath),
        QString::fromLatin1(kPortalNotificationIface),
        QStringLiteral("ActionInvoked"),
        this,
        SLOT(onPortalActionInvoked(QString, QString, QVariantList)));

    // Unsandboxed host Freedesktop Notifications fallback signals
    bus.connect(
        QStringLiteral("org.freedesktop.Notifications"),
        QStringLiteral("/org/freedesktop/Notifications"),
        QStringLiteral("org.freedesktop.Notifications"),
        QStringLiteral("ActionInvoked"),
        this,
        SLOT(onActionInvoked(quint32, QString)));
    bus.connect(
        QStringLiteral("org.freedesktop.Notifications"),
        QStringLiteral("/org/freedesktop/Notifications"),
        QStringLiteral("org.freedesktop.Notifications"),
        QStringLiteral("NotificationClosed"),
        this,
        SLOT(onNotificationClosed(quint32, quint32)));
}

bool LinuxNotificationShim::usePortalNotifications() const {
    return isRunningInFlatpak() ||
           (isServiceRegisteredOnSessionBus(QString::fromLatin1(kPortalService)) &&
            !isServiceRegisteredOnSessionBus(QStringLiteral("org.freedesktop.Notifications")));
}

void LinuxNotificationShim::showNotification(const QString &chatId,
                                             const QString &title,
                                             const QString &body,
                                             bool isIncomingCall) {
    auto bus = QDBusConnection::sessionBus();
    if (!bus.isConnected()) {
        return;
    }

    // Flatpak-first: org.freedesktop.portal.Notification (sandboxed without extra D-Bus holes).
    if (usePortalNotifications()) {
        if (!isServiceRegisteredOnSessionBus(QString::fromLatin1(kPortalService))) {
            return;
        }
        QVariantMap payload;
        payload.insert(QStringLiteral("title"), title);
        payload.insert(QStringLiteral("body"), body);
        payload.insert(QStringLiteral("priority"),
                       isIncomingCall ? QStringLiteral("urgent") : QStringLiteral("normal"));
        payload.insert(QStringLiteral("default-action"), QStringLiteral("open"));
        payload.insert(QStringLiteral("default-action-target"), chatId);

        QDBusMessage msg = QDBusMessage::createMethodCall(
            QString::fromLatin1(kPortalService),
            QString::fromLatin1(kPortalPath),
            QString::fromLatin1(kPortalNotificationIface),
            QStringLiteral("AddNotification"));
        msg << QStringLiteral("chat-%1").arg(chatId) << payload;
        bus.asyncCall(msg);
        return;
    }

    if (!isServiceRegisteredOnSessionBus(QStringLiteral("org.freedesktop.Notifications"))) {
        return;
    }
    const quint32 replacesId = m_chatToNotificationId.value(chatId, 0);
    QStringList actions;
    if (isIncomingCall) {
        actions << QStringLiteral("accept") << QStringLiteral("Accept")
                << QStringLiteral("decline") << QStringLiteral("Decline");
    } else {
        actions << QStringLiteral("default") << QStringLiteral("Open");
    }

    QVariantMap hints;
    hints.insert(QStringLiteral("desktop-entry"), QStringLiteral("io.alkem.messenger"));
    hints.insert(QStringLiteral("category"),
                 isIncomingCall ? QStringLiteral("call.incoming") : QStringLiteral("im.received"));
    hints.insert(QStringLiteral("urgency"), static_cast<uchar>(isIncomingCall ? 2 : 1));

    QDBusMessage msg = QDBusMessage::createMethodCall(
        QStringLiteral("org.freedesktop.Notifications"),
        QStringLiteral("/org/freedesktop/Notifications"),
        QStringLiteral("org.freedesktop.Notifications"),
        QStringLiteral("Notify"));
    msg << QStringLiteral("Alkemio Messenger") << replacesId << QStringLiteral("io.alkem.messenger")
        << title << body << actions << hints << (isIncomingCall ? 0 : -1);

    auto *watcher = new QDBusPendingCallWatcher(bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, watcher, chatId]() {
        const QDBusPendingReply<quint32> reply = *watcher;
        if (reply.isValid() && reply.value() > 0) {
            m_chatToNotificationId.insert(chatId, reply.value());
            m_notificationIdToChat.insert(reply.value(), chatId);
        }
        watcher->deleteLater();
    });
}

void LinuxNotificationShim::clearChatNotifications(const QString &chatId) {
    auto bus = QDBusConnection::sessionBus();
    if (!bus.isConnected()) {
        return;
    }
    if (usePortalNotifications()) {
        if (isServiceRegisteredOnSessionBus(QString::fromLatin1(kPortalService))) {
            QDBusMessage msg = QDBusMessage::createMethodCall(
                QString::fromLatin1(kPortalService),
                QString::fromLatin1(kPortalPath),
                QString::fromLatin1(kPortalNotificationIface),
                QStringLiteral("RemoveNotification"));
            msg << QStringLiteral("chat-%1").arg(chatId);
            bus.asyncCall(msg);
        }
        return;
    }

    const quint32 id = m_chatToNotificationId.take(chatId);
    if (id == 0) {
        return;
    }
    m_notificationIdToChat.remove(id);
    QDBusMessage msg = QDBusMessage::createMethodCall(
        QStringLiteral("org.freedesktop.Notifications"),
        QStringLiteral("/org/freedesktop/Notifications"),
        QStringLiteral("org.freedesktop.Notifications"),
        QStringLiteral("CloseNotification"));
    msg << id;
    bus.asyncCall(msg);
}

void LinuxNotificationShim::onPortalActionInvoked(const QString &id,
                                                  const QString &action,
                                                  const QVariantList &parameter) {
    QString chatId = parameter.isEmpty() ? id : parameter.first().toString();
    if (chatId.startsWith(QLatin1String("chat-"))) {
        chatId = chatId.mid(5);
    }
    if (action == QLatin1String("accept")) {
        emit callActionTriggered(chatId, true);
    } else if (action == QLatin1String("decline")) {
        emit callActionTriggered(chatId, false);
    } else {
        emit notificationActivated(chatId);
    }
}

void LinuxNotificationShim::onActionInvoked(quint32 notificationId, const QString &actionKey) {
    const QString chatId = m_notificationIdToChat.value(notificationId);
    if (chatId.isEmpty()) {
        return;
    }
    if (actionKey == QLatin1String("accept")) {
        emit callActionTriggered(chatId, true);
    } else if (actionKey == QLatin1String("decline")) {
        emit callActionTriggered(chatId, false);
    } else {
        emit notificationActivated(chatId);
    }
}

void LinuxNotificationShim::onNotificationClosed(quint32 notificationId, quint32 /*reason*/) {
    const QString chatId = m_notificationIdToChat.take(notificationId);
    if (!chatId.isEmpty() && m_chatToNotificationId.value(chatId) == notificationId) {
        m_chatToNotificationId.remove(chatId);
    }
}

LinuxAppBadgeShim::LinuxAppBadgeShim(QObject *parent) : AppBadgeShim(parent) {
    initTrayIfAvailable();
}

void LinuxAppBadgeShim::initTrayIfAvailable() {
    if (!QSystemTrayIcon::isSystemTrayAvailable()) {
        return;
    }
    m_trayIcon = std::make_unique<QSystemTrayIcon>(
        QIcon(QStringLiteral(":/qt/qml/Alkemio/Clarity/resources/branding/alkemio-icon-512.png")),
        this);
    m_trayIcon->setToolTip(QStringLiteral("Alkemio Messenger"));

    m_trayMenu = std::make_unique<QMenu>();
    QAction *openAction = m_trayMenu->addAction(QStringLiteral("Open Alkemio Messenger"));
    QAction *quitAction = m_trayMenu->addAction(QStringLiteral("Quit"));
    connect(openAction, &QAction::triggered, this, &AppBadgeShim::trayActivateRequested);
    connect(quitAction, &QAction::triggered, this, &AppBadgeShim::trayQuitRequested);
    connect(m_trayIcon.get(), &QSystemTrayIcon::activated, this,
            [this](QSystemTrayIcon::ActivationReason reason) {
                if (reason == QSystemTrayIcon::Trigger || reason == QSystemTrayIcon::DoubleClick) {
                    emit trayActivateRequested();
                }
            });
    m_trayIcon->setContextMenu(m_trayMenu.get());
    m_trayIcon->show();
}

void LinuxAppBadgeShim::setUnreadCount(int count) {
    const int normalized = qMax(0, count);
    if (normalized == m_unreadCount) {
        return;
    }
    m_unreadCount = normalized;
    emitUnityLauncherUpdate(normalized);
    if (m_trayIcon) {
        m_trayIcon->setToolTip(formatWindowTitle(normalized));
    }
}

void LinuxAppBadgeShim::emitUnityLauncherUpdate(int count) {
    auto bus = QDBusConnection::sessionBus();
    if (!bus.isConnected()) {
        return;
    }
    QDBusMessage signal = QDBusMessage::createSignal(
        QStringLiteral("/io/alkem/messenger"),
        QStringLiteral("com.canonical.Unity.LauncherEntry"),
        QStringLiteral("Update"));
    QVariantMap props;
    props.insert(QStringLiteral("count"), static_cast<qint64>(count));
    props.insert(QStringLiteral("count-visible"), count > 0);
    signal << QStringLiteral("application://io.alkem.messenger.desktop") << props;
    bus.send(signal);
}

LinuxAutostartShim::LinuxAutostartShim(QString configRoot) : m_configRoot(std::move(configRoot)) {
    if (m_configRoot.isEmpty()) {
        m_configRoot = QStandardPaths::writableLocation(QStandardPaths::GenericConfigLocation);
    }
}

QString LinuxAutostartShim::desktopFilePath() const {
    return QDir(m_configRoot).filePath(QStringLiteral("autostart/io.alkem.messenger.desktop"));
}

bool LinuxAutostartShim::isEnabled() const {
    return QFile::exists(desktopFilePath());
}

bool LinuxAutostartShim::setEnabled(bool enabled) {
    // Inside Flatpak, request autostart via org.freedesktop.portal.Background instead of
    // writing directly to ~/.config/autostart (sandbox-compliant).
    if (isRunningInFlatpak() && isServiceRegisteredOnSessionBus(QString::fromLatin1(kPortalService))) {
        auto bus = QDBusConnection::sessionBus();
        QVariantMap options;
        options.insert(QStringLiteral("reason"), QStringLiteral("Receive Alkemio messages in the background"));
        options.insert(QStringLiteral("autostart"), enabled);
        options.insert(QStringLiteral("background"), enabled);
        options.insert(QStringLiteral("commandline"),
                       QStringList{QStringLiteral("alkemio-desktop"), QStringLiteral("--minimized")});
        QDBusMessage msg = QDBusMessage::createMethodCall(
            QString::fromLatin1(kPortalService),
            QString::fromLatin1(kPortalPath),
            QString::fromLatin1(kPortalBackgroundIface),
            QStringLiteral("RequestBackground"));
        msg << QString() << options;
        bus.asyncCall(msg);
        return true;
    }

    const QString path = desktopFilePath();
    if (!enabled) {
        return !QFile::exists(path) || QFile::remove(path);
    }

    QDir autostartDir = QFileInfo(path).dir();
    if (!autostartDir.exists() && !autostartDir.mkpath(QStringLiteral("."))) {
        return false;
    }

    const QString execPath = QCoreApplication::applicationFilePath();
    const QByteArray content = QStringLiteral(
        "[Desktop Entry]\n"
        "Type=Application\n"
        "Name=Alkemio Messenger\n"
        "Comment=Alkemio Messenger\n"
        "Exec=\"%1\" --minimized\n"
        "Icon=io.alkem.messenger\n"
        "Terminal=false\n"
        "X-GNOME-Autostart-enabled=true\n")
                                   .arg(execPath)
                                   .toUtf8();

    QSaveFile out(path);
    if (!out.open(QIODevice::WriteOnly)) {
        return false;
    }
    return out.write(content) == content.size() && out.commit();
}

namespace {

class LinuxPlatformShim final : public PlatformShim {
public:
    LinuxPlatformShim(const QString &profileName, const QString &fallbackDir) {
        secureStore = std::make_unique<LinuxSecureStore>(profileName, fallbackDir);
        appearance = std::make_unique<LinuxAppearanceShim>();
        notifier = std::make_unique<LinuxNotificationShim>();
        appBadge = std::make_unique<LinuxAppBadgeShim>();
        autostart = std::make_unique<LinuxAutostartShim>();
    }

    bool openExternalUrl(const QUrl &url) override {
        return QDesktopServices::openUrl(url);
    }

    QString platformName() const override {
        return isRunningInFlatpak() ? QStringLiteral("linux-flatpak") : QStringLiteral("linux");
    }
};

} // namespace

std::unique_ptr<PlatformShim> createPlatformShim(const QString &profileName,
                                                 const QString &fallbackDir) {
    return std::make_unique<LinuxPlatformShim>(profileName, fallbackDir);
}

std::unique_ptr<SecureStoreShim> createSecureStoreShim(const QString &profileName,
                                                       const QString &fallbackDir) {
    return std::make_unique<LinuxSecureStore>(profileName, fallbackDir);
}

} // namespace alkemio::platform
