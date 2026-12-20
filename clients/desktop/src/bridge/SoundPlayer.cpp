#include "bridge/SoundPlayer.h"

#include <QDataStream>
#include <QDir>
#include <QFile>
#include <QStandardPaths>
#include <QtMath>

namespace alkemio::bridge {

SoundPlayer::SoundPlayer(QObject *parent) : QObject(parent) {}

QString SoundPlayer::soundKey(NotificationSound sound) {
    switch (sound) {
    case NotificationSound::Default: return QStringLiteral("default");
    case NotificationSound::Pop: return QStringLiteral("pop");
    case NotificationSound::Bell: return QStringLiteral("bell");
    case NotificationSound::Soft: return QStringLiteral("soft");
    case NotificationSound::None: return QStringLiteral("none");
    }
    return QStringLiteral("default");
}

NotificationSound SoundPlayer::soundFromKey(const QString &key) {
    if (key == QLatin1String("pop")) return NotificationSound::Pop;
    if (key == QLatin1String("bell")) return NotificationSound::Bell;
    if (key == QLatin1String("soft")) return NotificationSound::Soft;
    if (key == QLatin1String("none")) return NotificationSound::None;
    return NotificationSound::Default;
}

void SoundPlayer::play(NotificationSound sound) {
    if (sound == NotificationSound::None) {
        return;
    }
    // Skip audio device initialization in headless/offscreen CI runs.
    if (qEnvironmentVariable("QT_QPA_PLATFORM") == QLatin1String("offscreen")) {
        return;
    }
    const QUrl url = ensureSoundFile(sound);
    if (!url.isValid()) {
        return;
    }
    if (!m_effect) {
        m_effect = std::make_unique<QSoundEffect>(this);
        m_effect->setVolume(0.55f);
    }
    m_effect->setSource(url);
    m_effect->play();
}

QUrl SoundPlayer::ensureSoundFile(NotificationSound sound) {
    const int key = static_cast<int>(sound);
    if (m_cachedUrls.contains(key)) {
        return m_cachedUrls.value(key);
    }
    QString baseDir = QStandardPaths::writableLocation(QStandardPaths::CacheLocation);
    if (baseDir.isEmpty()) {
        baseDir = QDir::tempPath();
    }
    const QString soundsDir = QDir(baseDir).filePath(QStringLiteral("alkemio-sounds"));
    QDir().mkpath(soundsDir);
    const QString path = QDir(soundsDir).filePath(QStringLiteral("clarity-%1.wav").arg(soundKey(sound)));
    if (!QFile::exists(path)) {
        QFile f(path);
        if (f.open(QIODevice::WriteOnly)) {
            f.write(synthesizeWav(sound));
            f.close();
        }
    }
    const QUrl url = QUrl::fromLocalFile(path);
    m_cachedUrls.insert(key, url);
    return url;
}

QByteArray SoundPlayer::synthesizeWav(NotificationSound sound) {
    constexpr int sampleRate = 22050;
    const double durationSec = (sound == NotificationSound::Pop) ? 0.14 : 0.28;
    const int numSamples = static_cast<int>(sampleRate * durationSec);
    const quint32 dataBytes = static_cast<quint32>(numSamples * 2);

    QByteArray out;
    out.reserve(44 + static_cast<int>(dataBytes));
    QDataStream ds(&out, QIODevice::WriteOnly);
    ds.setByteOrder(QDataStream::LittleEndian);

    // Standard 16-bit mono PCM WAV header
    ds.writeRawData("RIFF", 4);
    ds << static_cast<quint32>(36 + dataBytes);
    ds.writeRawData("WAVE", 4);
    ds.writeRawData("fmt ", 4);
    ds << static_cast<quint32>(16); // PCM chunk size
    ds << static_cast<quint16>(1);  // PCM format
    ds << static_cast<quint16>(1);  // Mono
    ds << static_cast<quint32>(sampleRate);
    ds << static_cast<quint32>(sampleRate * 2);
    ds << static_cast<quint16>(2);  // Block align
    ds << static_cast<quint16>(16); // Bits per sample
    ds.writeRawData("data", 4);
    ds << dataBytes;

    for (int i = 0; i < numSamples; ++i) {
        const double t = static_cast<double>(i) / sampleRate;
        double s = 0.0;
        switch (sound) {
        case NotificationSound::Default: {
            // Warm two-note clarity chime (A5 -> C#6)
            const double env1 = qExp(-t * 14.0) * qMin(1.0, t / 0.008);
            const double t2 = qMax(0.0, t - 0.09);
            const double env2 = (t >= 0.09) ? (qExp(-t2 * 12.0) * qMin(1.0, t2 / 0.008)) : 0.0;
            s = 0.42 * env1 * qSin(2.0 * M_PI * 880.0 * t) +
                0.38 * env2 * qSin(2.0 * M_PI * 1108.73 * t2);
            break;
        }
        case NotificationSound::Pop: {
            // Crisp rising bubble pop
            const double freq = 520.0 + 480.0 * (t / durationSec);
            const double env = qExp(-t * 28.0) * qMin(1.0, t / 0.004);
            s = 0.55 * env * qSin(2.0 * M_PI * freq * t);
            break;
        }
        case NotificationSound::Bell: {
            // Clear harmonic bell
            const double env = qExp(-t * 9.0) * qMin(1.0, t / 0.005);
            s = 0.36 * env * (qSin(2.0 * M_PI * 1046.5 * t) + 0.35 * qSin(2.0 * M_PI * 2093.0 * t));
            break;
        }
        case NotificationSound::Soft: {
            // Gentle mellow pluck
            const double env = qExp(-t * 13.0) * qMin(1.0, t / 0.015);
            s = 0.40 * env * qSin(2.0 * M_PI * 659.25 * t);
            break;
        }
        case NotificationSound::None:
            break;
        }
        const qint16 sample = static_cast<qint16>(qBound(-32767.0, s * 32767.0, 32767.0));
        ds << sample;
    }
    return out;
}

} // namespace alkemio::bridge
