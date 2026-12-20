#pragma once

#include <QMediaDevices>
#include <QObject>
#include <QString>
#include <QVariantList>

namespace alkemio::platform {

/// Live Qt Multimedia (`QMediaDevices`) audio input/output & camera manager.
/// Automatically tracks USB/Bluetooth device hotplugging and preserves safe
/// fallback to OS default devices when a selected device is disconnected.
class MediaDeviceManager : public QObject {
    Q_OBJECT
    Q_PROPERTY(QVariantList audioInputs READ audioInputs NOTIFY devicesChanged)
    Q_PROPERTY(QVariantList audioOutputs READ audioOutputs NOTIFY devicesChanged)
    Q_PROPERTY(QVariantList videoInputs READ videoInputs NOTIFY devicesChanged)
    Q_PROPERTY(QString selectedAudioInputId READ selectedAudioInputId NOTIFY selectedDevicesChanged)
    Q_PROPERTY(QString selectedAudioOutputId READ selectedAudioOutputId NOTIFY selectedDevicesChanged)
    Q_PROPERTY(QString selectedVideoInputId READ selectedVideoInputId NOTIFY selectedDevicesChanged)
    Q_PROPERTY(QString selectedAudioInputLabel READ selectedAudioInputLabel NOTIFY selectedDevicesChanged)
    Q_PROPERTY(QString selectedAudioOutputLabel READ selectedAudioOutputLabel NOTIFY selectedDevicesChanged)
    Q_PROPERTY(QString selectedVideoInputLabel READ selectedVideoInputLabel NOTIFY selectedDevicesChanged)

public:
    explicit MediaDeviceManager(QObject *parent = nullptr);
    ~MediaDeviceManager() override = default;

    QVariantList audioInputs() const { return m_audioInputs; }
    QVariantList audioOutputs() const { return m_audioOutputs; }
    QVariantList videoInputs() const { return m_videoInputs; }

    QString selectedAudioInputId() const { return m_selectedAudioInputId; }
    QString selectedAudioOutputId() const { return m_selectedAudioOutputId; }
    QString selectedVideoInputId() const { return m_selectedVideoInputId; }

    QString selectedAudioInputLabel() const;
    QString selectedAudioOutputLabel() const;
    QString selectedVideoInputLabel() const;

    Q_INVOKABLE void refreshDevices();
    Q_INVOKABLE void selectAudioInput(const QString &deviceId);
    Q_INVOKABLE void selectAudioOutput(const QString &deviceId);
    Q_INVOKABLE void selectVideoInput(const QString &deviceId);

signals:
    void devicesChanged();
    void selectedDevicesChanged();

private:
    static QString findLabelFor(const QVariantList &list, const QString &deviceId, const QString &fallback);
    static bool containsDevice(const QVariantList &list, const QString &deviceId);
    static QString defaultDeviceId(const QVariantList &list);

    QMediaDevices m_mediaDevices;
    QVariantList m_audioInputs;
    QVariantList m_audioOutputs;
    QVariantList m_videoInputs;

    QString m_selectedAudioInputId;
    QString m_selectedAudioOutputId;
    QString m_selectedVideoInputId;
};

} // namespace alkemio::platform
