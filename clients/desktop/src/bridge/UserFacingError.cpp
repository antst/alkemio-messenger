#include "bridge/UserFacingError.h"

#include <QRegularExpression>
#include <algorithm>

namespace alkemio::bridge {

namespace {

QString stripTrailingYouSuffix(const QString &name) {
    QString result = name.trimmed();
    while (result.endsWith(QStringLiteral("(you)"), Qt::CaseInsensitive)) {
        result = result.left(result.size() - 5).trimmed();
    }
    return result;
}

} // namespace

QString UserFacingError::message(const BackendError &error) {
    return message(error.kind, error.retryAfterMs);
}

QString UserFacingError::message(ErrorKind kind, std::uint64_t retryAfterMs) {
    // Exhaustive switch enforced by -Werror=switch (/we4062 on MSVC): no default branch.
    switch (kind) {
    case ErrorKind::InvalidArgument:
        return QStringLiteral("That didn't work. Check what you entered and try again.");
    case ErrorKind::Unauthenticated:
        return QStringLiteral("You've been signed out. Sign in again to continue.");
    case ErrorKind::SecondFactorRequired:
        return QStringLiteral("Two-factor verification is required. Please verify your Alkemio account.");
    case ErrorKind::Forbidden:
        return QStringLiteral("You don't have permission to do that.");
    case ErrorKind::NotFound:
        return QStringLiteral("That chat or message is no longer available.");
    case ErrorKind::Network:
        return QStringLiteral("You're offline. We'll keep trying.");
    case ErrorKind::Unavailable:
        return QStringLiteral("Alkemio is temporarily unavailable. Try again in a moment.");
    case ErrorKind::Storage:
        return QStringLiteral("Alkemio couldn't save locally. Check your free disk space.");
    case ErrorKind::RateLimited: {
        const std::uint64_t seconds = std::max<std::uint64_t>(1, retryAfterMs / 1000);
        return QStringLiteral("Slow down a little. Try again in %1 seconds.").arg(seconds);
    }
    case ErrorKind::Internal:
        return QStringLiteral("Something went wrong. Try again.");
    }
    return QStringLiteral("Something went wrong. Try again.");
}

QString UserFacingError::friendlyMimeLabel(const QString &mimeType, bool isVoiceNote) {
    if (isVoiceNote) {
        return QStringLiteral("Voice message");
    }
    const QString raw = mimeType.section(QLatin1Char(';'), 0, 0).trimmed().toLower();
    if (raw.isEmpty()) {
        return QStringLiteral("File");
    }
    if (raw == QLatin1String("application/pdf")) {
        return QStringLiteral("PDF");
    }
    if (raw == QLatin1String("application/zip") ||
        raw == QLatin1String("application/x-zip-compressed") ||
        raw == QLatin1String("application/gzip") ||
        raw == QLatin1String("application/x-tar") ||
        raw == QLatin1String("application/x-7z-compressed")) {
        return QStringLiteral("Archive");
    }
    if (raw == QLatin1String("application/msword") ||
        raw == QLatin1String("application/vnd.openxmlformats-officedocument.wordprocessingml.document") ||
        raw == QLatin1String("application/vnd.oasis.opendocument.text") ||
        raw == QLatin1String("application/rtf")) {
        return QStringLiteral("Document");
    }
    if (raw == QLatin1String("application/vnd.ms-excel") ||
        raw == QLatin1String("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet") ||
        raw == QLatin1String("application/vnd.oasis.opendocument.spreadsheet") ||
        raw == QLatin1String("text/csv")) {
        return QStringLiteral("Spreadsheet");
    }
    if (raw == QLatin1String("application/vnd.ms-powerpoint") ||
        raw == QLatin1String("application/vnd.openxmlformats-officedocument.presentationml.presentation") ||
        raw == QLatin1String("application/vnd.oasis.opendocument.presentation")) {
        return QStringLiteral("Presentation");
    }
    if (raw == QLatin1String("text/plain") || raw == QLatin1String("text/markdown")) {
        return QStringLiteral("Text file");
    }
    if (raw.startsWith(QLatin1String("image/"))) {
        return QStringLiteral("Image");
    }
    if (raw.startsWith(QLatin1String("video/"))) {
        return QStringLiteral("Video");
    }
    if (raw.startsWith(QLatin1String("audio/"))) {
        return QStringLiteral("Audio");
    }
    return QStringLiteral("File");
}

QString UserFacingError::callParticipantLabel(const QString &name, bool isLocal) {
    if (isLocal) {
        return QStringLiteral("You");
    }
    const QString cleaned = stripTrailingYouSuffix(name);
    return cleaned.isEmpty() ? QStringLiteral("Unknown person") : cleaned;
}

QString UserFacingError::participantInitials(const QString &name) {
    const QString cleaned = stripTrailingYouSuffix(name);
    const QStringList words = cleaned.split(QRegularExpression(QStringLiteral("\\s+")), Qt::SkipEmptyParts);
    if (words.isEmpty()) {
        return QStringLiteral("?");
    }
    const QChar firstChar = words.first().at(0);
    if (words.size() >= 2) {
        const QChar lastChar = words.last().at(0);
        return (QString(firstChar) + QString(lastChar)).toUpper();
    }
    return QString(firstChar).toUpper();
}

} // namespace alkemio::bridge
