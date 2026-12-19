pragma Singleton
import QtQuick 6.8

// Shared single-active media playback coordinator (Clarity §3.5 & §4.2):
// Ensures only one audio/video player plays at a time across timeline & lightbox,
// persists preferred playback speed (1x / 1.5x / 2x), and formats durations & file sizes.
QtObject {
    id: root

    property string activeMediaId: ""
    property real playbackSpeed: 1.0
    readonly property var speedSteps: [1.0, 1.5, 2.0]

    signal stopOthersRequested(string activeId)

    function claimPlayback(mediaId) {
        activeMediaId = mediaId
        stopOthersRequested(mediaId)
    }

    function releasePlayback(mediaId) {
        if (activeMediaId === mediaId) {
            activeMediaId = ""
        }
    }

    function cycleSpeed() {
        const idx = speedSteps.indexOf(playbackSpeed)
        playbackSpeed = speedSteps[(idx + 1) % speedSteps.length]
        return playbackSpeed
    }

    function speedLabel(rate) {
        const r = rate || playbackSpeed
        return (Math.abs(r - Math.round(r)) < 0.01 ? String(Math.round(r)) : String(r)) + "×"
    }

    // Supports both mm:ss (e.g. "02:34") and hour-long h:mm:ss (e.g. "1:05:09", Clarity P1 #42).
    function formatDuration(ms) {
        const totalSeconds = Math.max(0, Math.floor((ms || 0) / 1000))
        const hours = Math.floor(totalSeconds / 3600)
        const minutes = Math.floor((totalSeconds % 3600) / 60)
        const seconds = totalSeconds % 60
        const pad = (n) => (n < 10 ? "0" + n : String(n))
        if (hours > 0) {
            return hours + ":" + pad(minutes) + ":" + pad(seconds)
        }
        return pad(minutes) + ":" + pad(seconds)
    }

    function formatFileSize(bytes) {
        if (!bytes || bytes <= 0) return ""
        if (bytes < 1024) return bytes + " B"
        if (bytes < 1024 * 1024) return (bytes / 1024).toFixed(1) + " KB"
        if (bytes < 1024 * 1024 * 1024) return (bytes / (1024 * 1024)).toFixed(1) + " MB"
        return (bytes / (1024 * 1024 * 1024)).toFixed(2) + " GB"
    }
}
