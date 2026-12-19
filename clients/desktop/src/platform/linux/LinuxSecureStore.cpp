#include "platform/linux/LinuxSecureStore.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSaveFile>
#include <QStandardPaths>
#include <QtDBus/QDBusConnection>
#include <QtDBus/QDBusConnectionInterface>

#undef signals
#include <libsecret/secret.h>

namespace alkemio::platform {

namespace {

const SecretSchema *alkemioSecretSchema() {
    static const SecretSchema kSchema = {
        "io.alkem.messenger.session",
        SECRET_SCHEMA_NONE,
        {
            {"profile", SECRET_SCHEMA_ATTRIBUTE_STRING},
            {"key", SECRET_SCHEMA_ATTRIBUTE_STRING},
            {nullptr, static_cast<SecretSchemaAttributeType>(0)},
        },
        0,
        nullptr,
        nullptr,
        nullptr,
        nullptr,
        nullptr,
        nullptr,
        nullptr,
    };
    return &kSchema;
}

} // namespace

LinuxSecureStore::LinuxSecureStore(QString profileName,
                                   QString fallbackDir,
                                   bool forceFileFallback)
    : m_profileName(profileName.isEmpty() ? QStringLiteral("default") : std::move(profileName)),
      m_fallbackDir(std::move(fallbackDir)) {
    if (m_fallbackDir.isEmpty()) {
        m_fallbackDir = QStandardPaths::writableLocation(QStandardPaths::AppDataLocation);
    }
    m_usingFallback = forceFileFallback || !probeSecretService();
}

bool LinuxSecureStore::probeSecretService() const {
    const auto bus = QDBusConnection::sessionBus();
    if (!bus.isConnected() || !bus.interface()) {
        return false;
    }
    // Inside Flatpak, libsecret (>= 0.20) transparently uses org.freedesktop.portal.Secret
    // via org.freedesktop.portal.Desktop with zero host D-Bus holes.
    if (QFile::exists(QStringLiteral("/.flatpak-info"))) {
        return bus.interface()->isServiceRegistered(QStringLiteral("org.freedesktop.portal.Desktop"));
    }
    return bus.interface()->isServiceRegistered(QStringLiteral("org.freedesktop.secrets"));
}

QString LinuxSecureStore::writerScopeId() const {
    if (m_usingFallback) {
        return QStringLiteral("file:%1").arg(QFileInfo(fallbackFilePath()).absoluteFilePath());
    }
    if (QFile::exists(QStringLiteral("/.flatpak-info"))) {
        return QStringLiteral("flatpak-secret:io.alkem.messenger:%1").arg(m_profileName);
    }
    return QStringLiteral("libsecret:io.alkem.messenger:%1").arg(m_profileName);
}

QString LinuxSecureStore::fallbackFilePath() const {
    return QDir(m_fallbackDir).filePath(QStringLiteral("credentials.%1.json").arg(m_profileName));
}

SecureStoreResult LinuxSecureStore::get(const QString &key) {
    QMutexLocker locker(&m_mutex);
    if (m_usingFallback) {
        return getFromFallback(key);
    }

    GError *error = nullptr;
    const QByteArray profileUtf8 = m_profileName.toUtf8();
    const QByteArray keyUtf8 = key.toUtf8();
    gchar *secret = secret_password_lookup_sync(
        alkemioSecretSchema(),
        nullptr,
        &error,
        "profile", profileUtf8.constData(),
        "key", keyUtf8.constData(),
        nullptr);

    if (error != nullptr) {
        const QString msg = QString::fromUtf8(error->message);
        g_error_free(error);
        return SecureStoreResult{false, std::nullopt, msg};
    }

    if (secret == nullptr) {
        return SecureStoreResult{true, std::nullopt, QString()};
    }

    const QString value = QString::fromUtf8(secret);
    secret_password_free(secret);
    return SecureStoreResult{true, value, QString()};
}

SecureStoreResult LinuxSecureStore::set(const QString &key, const QString &value) {
    QMutexLocker locker(&m_mutex);
    if (m_usingFallback) {
        return setInFallback(key, value);
    }

    GError *error = nullptr;
    const QByteArray profileUtf8 = m_profileName.toUtf8();
    const QByteArray keyUtf8 = key.toUtf8();
    const QByteArray valUtf8 = value.toUtf8();
    const QByteArray label = QStringLiteral("Alkemio (%1/%2)").arg(m_profileName, key).toUtf8();

    const gboolean stored = secret_password_store_sync(
        alkemioSecretSchema(),
        SECRET_COLLECTION_DEFAULT,
        label.constData(),
        valUtf8.constData(),
        nullptr,
        &error,
        "profile", profileUtf8.constData(),
        "key", keyUtf8.constData(),
        nullptr);

    if (error != nullptr) {
        const QString msg = QString::fromUtf8(error->message);
        g_error_free(error);
        return SecureStoreResult{false, std::nullopt, msg};
    }
    if (!stored) {
        return SecureStoreResult{false, std::nullopt, QStringLiteral("secret_password_store_sync returned false")};
    }
    return SecureStoreResult{true, std::nullopt, QString()};
}

SecureStoreResult LinuxSecureStore::remove(const QString &key) {
    QMutexLocker locker(&m_mutex);
    if (m_usingFallback) {
        return removeFromFallback(key);
    }

    GError *error = nullptr;
    const QByteArray profileUtf8 = m_profileName.toUtf8();
    const QByteArray keyUtf8 = key.toUtf8();
    secret_password_clear_sync(
        alkemioSecretSchema(),
        nullptr,
        &error,
        "profile", profileUtf8.constData(),
        "key", keyUtf8.constData(),
        nullptr);

    if (error != nullptr) {
        const QString msg = QString::fromUtf8(error->message);
        g_error_free(error);
        return SecureStoreResult{false, std::nullopt, msg};
    }
    return SecureStoreResult{true, std::nullopt, QString()};
}

SecureStoreResult LinuxSecureStore::getFromFallback(const QString &key) {
    QFile file(fallbackFilePath());
    if (!file.exists()) {
        return SecureStoreResult{true, std::nullopt, QString()};
    }
    if (!file.open(QIODevice::ReadOnly)) {
        return SecureStoreResult{false, std::nullopt, file.errorString()};
    }
    const QJsonDocument doc = QJsonDocument::fromJson(file.readAll());
    if (!doc.isObject()) {
        return SecureStoreResult{false, std::nullopt, QStringLiteral("corrupt fallback credential store")};
    }
    const QJsonObject obj = doc.object();
    if (!obj.contains(key)) {
        return SecureStoreResult{true, std::nullopt, QString()};
    }
    return SecureStoreResult{true, obj.value(key).toString(), QString()};
}

SecureStoreResult LinuxSecureStore::setInFallback(const QString &key, const QString &value) {
    QDir dir(m_fallbackDir);
    if (!dir.exists() && !dir.mkpath(QStringLiteral("."))) {
        return SecureStoreResult{false, std::nullopt, QStringLiteral("unable to create fallback credential dir")};
    }
    QFile::setPermissions(m_fallbackDir,
                          QFileDevice::ReadOwner | QFileDevice::WriteOwner | QFileDevice::ExeOwner);

    QJsonObject obj;
    QFile existing(fallbackFilePath());
    if (existing.exists() && existing.open(QIODevice::ReadOnly)) {
        const QJsonDocument doc = QJsonDocument::fromJson(existing.readAll());
        if (doc.isObject()) {
            obj = doc.object();
        }
    }
    obj.insert(key, value);

    QSaveFile out(fallbackFilePath());
    if (!out.open(QIODevice::WriteOnly)) {
        return SecureStoreResult{false, std::nullopt, out.errorString()};
    }
    out.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);
    const QByteArray payload = QJsonDocument(obj).toJson(QJsonDocument::Compact);
    if (out.write(payload) != payload.size() || !out.commit()) {
        return SecureStoreResult{false, std::nullopt, out.errorString()};
    }
    QFile::setPermissions(fallbackFilePath(), QFileDevice::ReadOwner | QFileDevice::WriteOwner);
    return SecureStoreResult{true, std::nullopt, QString()};
}

SecureStoreResult LinuxSecureStore::removeFromFallback(const QString &key) {
    QFile existing(fallbackFilePath());
    if (!existing.exists()) {
        return SecureStoreResult{true, std::nullopt, QString()};
    }
    if (!existing.open(QIODevice::ReadOnly)) {
        return SecureStoreResult{false, std::nullopt, existing.errorString()};
    }
    QJsonObject obj;
    const QJsonDocument doc = QJsonDocument::fromJson(existing.readAll());
    if (doc.isObject()) {
        obj = doc.object();
    }
    obj.remove(key);

    QSaveFile out(fallbackFilePath());
    if (!out.open(QIODevice::WriteOnly)) {
        return SecureStoreResult{false, std::nullopt, out.errorString()};
    }
    out.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);
    const QByteArray payload = QJsonDocument(obj).toJson(QJsonDocument::Compact);
    if (out.write(payload) != payload.size() || !out.commit()) {
        return SecureStoreResult{false, std::nullopt, out.errorString()};
    }
    QFile::setPermissions(fallbackFilePath(), QFileDevice::ReadOwner | QFileDevice::WriteOwner);
    return SecureStoreResult{true, std::nullopt, QString()};
}

} // namespace alkemio::platform
