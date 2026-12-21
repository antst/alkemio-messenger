#pragma once

#include "bridge/BackendTypes.h"

#include <QMediaDevices>
#include <QObject>
#include <QString>
#include <QVariantList>
#include <QVector>

namespace alkemio::platform {

/// Live Qt Multimedia (`QMediaDevices`) audio input/output & camera manager.
/// Supports explicit "System Default" (`""`) live OS-default following, automatic
/// disconnect fallback to "System Default", and QSettings persistence across restarts.
class MediaDeviceManager : public QObject {
    Q_OBJECT
    Q_PROPERTY(QVariantList audioInputs READ audioInputs NOTIFY devicesChanged)
    Q_PROPERTY(QVariantList audioOutputs READ audioOutputs NOTIFY devicesChanged)
    Q_PROPERTY(QVariantList videoInputs READ videoInputs NOTIFY devicesChanged)
    Q_PROPERTY(QString selectedAudioInputId READ selectedAudioInputId NOTIFY selectedDevicesChanged)
    Q_PROPERTY(QString selectedAudioOutputId READ selectedAudioOutputId NOTIFY selectedDevicesChanged)
    Q_PROPERTY(QString selectedVideoInputId READ selectedVideoInputId NOTIFY selectedDevicesChanged)
    Q_PROPERTY(QString effectiveAudioInputId READ effectiveAudioInputId NOTIFY selectedDevicesChanged)
    Q_PROPERTY(QString effectiveAudioOutputId READ effectiveAudioOutputId NOTIFY selectedDevicesChanged)
    Q_PROPERTY(QString effectiveVideoInputId READ effectiveVideoInputId NOTIFY selectedDevicesChanged)
    Q_PROPERTY(QString selectedAudioInputLabel READ selectedAudioInputLabel NOTIFY selectedDevicesChanged)
    Q_PROPERTY(QString selectedAudioOutputLabel READ selectedAudioOutputLabel NOTIFY selectedDevicesChanged)
    Q_PROPERTY(QString selectedVideoInputLabel READ selectedVideoInputLabel NOTIFY selectedDevicesChanged)
    Q_PROPERTY(QString systemDefaultAudioInputLabel READ systemDefaultAudioInputLabel NOTIFY devicesChanged)
    Q_PROPERTY(QString systemDefaultAudioOutputLabel READ systemDefaultAudioOutputLabel NOTIFY devicesChanged)
    Q_PROPERTY(QString systemDefaultVideoInputLabel READ systemDefaultVideoInputLabel NOTIFY devicesChanged)

public:
    explicit MediaDeviceManager(QObject *parent = nullptr);
    ~MediaDeviceManager() override = default;

    QVariantList audioInputs() const { return m_audioInputs; }
    QVariantList audioOutputs() const { return m_audioOutputs; }
    QVariantList videoInputs() const { return m_videoInputs; }

    /// User preference (`""` means explicit "System Default").
    QString selectedAudioInputId() const { return m_selectedAudioInputId; }
    QString selectedAudioOutputId() const { return m_selectedAudioOutputId; }
    QString selectedVideoInputId() const { return m_selectedVideoInputId; }

    /// Resolved concrete device ID (follows OS default live when preference is `""`).
    QString effectiveAudioInputId() const { return m_effectiveAudioInputId; }
    QString effectiveAudioOutputId() const { return m_effectiveAudioOutputId; }
    QString effectiveVideoInputId() const { return m_effectiveVideoInputId; }

    QString selectedAudioInputLabel() const;
    QString selectedAudioOutputLabel() const;
    QString selectedVideoInputLabel() const;

    QString systemDefaultAudioInputLabel() const;
    QString systemDefaultAudioOutputLabel() const;
    QString systemDefaultVideoInputLabel() const;

    Q_INVOKABLE void refreshDevices();
    Q_INVOKABLE void selectAudioInput(const QString &deviceId);
    Q_INVOKABLE void selectAudioOutput(const QString &deviceId);
    Q_INVOKABLE void selectVideoInput(const QString &deviceId);

    void setPersistenceEnabled(bool enabled);
    void loadPersistedSelection(const QString &overrideIniPath = QString());

    /// Override audio input/output lists with authoritative WebRTC device GUIDs from
    /// `call_media_audio_devices()` so `call_media_set_audio_input/output` receives exact GUIDs.
    void applyExternalAudioDevices(const QVector<alkemio::bridge::CallAudioDeviceDto> &inputs,
                                   const QVector<alkemio::bridge::CallAudioDeviceDto> &outputs);
    void applyDemoVideoDevices(const QVariantList &cameras);
    void clearExternalAudioDevices();
    bool usingExternalAudioDevices() const { return m_usingExternalAudio; }

signals:
    void devicesChanged();
    void osAudioDevicesChanged();
    void selectedDevicesChanged();
    void selectedAudioDevicesChanged();
    void selectedVideoDeviceChanged();

private:
    static QString findLabelFor(const QVariantList &list, const QString &deviceId, const QString &fallback);
    static QString formatSystemDefaultLabel(const QVariantList &list);
    static bool containsDevice(const QVariantList &list, const QString &deviceId);
    static QString defaultDeviceId(const QVariantList &list);
    void reconcileSelections(bool includeAudio, bool includeVideo);
    void saveSelectionKey(const QString &key, const QString &value);

    QMediaDevices m_mediaDevices;
    QVariantList m_audioInputs;
    QVariantList m_audioOutputs;
    QVariantList m_videoInputs;

    // User preferences (`""` == "System Default")
    QString m_selectedAudioInputId;
    QString m_selectedAudioOutputId;
    QString m_selectedVideoInputId;

    // Resolved active concrete device IDs (updated live when OS default changes or device disconnects)
    QString m_effectiveAudioInputId;
    QString m_effectiveAudioOutputId;
    QString m_effectiveVideoInputId;

    // Persisted IDs pending match against external WebRTC audio GUIDs or hotplugged cameras
    QString m_pendingPersistedAudioInputId;
    QString m_pendingPersistedAudioOutputId;
    QString m_pendingPersistedVideoInputId;

    bool m_usingExternalAudio = false;
    bool m_persistEnabled = false;
    QString m_settingsIniPath;
};

} // namespace alkemio::platform
