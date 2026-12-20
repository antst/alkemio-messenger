#pragma once

#include "bridge/BackendTypes.h"

#include <QHash>
#include <QObject>
#include <QSoundEffect>
#include <QUrl>
#include <memory>

namespace alkemio::bridge {

/// Synthesizes and plays bundled app-local Clarity notification chimes via `QSoundEffect`
/// (zero external audio asset dependencies; degrades silently in headless/offscreen runs).
class SoundPlayer final : public QObject {
    Q_OBJECT
public:
    explicit SoundPlayer(QObject *parent = nullptr);

    void play(NotificationSound sound);
    static QString soundKey(NotificationSound sound);
    static NotificationSound soundFromKey(const QString &key);

private:
    QUrl ensureSoundFile(NotificationSound sound);
    static QByteArray synthesizeWav(NotificationSound sound);

    QHash<int, QUrl> m_cachedUrls;
    std::unique_ptr<QSoundEffect> m_effect;
};

} // namespace alkemio::bridge
