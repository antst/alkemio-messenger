#pragma once

#include "platform/PlatformShim.h"

#include <QMutex>
#include <QString>

namespace alkemio::platform {

/// Linux Secret Service (`libsecret-1`) credential store with a defined `0600` atomic file
/// fallback for headless / minimal-WM sessions where no Secret Service keyring daemon runs
/// (Clarity §7.4).
class LinuxSecureStore final : public SecureStoreShim {
public:
    explicit LinuxSecureStore(QString profileName,
                              QString fallbackDir = QString(),
                              bool forceFileFallback = false);
    ~LinuxSecureStore() override = default;

    SecureStoreResult get(const QString &key) override;
    SecureStoreResult set(const QString &key, const QString &value) override;
    SecureStoreResult remove(const QString &key) override;
    QString writerScopeId() const override;

    bool usingFileFallback() const { return m_usingFallback; }
    QString fallbackFilePath() const;

private:
    bool probeSecretService() const;
    SecureStoreResult getFromFallback(const QString &key);
    SecureStoreResult setInFallback(const QString &key, const QString &value);
    SecureStoreResult removeFromFallback(const QString &key);

    QString m_profileName;
    QString m_fallbackDir;
    bool m_usingFallback = false;
    QMutex m_mutex;
};

} // namespace alkemio::platform
