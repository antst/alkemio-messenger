import LiveKit

/// ReplayKit Broadcast Upload Extension for Alkemio iOS / iPadOS screen sharing.
/// Uses LiveKit's `LKSampleHandler`, reading `RTCAppGroupIdentifier` from `Info.plist`.
final class SampleHandler: LKSampleHandler, @unchecked Sendable {}
