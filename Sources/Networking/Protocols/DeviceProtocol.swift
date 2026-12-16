import Foundation

/// Device
///
/// Extends `Bundle` to provide an abstraction layer to decouple required properties for use in ``UserAgent`` struct and in mocks.
protocol Device {
    var systemName: String { get }
    var systemVersion: String { get }
}

extension ProcessInfo: Device {
    var systemVersion: String {
        let v = operatingSystemVersion

        return v.patchVersion == 0
        ? "\(v.majorVersion).\(v.minorVersion)"
        : "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    var systemName: String { SystemName.current }
}

enum SystemName {
    /// Thread-safe, nonisolated stand-in for `UIDevice.current.systemName`.
    static let current: String = {
#if os(visionOS)
        return "visionOS"
#elseif os(iOS)
        return machineIdentifier.hasPrefix("iPad") ? "iPadOS" : "iOS"
#elseif os(tvOS)
        return "tvOS"
#elseif os(watchOS)
        return "watchOS"
#elseif os(macOS)
        return "macOS"
#else
        return "Unknown"
#endif
    }()

#if os(iOS) && !os(visionOS)
    /// e.g. "iPhone15,2" or "iPad13,4". On the simulator `uname` returns
    /// "arm64"/"x86_64", so use the simulated model identifier instead.
    private static var machineIdentifier: String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return simulated
        }

        return DeviceModel().description
    }
#endif
}
