import AVFoundation
import os
let log = Logger(subsystem: "cadence.test", category: "test")
enum StreamPlaces {
    static let root = URL(filePath: ProcessInfo.processInfo.environment["ROOT"] ?? NSTemporaryDirectory() + "cadence-test")
    static let data = root.appending(path: "data"), caches = root.appending(path: "caches"), secrets = "cadence.test"
}
extension AVURLAsset { static func song(_ u: URL) -> AVURLAsset { AVURLAsset(url: u, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]) } }
