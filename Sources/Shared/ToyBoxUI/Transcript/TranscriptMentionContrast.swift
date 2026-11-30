import Foundation

/// An opaque sRGB color for contrast arithmetic.
public struct TranscriptRGB: Equatable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        (self.red, self.green, self.blue, self.alpha) = (red, green, blue, alpha)
    }

    /// This color with `layer` composited over it.
    public func under(_ layer: TranscriptRGB) -> TranscriptRGB {
        TranscriptRGB(red: layer.red * layer.alpha + red * (1 - layer.alpha),
                      green: layer.green * layer.alpha + green * (1 - layer.alpha),
                      blue: layer.blue * layer.alpha + blue * (1 - layer.alpha))
    }

    public func mixed(toward target: TranscriptRGB, by amount: Double) -> TranscriptRGB {
        TranscriptRGB(red: red + (target.red - red) * amount, green: green + (target.green - green) * amount,
                      blue: blue + (target.blue - blue) * amount)
    }

    public var luminance: Double {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    public func contrast(with other: TranscriptRGB) -> Double {
        let (a, b) = (luminance, other.luminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

public enum TranscriptMentionContrast {
    public static func adjusted(_ identity: TranscriptRGB, backgrounds: [TranscriptRGB],
                                isDark: Bool, isContrastIncreased: Bool) -> TranscriptRGB {
        let target = isDark ? TranscriptRGB(red: 1, green: 1, blue: 1) : TranscriptRGB(red: 0, green: 0, blue: 0)
        let minimumContrast = isContrastIncreased ? 7.0 : 4.5
        for step in 0..<20 {
            let candidate = identity.mixed(toward: target, by: Double(step) / 20)
            if backgrounds.allSatisfy({ candidate.contrast(with: $0) >= minimumContrast }) { return candidate }
        }
        return target
    }
}
