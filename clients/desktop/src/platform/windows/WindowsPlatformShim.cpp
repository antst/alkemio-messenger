#include "platform/windows/WindowsPlatformShim.h"

#ifdef Q_OS_WIN
#include <QCoreApplication>
#include <QDesktopServices>
#include <QDir>
#include <QGuiApplication>
#include <QSettings>
#include <QStyleHints>
#include <QSystemTrayIcon>
#include <QWindow>
#include <windows.h>
#include <dwmapi.h>
#include <wincred.h>

namespace alkemio::platform {

namespace {

class WindowsSecureStore final : public SecureStoreShim {
public:
    explicit WindowsSecureStore(QString profileName)
        : m_profileName(profileName.isEmpty() ? QStringLiteral("default") : std::move(profileName)) {}

    QString targetName(const QString &key) const {
        return QStringLiteral("AlkemioMessenger/%1/%2").arg(m_profileName, key);
    }

    SecureStoreResult get(const QString &key) override {
        const std::wstring target = targetName(key).toStdWString();
        PCREDENTIALW cred = nullptr;
        if (!CredReadW(target.c_str(), CRED_TYPE_GENERIC, 0, &cred)) {
            const DWORD err = GetLastError();
            if (err == ERROR_NOT_FOUND) {
                return SecureStoreResult{true, std::nullopt, QString()};
            }
            return SecureStoreResult{false, std::nullopt, QStringLiteral("CredReadW failed (%1)").arg(err)};
        }
        const QString val = QString::fromUtf8(
            reinterpret_cast<const char *>(cred->CredentialBlob),
            static_cast<qsizetype>(cred->CredentialBlobSize));
        CredFree(cred);
        return SecureStoreResult{true, val, QString()};
    }

    SecureStoreResult set(const QString &key, const QString &value) override {
        std::wstring target = targetName(key).toStdWString();
        QByteArray utf8 = value.toUtf8();
        CREDENTIALW cred{};
        cred.Type = CRED_TYPE_GENERIC;
        cred.TargetName = target.data();
        cred.CredentialBlobSize = static_cast<DWORD>(utf8.size());
        cred.CredentialBlob = reinterpret_cast<LPBYTE>(utf8.data());
        cred.Persist = CRED_PERSIST_LOCAL_MACHINE;
        if (!CredWriteW(&cred, 0)) {
            return SecureStoreResult{false, std::nullopt, QStringLiteral("CredWriteW failed (%1)").arg(GetLastError())};
        }
        return SecureStoreResult{true, std::nullopt, QString()};
    }

    SecureStoreResult remove(const QString &key) override {
        const std::wstring target = targetName(key).toStdWString();
        if (!CredDeleteW(target.c_str(), CRED_TYPE_GENERIC, 0)) {
            const DWORD err = GetLastError();
            if (err != ERROR_NOT_FOUND) {
                return SecureStoreResult{false, std::nullopt, QStringLiteral("CredDeleteW failed (%1)").arg(err)};
            }
        }
        return SecureStoreResult{true, std::nullopt, QString()};
    }

    QString writerScopeId() const override {
        return QStringLiteral("wincred:AlkemioMessenger:%1").arg(m_profileName);
    }

private:
    QString m_profileName;
};

class WindowsAppearanceShim final : public AppearanceShim {
public:
    explicit WindowsAppearanceShim(QObject *parent = nullptr) : AppearanceShim(parent) {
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
    }

    bool prefersDark() const override { return m_prefersDark; }
    bool prefersReducedMotion() const override { return false; }
    bool prefersHighContrast() const override { return false; }

private:
    bool m_prefersDark = false;
};

class WindowsNotificationShim final : public NotificationShim {
public:
    explicit WindowsNotificationShim(QObject *parent = nullptr) : NotificationShim(parent) {}
    bool supportsPermissionQuery() const override { return true; }
    void showNotification(const QString &, const QString &, const QString &, bool) override {}
    void clearChatNotifications(const QString &) override {}
};

class WindowsAppBadgeShim final : public AppBadgeShim {
public:
    explicit WindowsAppBadgeShim(QObject *parent = nullptr) : AppBadgeShim(parent) {}
    void setUnreadCount(int count) override { m_unreadCount = qMax(0, count); }
    int unreadCount() const override { return m_unreadCount; }
private:
    int m_unreadCount = 0;
};

class WindowsAutostartShim final : public AutostartShim {
public:
    bool isEnabled() const override {
        QSettings reg(QStringLiteral("HKEY_CURRENT_USER\\Software\\Microsoft\\Windows\\CurrentVersion\\Run"),
                      QSettings::NativeFormat);
        return reg.contains(QStringLiteral("Alkemio Messenger")) || reg.contains(QStringLiteral("Alkemio"));
    }

    bool setEnabled(bool enabled) override {
        QSettings reg(QStringLiteral("HKEY_CURRENT_USER\\Software\\Microsoft\\Windows\\CurrentVersion\\Run"),
                      QSettings::NativeFormat);
        if (enabled) {
            reg.remove(QStringLiteral("Alkemio"));
            const QString nativeExe = QDir::toNativeSeparators(QCoreApplication::applicationFilePath());
            reg.setValue(QStringLiteral("Alkemio Messenger"),
                         QStringLiteral("\"%1\" --minimized").arg(nativeExe));
        } else {
            reg.remove(QStringLiteral("Alkemio Messenger"));
            reg.remove(QStringLiteral("Alkemio"));
        }
        reg.sync();
        return reg.status() == QSettings::NoError;
    }
};

class WindowsPlatformShim final : public PlatformShim {
public:
    explicit WindowsPlatformShim(const QString &profileName) {
        secureStore = std::make_unique<WindowsSecureStore>(profileName);
        appearance = std::make_unique<WindowsAppearanceShim>();
        notifier = std::make_unique<WindowsNotificationShim>();
        appBadge = std::make_unique<WindowsAppBadgeShim>();
        autostart = std::make_unique<WindowsAutostartShim>();
    }

    bool openExternalUrl(const QUrl &url) override { return QDesktopServices::openUrl(url); }
    QString platformName() const override { return QStringLiteral("windows"); }

    void applyWindowTheme(QWindow *window, bool darkMode) override {
        if (!window) {
            return;
        }
        const HWND hwnd = reinterpret_cast<HWND>(window->winId());
        if (!hwnd) {
            return;
        }
        const BOOL useDark = darkMode ? TRUE : FALSE;
        // 20 = DWMWA_USE_IMMERSIVE_DARK_MODE (Windows 10 20H1+ & Windows 11);
        // 19 = legacy pre-20H1 Windows 10 attribute fallback.
        constexpr DWORD kDwmwaUseImmersiveDarkMode = 20;
        constexpr DWORD kDwmwaUseImmersiveDarkModeLegacy = 19;
        if (FAILED(DwmSetWindowAttribute(hwnd, kDwmwaUseImmersiveDarkMode, &useDark, sizeof(useDark)))) {
            (void)DwmSetWindowAttribute(hwnd, kDwmwaUseImmersiveDarkModeLegacy, &useDark, sizeof(useDark));
        }
    }
};

} // namespace

std::unique_ptr<PlatformShim> createPlatformShim(const QString &profileName, const QString &) {
    return std::make_unique<WindowsPlatformShim>(profileName);
}

std::unique_ptr<SecureStoreShim> createSecureStoreShim(const QString &profileName, const QString &) {
    return std::make_unique<WindowsSecureStore>(profileName);
}

} // namespace alkemio::platform
#endif
