import CoreGraphics
import Foundation

/// Discrete macOS system accent color matched from a tab's thumbnail or favicon.
/// Computed off the main thread without touching AppKit.
public enum AccentPalette: UInt8, CaseIterable, Equatable, Sendable {
    case red = 0
    case orange
    case yellow
    case green
    case mint
    case teal
    case cyan
    case blue
    case indigo
    case purple
    case pink

    /// Approximate sRGB hues (0...1) of macOS system accent colors.
    private var referenceHue: Float {
        switch self {
        case .red:    return 0.008  // ~3°
        case .orange: return 0.088  // ~32°
        case .yellow: return 0.133  // ~48°
        case .green:  return 0.369  // ~133°
        case .mint:   return 0.483  // ~174°
        case .teal:   return 0.525  // ~189°
        case .cyan:   return 0.556  // ~200°
        case .blue:   return 0.586  // ~211°
        case .indigo: return 0.672  // ~242°
        case .purple: return 0.778  // ~280°
        case .pink:   return 0.967  // ~348°
        }
    }

    public static func closest(toHue hue: Float) -> AccentPalette {
        var best = AccentPalette.blue
        var bestDist: Float = 2
        for candidate in allCases {
            let delta = abs(candidate.referenceHue - hue)
            let dist = min(delta, 1 - delta)
            if dist < bestDist {
                bestDist = dist
                best = candidate
            }
        }
        return best
    }
}

public enum AccentColorExtractor {
    private static let sampleWidth = 32
    private static let sampleHeight = 18
    private static let bucketCount = 24
    private static let deviceRGB = CGColorSpaceCreateDeviceRGB()

    /// Extracts the most prominent vivid hue from `cgImage` using a tiny 32x18 downsample
    /// (576 pixels, ~0.1 ms off-main-thread). Returns `nil` for grayscale images.
    public static func extract(from cgImage: CGImage) -> AccentPalette? {
        let width = sampleWidth
        let height = sampleHeight
        let byteCount = width * height * 4
        var pixels = [UInt8](repeating: 0, count: byteCount)
        let ok: Bool = pixels.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                    data: base,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: deviceRGB,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return false }
            context.interpolationQuality = .low
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return nil }

        var weights = [Float](repeating: 0, count: bucketCount)
        var sumR = [Float](repeating: 0, count: bucketCount)
        var sumG = [Float](repeating: 0, count: bucketCount)
        var sumB = [Float](repeating: 0, count: bucketCount)

        let inv255: Float = 1.0 / 255.0
        var i = 0
        while i < byteCount {
            let r = Float(pixels[i]) * inv255
            let g = Float(pixels[i + 1]) * inv255
            let b = Float(pixels[i + 2]) * inv255
            i += 4

            let maxC = max(r, max(g, b))
            if maxC <= 0.25 { continue }
            let minC = min(r, min(g, b))
            let chroma = maxC - minC
            let saturation = chroma / maxC
            if saturation <= 0.25 { continue }

            var hue: Float
            if maxC == r {
                hue = (g - b) / chroma
            } else if maxC == g {
                hue = 2 + (b - r) / chroma
            } else {
                hue = 4 + (r - g) / chroma
            }
            hue *= (1.0 / 6.0)
            if hue < 0 { hue += 1 }
            if hue >= 1 { hue -= 1 }

            let weight = saturation * maxC
            let bucket = min(bucketCount - 1, Int(hue * Float(bucketCount)))
            weights[bucket] += weight
            sumR[bucket] += r * weight
            sumG[bucket] += g * weight
            sumB[bucket] += b * weight
        }

        var bestBucket = -1
        var bestWeight: Float = Float(width * height) * 0.001
        for bucket in 0..<bucketCount where weights[bucket] > bestWeight {
            bestWeight = weights[bucket]
            bestBucket = bucket
        }
        guard bestBucket >= 0 else { return nil }

        let w = weights[bestBucket]
        let r = sumR[bestBucket] / w
        let g = sumG[bestBucket] / w
        let b = sumB[bestBucket] / w
        let maxC = max(r, max(g, b))
        let chroma = maxC - min(r, min(g, b))
        guard chroma > 0 else { return nil }
        var hue: Float
        if maxC == r {
            hue = (g - b) / chroma
        } else if maxC == g {
            hue = 2 + (b - r) / chroma
        } else {
            hue = 4 + (r - g) / chroma
        }
        hue *= (1.0 / 6.0)
        if hue < 0 { hue += 1 }
        if hue >= 1 { hue -= 1 }
        return AccentPalette.closest(toHue: hue)
    }
}
