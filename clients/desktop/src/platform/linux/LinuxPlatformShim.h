#pragma once

#include "platform/PlatformShim.h"

#include <QHash>
#include <QMenu>
#include <QSystemTrayIcon>
#include <QtDBus/QDBusVariant>
#include <memory>

namespace alkemio::platform {

class LinuxAppearanceShim final : public AppearanceShim {
    Q_OBJECT
public:
    explicit LinuxAppearanceShim(QObject *parent = nullptr);

    bool prefersDark() const override { return m_prefersDark; }
    bool prefersReducedMotion() const override { return m_prefersReducedMotion; }
    bool prefersHighContrast() const override { return m_prefersHighContrast; }

private slots:
    void onPortalSettingChanged(const QString &ns, const QString &key, const QDBusVariant &value);

private:
    void queryPortalSettings();

    bool m_prefersDark = false;
    bool m_prefersReducedMotion = false;
    bool m_prefersHighContrast = false;
};

class LinuxNotificationShim final : public NotificationShim {
    Q_OBJECT
public:
    explicit LinuxNotificationShim(QObject *parent = nullptr);

    bool supportsPermissionQuery() const override { return false; }
    void showNotification(const QString &chatId,
                          const QString &title,
                          const QString &body,
                          bool isIncomingCall = false) override;
    void clearChatNotifications(const QString &chatId) override;

private slots:
    void onActionInvoked(quint32 notificationId, const QString &actionKey);
    void onNotificationClosed(quint32 notificationId, quint32 reason);
    void onPortalActionInvoked(const QString &id, const QString &action, const QVariantList &parameter);

private:
    bool usePortalNotifications() const;
    QHash<QString, quint32> m_chatToNotificationId;
    QHash<quint32, QString> m_notificationIdToChat;
};

class LinuxAppBadgeShim final : public AppBadgeShim {
    Q_OBJECT
public:
    explicit LinuxAppBadgeShim(QObject *parent = nullptr);

    void setUnreadCount(int count) override;
    int unreadCount() const override { return m_unreadCount; }
    bool isTrayAvailable() const override { return m_trayIcon != nullptr && QSystemTrayIcon::isSystemTrayAvailable(); }

private:
    void initTrayIfAvailable();
    void emitUnityLauncherUpdate(int count);

    int m_unreadCount = 0;
    std::unique_ptr<QMenu> m_trayMenu;
    std::unique_ptr<QSystemTrayIcon> m_trayIcon;
};

class LinuxAutostartShim final : public AutostartShim {
public:
    explicit LinuxAutostartShim(QString configRoot = QString());

    bool isEnabled() const override;
    bool setEnabled(bool enabled) override;
    QString desktopFilePath() const;

private:
    QString m_configRoot;
};

} // namespace alkemio::platform
