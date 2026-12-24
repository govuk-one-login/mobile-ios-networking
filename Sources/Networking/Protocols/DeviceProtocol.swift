import Foundation
import UIKit

/// Device
///
/// Provides an abstraction layer to decouple required properties for use in ``UserAgent`` struct and in mocks.
protocol Device {
    var systemName: String { get }
    var systemVersion: String { get }
}

struct DeviceData: Device {
    nonisolated(unsafe) static var systemName: String { UIDevice.current.systemName }
    nonisolated(unsafe) static var systemVersion: String { UIDevice.current.systemVersion }
    
    let systemName: String
    let systemVersion: String
    
    init() {
        systemName = Self.systemName
        systemVersion = Self.systemVersion
    }
}
