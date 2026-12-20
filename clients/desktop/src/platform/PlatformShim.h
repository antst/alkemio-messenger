#pragma once

#include <QObject>
#include <QString>
#include <QUrl>
#include <memory>
#include <optional>

class QWindow;

namespace alkemio::platform {

struct SecureStoreResult {
    bool ok = true;
    std::optional<QString> value;
    QString errorMessage;
};

/// Cross-platform encrypted key-value store matching `FfiSecureStore` (ADR-0008 / Clarity §7.4).
class SecureStoreShim {
public:
    virtual ~SecureStoreShim() = default;

    virtual SecureStoreResult get(const QString &key) = 0;
    virtual SecureStoreResult set(const QString &key, const QString &value) = 0;
    virtual SecureStoreResult remove(const QString &key) = 0;

    /// Stable namespace identifier passed to Rust `TokenManager::StoreWriterLease`.
    virtual QString writerScopeId() const = 0;
};

/// OS appearance, high-contrast, and reduce-motion preferences (Clarity §7.4).
class AppearanceShim : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool prefersDark READ prefersDark NOTIFY appearanceChanged)
    Q_PROPERTY(bool prefersReducedMotion READ prefersReducedMotion NOTIFY appearanceChanged)
    Q_PROPERTY(bool prefersHighContrast READ prefersHighContrast NOTIFY appearanceChanged)

public:
    explicit AppearanceShim(QObject *parent = nullptr) : QObject(parent) {}
    ~AppearanceShim() override = default;

    virtual bool prefersDark() const = 0;
    virtual bool prefersReducedMotion() const = 0;
    virtual bool prefersHighContrast() const = 0;

signals:
    void appearanceChanged();
};

/// Desktop notification delivery (D-Bus / portal on Linux, WinRT Toast on Windows).
class NotificationShim : public QObject {
    Q_OBJECT
public:
    explicit NotificationShim(QObject *parent = nullptr) : QObject(parent) {}
    ~NotificationShim() override = default;

    virtual bool supportsPermissionQuery() const = 0;
    virtual void showNotification(const QString &chatId,
                                  const QString &title,
                                  const QString &body,
                                  bool isIncomingCall = false) = 0;
    virtual void clearChatNotifications(const QString &chatId) = 0;

signals:
    void notificationActivated(const QString &chatId);
    void callActionTriggered(const QString &chatId, bool accept);
};

/// App badge & tray icon shim (Clarity §7.4: taskbar/launcher count + tray + "(N) Alkemio Messenger" fallback).
class AppBadgeShim : public QObject {
    Q_OBJECT
public:
    explicit AppBadgeShim(QObject *parent = nullptr) : QObject(parent) {}
    ~AppBadgeShim() override = default;

    virtual void setUnreadCount(int count) = 0;
    virtual int unreadCount() const = 0;
    virtual bool isTrayAvailable() const { return false; }

    /// Guaranteed cross-desktop fallback: `"(3) Alkemio Messenger"` when count > 0, `"Alkemio Messenger"` at zero.
    static QString formatWindowTitle(int unreadCount, const QString &baseTitle = QStringLiteral("Alkemio Messenger")) {
        if (unreadCount <= 0) {
            return baseTitle;
        }
        return QStringLiteral("(%1) %2").arg(unreadCount).arg(baseTitle);
    }

signals:
    void trayActivateRequested();
    void trayQuitRequested();
};

/// Launch-at-login shim (`~/.config/autostart` on Linux, Startup task / registry on Windows).
class AutostartShim {
public:
    virtual ~AutostartShim() = default;
    virtual bool isEnabled() const = 0;
    virtual bool setEnabled(bool enabled) = 0;
};

/// Aggregate OS shim container injected into `AlkemioController`.
struct PlatformShim {
    std::unique_ptr<SecureStoreShim> secureStore;
    std::unique_ptr<AppearanceShim> appearance;
    std::unique_ptr<NotificationShim> notifier;
    std::unique_ptr<AppBadgeShim> appBadge;
    std::unique_ptr<AutostartShim> autostart;

    virtual ~PlatformShim() = default;
    virtual bool openExternalUrl(const QUrl &url) = 0;
    virtual QString platformName() const = 0;
    /// Syncs native OS window chrome (e.g., Windows 11 DWM dark titlebar) with the active theme.
    virtual void applyWindowTheme(QWindow * /*window*/, bool /*darkMode*/) {}
};

std::unique_ptr<PlatformShim> createPlatformShim(const QString &profileName = QStringLiteral("default"),
                                                 const QString &fallbackDir = QString());

/// Thread-safe factory creating ONLY the OS credential store (zero Qt widgets/tray/D-Bus).
std::unique_ptr<SecureStoreShim> createSecureStoreShim(const QString &profileName = QStringLiteral("default"),
                                                       const QString &fallbackDir = QString());

} // namespace alkemio::platform
