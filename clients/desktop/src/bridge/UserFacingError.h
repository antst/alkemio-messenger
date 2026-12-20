#pragma once

#include "bridge/BackendTypes.h"

#include <QString>

namespace alkemio::bridge {

/// Exhaustive, jargon-free user-facing copy mapper aligned 1:1 with `design/strings.json`
/// and Apple's `UserFacingError.swift`.
class UserFacingError {
public:
    static QString message(const BackendError &error);
    static QString message(ErrorKind kind, std::uint64_t retryAfterMs = 0);

    static QString friendlyMimeLabel(const QString &mimeType, bool isVoiceNote = false);
    static QString callParticipantLabel(const QString &name, bool isLocal);
    static QString participantInitials(const QString &name);
};

} // namespace alkemio::bridge
