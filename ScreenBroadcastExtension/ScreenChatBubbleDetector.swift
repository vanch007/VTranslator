import CoreGraphics
import UIKit

struct ScreenChatBubbleRegion {
    let pixelRect: CGRect
    let normalizedLowerLeftRect: CodableRect
    let conversationSide: ScreenConversationSide
}

final class ScreenChatBubbleDetector {
    struct Configuration {
        var sampleWidth = 180
        var maximumRegions = 8
        var minimumWidthRatio: CGFloat = 0.16
        var minimumHeightRatio: CGFloat = 0.025
        var maximumHeightRatio: CGFloat = 0.22
        var minimumFillRatio: CGFloat = 0.14
        var topIgnoredRatio: CGFloat = 0.34
        var bottomIgnoredRatio: CGFloat = 0.11
        var paddingRatio: CGFloat = 0.018
    }

    private let configuration: Configuration

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    func detect(in image: CGImage) -> [ScreenChatBubbleRegion] {
        guard let sample = SampledImage(image: image, targetWidth: configuration.sampleWidth) else {
            return []
        }

        let background = sample.edgeMedianLuminance()
        let mask = makeBubbleMask(sample: sample, background: background)
        let components = connectedComponents(mask: mask, width: sample.width, height: sample.height)
        let sampleBounds = CGRect(x: 0, y: 0, width: sample.width, height: sample.height)

        let candidates = components.compactMap { component -> CGRect? in
            guard isValid(component: component, sampleSize: sampleBounds.size) else {
                return nil
            }
            return expand(component.rect, in: sampleBounds)
        }

        return merged(candidates)
            .prefix(configuration.maximumRegions)
            .map { sampleRect in
                makeRegion(from: sampleRect, sampleSize: sampleBounds.size, image: image)
            }
    }

    private func makeBubbleMask(sample: SampledImage, background: Double) -> [Bool] {
        var mask = [Bool](repeating: false, count: sample.width * sample.height)

        for y in 0..<sample.height {
            let topRatio = CGFloat(y) / CGFloat(sample.height)
            guard topRatio >= configuration.topIgnoredRatio,
                  topRatio <= 1 - configuration.bottomIgnoredRatio else {
                continue
            }

            for x in 0..<sample.width {
                let pixel = sample.pixel(x: x, y: y)
                let luminance = pixel.luminance
                let saturation = pixel.saturation
                let darkBubble = background < 120 && luminance > background + 16 && luminance < 238
                let lightBubble = background >= 120 && luminance < background - 18 && luminance > 22
                let coloredBubble = saturation > 34 && luminance > 22 && luminance < 238

                if darkBubble || lightBubble || coloredBubble {
                    mask[y * sample.width + x] = true
                }
            }
        }

        return mask
    }

    private func connectedComponents(mask: [Bool], width: Int, height: Int) -> [Component] {
        var visited = [Bool](repeating: false, count: mask.count)
        var components: [Component] = []

        for index in mask.indices where mask[index] && !visited[index] {
            var stack = [index]
            visited[index] = true
            var count = 0
            var minX = width
            var maxX = 0
            var minY = height
            var maxY = 0

            while let current = stack.popLast() {
                count += 1
                let x = current % width
                let y = current / width
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)

                for neighbor in neighbors(x: x, y: y, width: width, height: height) {
                    guard mask[neighbor], !visited[neighbor] else { continue }
                    visited[neighbor] = true
                    stack.append(neighbor)
                }
            }

            components.append(
                Component(
                    rect: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1),
                    pixelCount: count
                )
            )
        }

        return components
    }

    private func neighbors(x: Int, y: Int, width: Int, height: Int) -> [Int] {
        var result: [Int] = []
        if x > 0 { result.append(y * width + x - 1) }
        if x + 1 < width { result.append(y * width + x + 1) }
        if y > 0 { result.append((y - 1) * width + x) }
        if y + 1 < height { result.append((y + 1) * width + x) }
        return result
    }

    private func isValid(component: Component, sampleSize: CGSize) -> Bool {
        let widthRatio = component.rect.width / sampleSize.width
        let heightRatio = component.rect.height / sampleSize.height
        let fillRatio = CGFloat(component.pixelCount) / max(1, component.rect.width * component.rect.height)

        guard widthRatio >= configuration.minimumWidthRatio,
              heightRatio >= configuration.minimumHeightRatio,
              heightRatio <= configuration.maximumHeightRatio,
              fillRatio >= configuration.minimumFillRatio else {
            return false
        }

        let aspect = component.rect.width / max(1, component.rect.height)
        return aspect >= 1.4
    }

    private func expand(_ rect: CGRect, in bounds: CGRect) -> CGRect {
        let dx = bounds.width * configuration.paddingRatio
        let dy = bounds.height * configuration.paddingRatio
        return rect
            .insetBy(dx: -dx, dy: -dy)
            .intersection(bounds)
    }

    private func merged(_ rects: [CGRect]) -> [CGRect] {
        var output: [CGRect] = []

        for rect in rects.sorted(by: { $0.minY < $1.minY }) {
            if let index = output.firstIndex(where: { shouldMerge($0, rect) }) {
                output[index] = output[index].union(rect)
            } else {
                output.append(rect)
            }
        }

        return output.sorted { $0.minY < $1.minY }
    }

    private func shouldMerge(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        let padded = lhs.insetBy(dx: -6, dy: -5)
        guard padded.intersects(rhs) else { return false }
        let overlap = padded.intersection(rhs)
        return overlap.width * overlap.height > 0
    }

    private func makeRegion(from sampleRect: CGRect, sampleSize: CGSize, image: CGImage) -> ScreenChatBubbleRegion {
        let scaleX = CGFloat(image.width) / sampleSize.width
        let scaleY = CGFloat(image.height) / sampleSize.height
        let pixelRect = CGRect(
            x: sampleRect.minX * scaleX,
            y: sampleRect.minY * scaleY,
            width: sampleRect.width * scaleX,
            height: sampleRect.height * scaleY
        )
        .integral
        .intersection(CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))

        let normalized = CodableRect(
            x: pixelRect.minX / CGFloat(image.width),
            y: (CGFloat(image.height) - pixelRect.maxY) / CGFloat(image.height),
            width: pixelRect.width / CGFloat(image.width),
            height: pixelRect.height / CGFloat(image.height)
        )
        let side = ScreenConversationSide.fromBoundingBox(normalized)

        return ScreenChatBubbleRegion(
            pixelRect: pixelRect,
            normalizedLowerLeftRect: normalized,
            conversationSide: side
        )
    }
}

private struct Component {
    let rect: CGRect
    let pixelCount: Int
}

private struct SampledImage {
    let width: Int
    let height: Int
    private let pixels: [UInt8]

    init?(image: CGImage, targetWidth: Int) {
        guard targetWidth > 0 else { return nil }
        let targetHeight = max(1, Int((CGFloat(image.height) / CGFloat(image.width)) * CGFloat(targetWidth)))
        var pixels = [UInt8](repeating: 0, count: targetWidth * targetHeight * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: &pixels,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: targetWidth * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))

        self.width = targetWidth
        self.height = targetHeight
        self.pixels = pixels
    }

    func pixel(x: Int, y: Int) -> Pixel {
        let offset = (y * width + x) * 4
        return Pixel(
            red: Double(pixels[offset]),
            green: Double(pixels[offset + 1]),
            blue: Double(pixels[offset + 2])
        )
    }

    func edgeMedianLuminance() -> Double {
        var values: [Double] = []
        let edgeWidth = max(2, width / 20)
        let top = height / 5
        let bottom = max(top + 1, height - height / 8)

        for y in top..<bottom {
            for x in 0..<edgeWidth {
                values.append(pixel(x: x, y: y).luminance)
                values.append(pixel(x: width - 1 - x, y: y).luminance)
            }
        }

        guard !values.isEmpty else { return 0 }
        values.sort()
        return values[values.count / 2]
    }
}

private struct Pixel {
    let red: Double
    let green: Double
    let blue: Double

    var luminance: Double {
        0.299 * red + 0.587 * green + 0.114 * blue
    }

    var saturation: Double {
        max(red, green, blue) - min(red, green, blue)
    }
}
