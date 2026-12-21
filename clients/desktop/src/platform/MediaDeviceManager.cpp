#include "platform/MediaDeviceManager.h"

#include <QAudioDevice>
#include <QCameraDevice>
#include <QSettings>
#include <QVariantMap>

namespace alkemio::platform {

namespace {
constexpr const char *kKeyAudioInput = "calls/selectedAudioInputId";
constexpr const char *kKeyAudioOutput = "calls/selectedAudioOutputId";
constexpr const char *kKeyVideoInput = "calls/selectedVideoInputId";
} // namespace

MediaDeviceManager::MediaDeviceManager(QObject *parent) : QObject(parent) {
    connect(&m_mediaDevices, &QMediaDevices::audioInputsChanged, this, [this]() {
        if (m_usingExternalAudio) {
            emit osAudioDevicesChanged();
        }
        refreshDevices();
    });
    connect(&m_mediaDevices, &QMediaDevices::audioOutputsChanged, this, [this]() {
        if (m_usingExternalAudio) {
            emit osAudioDevicesChanged();
        }
        refreshDevices();
    });
    connect(&m_mediaDevices, &QMediaDevices::videoInputsChanged, this, &MediaDeviceManager::refreshDevices);
    refreshDevices();
}

void MediaDeviceManager::setPersistenceEnabled(bool enabled) {
    m_persistEnabled = enabled;
}

void MediaDeviceManager::loadPersistedSelection(const QString &overrideIniPath) {
    if (!overrideIniPath.isEmpty()) {
        m_settingsIniPath = overrideIniPath;
    }
    m_persistEnabled = true;

    QString savedIn;
    QString savedOut;
    QString savedCam;
    if (!m_settingsIniPath.isEmpty()) {
        QSettings settings(m_settingsIniPath, QSettings::IniFormat);
        savedIn = settings.value(QLatin1String(kKeyAudioInput)).toString().trimmed();
        savedOut = settings.value(QLatin1String(kKeyAudioOutput)).toString().trimmed();
        savedCam = settings.value(QLatin1String(kKeyVideoInput)).toString().trimmed();
    } else {
        QSettings settings;
        savedIn = settings.value(QLatin1String(kKeyAudioInput)).toString().trimmed();
        savedOut = settings.value(QLatin1String(kKeyAudioOutput)).toString().trimmed();
        savedCam = settings.value(QLatin1String(kKeyVideoInput)).toString().trimmed();
    }

    if (!savedIn.isEmpty() && containsDevice(m_audioInputs, savedIn)) {
        m_selectedAudioInputId = savedIn;
        m_pendingPersistedAudioInputId.clear();
    } else {
        m_selectedAudioInputId.clear();
        m_pendingPersistedAudioInputId = savedIn;
    }

    if (!savedOut.isEmpty() && containsDevice(m_audioOutputs, savedOut)) {
        m_selectedAudioOutputId = savedOut;
        m_pendingPersistedAudioOutputId.clear();
    } else {
        m_selectedAudioOutputId.clear();
        m_pendingPersistedAudioOutputId = savedOut;
    }

    if (!savedCam.isEmpty() && containsDevice(m_videoInputs, savedCam)) {
        m_selectedVideoInputId = savedCam;
        m_pendingPersistedVideoInputId.clear();
    } else {
        m_selectedVideoInputId.clear();
        m_pendingPersistedVideoInputId = savedCam;
    }

    reconcileSelections(/*includeAudio=*/true, /*includeVideo=*/true);
}

void MediaDeviceManager::saveSelectionKey(const QString &key, const QString &value) {
    if (!m_persistEnabled) {
        return;
    }
    if (!m_settingsIniPath.isEmpty()) {
        QSettings settings(m_settingsIniPath, QSettings::IniFormat);
        settings.setValue(key, value);
        settings.sync();
    } else {
        QSettings settings;
        settings.setValue(key, value);
    }
}

void MediaDeviceManager::reconcileSelections(bool includeAudio, bool includeVideo) {
    bool anySelectionChanged = false;
    bool audioEffectiveChanged = false;
    bool videoEffectiveChanged = false;

    if (includeAudio) {
        if (!m_selectedAudioInputId.isEmpty() && !containsDevice(m_audioInputs, m_selectedAudioInputId)) {
            // Manually chosen mic disconnected -> fall back cleanly to "System Default"
            m_selectedAudioInputId.clear();
            anySelectionChanged = true;
        }
        const QString nextEffectiveIn =
            m_selectedAudioInputId.isEmpty() ? defaultDeviceId(m_audioInputs) : m_selectedAudioInputId;
        if (nextEffectiveIn != m_effectiveAudioInputId) {
            m_effectiveAudioInputId = nextEffectiveIn;
            audioEffectiveChanged = true;
            anySelectionChanged = true;
        }

        if (!m_selectedAudioOutputId.isEmpty() && !containsDevice(m_audioOutputs, m_selectedAudioOutputId)) {
            // Manually chosen speaker disconnected -> fall back cleanly to "System Default"
            m_selectedAudioOutputId.clear();
            anySelectionChanged = true;
        }
        const QString nextEffectiveOut =
            m_selectedAudioOutputId.isEmpty() ? defaultDeviceId(m_audioOutputs) : m_selectedAudioOutputId;
        if (nextEffectiveOut != m_effectiveAudioOutputId) {
            m_effectiveAudioOutputId = nextEffectiveOut;
            audioEffectiveChanged = true;
            anySelectionChanged = true;
        }
    }

    if (includeVideo) {
        if (!m_selectedVideoInputId.isEmpty() && !containsDevice(m_videoInputs, m_selectedVideoInputId)) {
            // Manually chosen camera disconnected -> fall back cleanly to "System Default"
            m_selectedVideoInputId.clear();
            anySelectionChanged = true;
        }
        const QString nextEffectiveCam =
            m_selectedVideoInputId.isEmpty() ? defaultDeviceId(m_videoInputs) : m_selectedVideoInputId;
        if (nextEffectiveCam != m_effectiveVideoInputId) {
            m_effectiveVideoInputId = nextEffectiveCam;
            videoEffectiveChanged = true;
            anySelectionChanged = true;
        }
    }

    if (audioEffectiveChanged) {
        emit selectedAudioDevicesChanged();
    }
    if (videoEffectiveChanged) {
        emit selectedVideoDeviceChanged();
    }
    if (anySelectionChanged) {
        emit selectedDevicesChanged();
    }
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

    emit devicesChanged();
    reconcileSelections(/*includeAudio=*/!m_usingExternalAudio, /*includeVideo=*/true);
}

void MediaDeviceManager::selectAudioInput(const QString &deviceId) {
    const QString trimmed = deviceId.trimmed();
    if (!trimmed.isEmpty() && !containsDevice(m_audioInputs, trimmed)) {
        return;
    }
    const QString nextEffective = trimmed.isEmpty() ? defaultDeviceId(m_audioInputs) : trimmed;
    const bool prefChanged = (trimmed != m_selectedAudioInputId);
    const bool effChanged = (nextEffective != m_effectiveAudioInputId);
    m_selectedAudioInputId = trimmed;
    m_pendingPersistedAudioInputId.clear();
    m_effectiveAudioInputId = nextEffective;
    saveSelectionKey(QLatin1String(kKeyAudioInput), m_selectedAudioInputId);
    if (prefChanged || effChanged) {
        emit selectedAudioDevicesChanged();
        emit selectedDevicesChanged();
    }
}

void MediaDeviceManager::selectAudioOutput(const QString &deviceId) {
    const QString trimmed = deviceId.trimmed();
    if (!trimmed.isEmpty() && !containsDevice(m_audioOutputs, trimmed)) {
        return;
    }
    const QString nextEffective = trimmed.isEmpty() ? defaultDeviceId(m_audioOutputs) : trimmed;
    const bool prefChanged = (trimmed != m_selectedAudioOutputId);
    const bool effChanged = (nextEffective != m_effectiveAudioOutputId);
    m_selectedAudioOutputId = trimmed;
    m_pendingPersistedAudioOutputId.clear();
    m_effectiveAudioOutputId = nextEffective;
    saveSelectionKey(QLatin1String(kKeyAudioOutput), m_selectedAudioOutputId);
    if (prefChanged || effChanged) {
        emit selectedAudioDevicesChanged();
        emit selectedDevicesChanged();
    }
}

void MediaDeviceManager::selectVideoInput(const QString &deviceId) {
    const QString trimmed = deviceId.trimmed();
    if (!trimmed.isEmpty() && !containsDevice(m_videoInputs, trimmed)) {
        return;
    }
    const QString nextEffective = trimmed.isEmpty() ? defaultDeviceId(m_videoInputs) : trimmed;
    const bool prefChanged = (trimmed != m_selectedVideoInputId);
    const bool effChanged = (nextEffective != m_effectiveVideoInputId);
    m_selectedVideoInputId = trimmed;
    m_pendingPersistedVideoInputId.clear();
    m_effectiveVideoInputId = nextEffective;
    saveSelectionKey(QLatin1String(kKeyVideoInput), m_selectedVideoInputId);
    if (prefChanged || effChanged) {
        emit selectedVideoDeviceChanged();
        emit selectedDevicesChanged();
    }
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

    // Restore persisted WebRTC audio GUIDs if they exist in the live external list;
    // otherwise keep "System Default" (`""`) so live OS default tracking stays active.
    if (m_selectedAudioInputId.isEmpty() && !m_pendingPersistedAudioInputId.isEmpty()) {
        if (containsDevice(m_audioInputs, m_pendingPersistedAudioInputId)) {
            m_selectedAudioInputId = m_pendingPersistedAudioInputId;
        }
        m_pendingPersistedAudioInputId.clear();
    }
    if (m_selectedAudioOutputId.isEmpty() && !m_pendingPersistedAudioOutputId.isEmpty()) {
        if (containsDevice(m_audioOutputs, m_pendingPersistedAudioOutputId)) {
            m_selectedAudioOutputId = m_pendingPersistedAudioOutputId;
        }
        m_pendingPersistedAudioOutputId.clear();
    }

    emit devicesChanged();
    reconcileSelections(/*includeAudio=*/true, /*includeVideo=*/false);
}

void MediaDeviceManager::applyDemoVideoDevices(const QVariantList &cameras) {
    m_videoInputs = cameras;
    if (m_selectedVideoInputId.isEmpty() && !m_pendingPersistedVideoInputId.isEmpty()) {
        if (containsDevice(m_videoInputs, m_pendingPersistedVideoInputId)) {
            m_selectedVideoInputId = m_pendingPersistedVideoInputId;
        }
        m_pendingPersistedVideoInputId.clear();
    }
    emit devicesChanged();
    reconcileSelections(/*includeAudio=*/false, /*includeVideo=*/true);
}

void MediaDeviceManager::clearExternalAudioDevices() {
    if (!m_usingExternalAudio) {
        return;
    }
    m_usingExternalAudio = false;
    refreshDevices();
}

QString MediaDeviceManager::selectedAudioInputLabel() const {
    if (m_selectedAudioInputId.isEmpty()) {
        return formatSystemDefaultLabel(m_audioInputs);
    }
    return findLabelFor(m_audioInputs, m_selectedAudioInputId, QStringLiteral("System Default"));
}

QString MediaDeviceManager::selectedAudioOutputLabel() const {
    if (m_selectedAudioOutputId.isEmpty()) {
        return formatSystemDefaultLabel(m_audioOutputs);
    }
    return findLabelFor(m_audioOutputs, m_selectedAudioOutputId, QStringLiteral("System Default"));
}

QString MediaDeviceManager::selectedVideoInputLabel() const {
    if (m_selectedVideoInputId.isEmpty()) {
        return formatSystemDefaultLabel(m_videoInputs);
    }
    return findLabelFor(m_videoInputs, m_selectedVideoInputId, QStringLiteral("System Default"));
}

QString MediaDeviceManager::systemDefaultAudioInputLabel() const {
    return formatSystemDefaultLabel(m_audioInputs);
}

QString MediaDeviceManager::systemDefaultAudioOutputLabel() const {
    return formatSystemDefaultLabel(m_audioOutputs);
}

QString MediaDeviceManager::systemDefaultVideoInputLabel() const {
    return formatSystemDefaultLabel(m_videoInputs);
}

QString MediaDeviceManager::formatSystemDefaultLabel(const QVariantList &list) {
    const QString defId = defaultDeviceId(list);
    if (!defId.isEmpty()) {
        const QString defName = findLabelFor(list, defId, QString());
        if (!defName.isEmpty()) {
            return QStringLiteral("System Default (%1)").arg(defName);
        }
    }
    return QStringLiteral("System Default");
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
