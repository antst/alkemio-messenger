#include "platform/MediaDeviceManager.h"

#include <QAudioDevice>
#include <QCameraDevice>
#include <QVariantMap>

namespace alkemio::platform {

MediaDeviceManager::MediaDeviceManager(QObject *parent) : QObject(parent) {
    connect(&m_mediaDevices, &QMediaDevices::audioInputsChanged, this, &MediaDeviceManager::refreshDevices);
    connect(&m_mediaDevices, &QMediaDevices::audioOutputsChanged, this, &MediaDeviceManager::refreshDevices);
    connect(&m_mediaDevices, &QMediaDevices::videoInputsChanged, this, &MediaDeviceManager::refreshDevices);
    refreshDevices();
}

void MediaDeviceManager::refreshDevices() {
    if (!m_usingExternalAudio) {
        QVariantList inputs;
        const auto audioIns = QMediaDevices::audioInputs();
        for (const QAudioDevice &dev : audioIns) {
            QVariantMap m;
            m.insert(QStringLiteral("id"), QString::fromUtf8(dev.id().toBase64()));
            m.insert(QStringLiteral("rawId"), QString::fromUtf8(dev.id()));
            m.insert(QStringLiteral("description"), dev.description());
            m.insert(QStringLiteral("isDefault"), dev.isDefault());
            inputs.append(m);
        }

        QVariantList outputs;
        const auto audioOuts = QMediaDevices::audioOutputs();
        for (const QAudioDevice &dev : audioOuts) {
            QVariantMap m;
            m.insert(QStringLiteral("id"), QString::fromUtf8(dev.id().toBase64()));
            m.insert(QStringLiteral("rawId"), QString::fromUtf8(dev.id()));
            m.insert(QStringLiteral("description"), dev.description());
            m.insert(QStringLiteral("isDefault"), dev.isDefault());
            outputs.append(m);
        }

        m_audioInputs = std::move(inputs);
        m_audioOutputs = std::move(outputs);
    }

    QVariantList cameras;
    const auto videoIns = QMediaDevices::videoInputs();
    for (const QCameraDevice &cam : videoIns) {
        QVariantMap m;
        m.insert(QStringLiteral("id"), QString::fromUtf8(cam.id().toBase64()));
        m.insert(QStringLiteral("rawId"), QString::fromUtf8(cam.id()));
        m.insert(QStringLiteral("description"), cam.description());
        m.insert(QStringLiteral("isDefault"), cam.isDefault());
        cameras.append(m);
    }
    m_videoInputs = std::move(cameras);

    bool selectionChanged = false;
    if (m_selectedAudioInputId.isEmpty() || !containsDevice(m_audioInputs, m_selectedAudioInputId)) {
        const QString next = defaultDeviceId(m_audioInputs);
        if (next != m_selectedAudioInputId) {
            m_selectedAudioInputId = next;
            selectionChanged = true;
        }
    }
    if (m_selectedAudioOutputId.isEmpty() || !containsDevice(m_audioOutputs, m_selectedAudioOutputId)) {
        const QString next = defaultDeviceId(m_audioOutputs);
        if (next != m_selectedAudioOutputId) {
            m_selectedAudioOutputId = next;
            selectionChanged = true;
        }
    }
    if (m_selectedVideoInputId.isEmpty() || !containsDevice(m_videoInputs, m_selectedVideoInputId)) {
        const QString next = defaultDeviceId(m_videoInputs);
        if (next != m_selectedVideoInputId) {
            m_selectedVideoInputId = next;
            selectionChanged = true;
        }
    }

    emit devicesChanged();
    if (selectionChanged) {
        emit selectedDevicesChanged();
    }
}

void MediaDeviceManager::selectAudioInput(const QString &deviceId) {
    if (deviceId == m_selectedAudioInputId) {
        return;
    }
    if (!deviceId.isEmpty() && !containsDevice(m_audioInputs, deviceId)) {
        return;
    }
    m_selectedAudioInputId = deviceId;
    emit selectedAudioDevicesChanged();
    emit selectedDevicesChanged();
}

void MediaDeviceManager::selectAudioOutput(const QString &deviceId) {
    if (deviceId == m_selectedAudioOutputId) {
        return;
    }
    if (!deviceId.isEmpty() && !containsDevice(m_audioOutputs, deviceId)) {
        return;
    }
    m_selectedAudioOutputId = deviceId;
    emit selectedAudioDevicesChanged();
    emit selectedDevicesChanged();
}

void MediaDeviceManager::selectVideoInput(const QString &deviceId) {
    if (deviceId == m_selectedVideoInputId) {
        return;
    }
    if (!deviceId.isEmpty() && !containsDevice(m_videoInputs, deviceId)) {
        return;
    }
    m_selectedVideoInputId = deviceId;
    emit selectedVideoDeviceChanged();
    emit selectedDevicesChanged();
}

void MediaDeviceManager::applyExternalAudioDevices(const QVector<alkemio::bridge::CallAudioDeviceDto> &inputs,
                                                   const QVector<alkemio::bridge::CallAudioDeviceDto> &outputs) {
    if (inputs.isEmpty() && outputs.isEmpty()) {
        return;
    }
    m_usingExternalAudio = true;
    QVariantList inList;
    inList.reserve(inputs.size());
    for (const auto &d : inputs) {
        QVariantMap m;
        m.insert(QStringLiteral("id"), d.id);
        m.insert(QStringLiteral("rawId"), d.id);
        m.insert(QStringLiteral("description"), d.name);
        m.insert(QStringLiteral("isDefault"), d.isDefault);
        inList.append(m);
    }
    QVariantList outList;
    outList.reserve(outputs.size());
    for (const auto &d : outputs) {
        QVariantMap m;
        m.insert(QStringLiteral("id"), d.id);
        m.insert(QStringLiteral("rawId"), d.id);
        m.insert(QStringLiteral("description"), d.name);
        m.insert(QStringLiteral("isDefault"), d.isDefault);
        outList.append(m);
    }
    m_audioInputs = std::move(inList);
    m_audioOutputs = std::move(outList);

    bool selectionChanged = false;
    if (m_selectedAudioInputId.isEmpty() || !containsDevice(m_audioInputs, m_selectedAudioInputId)) {
        m_selectedAudioInputId = defaultDeviceId(m_audioInputs);
        selectionChanged = true;
    }
    if (m_selectedAudioOutputId.isEmpty() || !containsDevice(m_audioOutputs, m_selectedAudioOutputId)) {
        m_selectedAudioOutputId = defaultDeviceId(m_audioOutputs);
        selectionChanged = true;
    }
    emit devicesChanged();
    if (selectionChanged) {
        emit selectedDevicesChanged();
    }
}

void MediaDeviceManager::applyDemoVideoDevices(const QVariantList &cameras) {
    m_videoInputs = cameras;
    m_selectedVideoInputId = defaultDeviceId(m_videoInputs);
    emit devicesChanged();
    emit selectedDevicesChanged();
}

void MediaDeviceManager::clearExternalAudioDevices() {
    if (!m_usingExternalAudio) {
        return;
    }
    m_usingExternalAudio = false;
    refreshDevices();
}

QString MediaDeviceManager::selectedAudioInputLabel() const {
    return findLabelFor(m_audioInputs, m_selectedAudioInputId, QStringLiteral("Default microphone"));
}

QString MediaDeviceManager::selectedAudioOutputLabel() const {
    return findLabelFor(m_audioOutputs, m_selectedAudioOutputId, QStringLiteral("Default speaker"));
}

QString MediaDeviceManager::selectedVideoInputLabel() const {
    return findLabelFor(m_videoInputs, m_selectedVideoInputId, QStringLiteral("Default camera"));
}

QString MediaDeviceManager::findLabelFor(const QVariantList &list,
                                         const QString &deviceId,
                                         const QString &fallback) {
    for (const QVariant &v : list) {
        const QVariantMap m = v.toMap();
        if (m.value(QStringLiteral("id")).toString() == deviceId) {
            const QString desc = m.value(QStringLiteral("description")).toString().trimmed();
            if (!desc.isEmpty()) {
                return desc;
            }
        }
    }
    return fallback;
}

bool MediaDeviceManager::containsDevice(const QVariantList &list, const QString &deviceId) {
    for (const QVariant &v : list) {
        if (v.toMap().value(QStringLiteral("id")).toString() == deviceId) {
            return true;
        }
    }
    return false;
}

QString MediaDeviceManager::defaultDeviceId(const QVariantList &list) {
    for (const QVariant &v : list) {
        const QVariantMap m = v.toMap();
        if (m.value(QStringLiteral("isDefault")).toBool()) {
            return m.value(QStringLiteral("id")).toString();
        }
    }
    if (!list.isEmpty()) {
        return list.first().toMap().value(QStringLiteral("id")).toString();
    }
    return {};
}

} // namespace alkemio::platform
