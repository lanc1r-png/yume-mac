import Foundation

/// Pure decisions shared by the player and regression suite.
enum DesktopPlaybackPolicy {
    static func validTime(_ value: Double) -> Bool { value.isFinite && value >= 0 }

    static func position(_ value: Double, duration: Double) -> Double? {
        guard validTime(value) else { return nil }
        return duration.isFinite && duration > 0 ? min(value, duration) : value
    }

    static func quality(_ names: [String], preferred: String?) -> Int? {
        if let preferred, let index = names.firstIndex(of: preferred) { return index }
        let sizes = names.enumerated().compactMap { entry -> (Int, Int)? in
            let digits = entry.element.prefix { $0.isNumber }
            guard let size = Int(digits), size > 0 else { return nil }
            return (entry.offset, size)
        }
        let capped = sizes.filter { $0.1 <= 1080 }
        return capped.max { $0.1 < $1.1 }?.0 ?? sizes.min { $0.1 < $1.1 }?.0 ?? names.indices.first
    }

    static func resume(_ saved: Double, duration: Double) -> Double {
        guard let value = position(saved, duration: duration), value > 1 else { return 0 }
        if duration.isFinite && duration > 0 && value / duration >= 0.92 { return 0 }
        return value
    }

    static func webProgress(_ position: Double, duration: Double) -> Bool {
        position.isFinite && position >= 0 && duration.isFinite && duration >= 60 && position <= duration + 2
    }
}
