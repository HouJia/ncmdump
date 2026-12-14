import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

private func color(_ rgb: UInt32, opacity: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: opacity)
}

private func sheet() -> CGPath {
    let shape = CGMutablePath()
    shape.move(to: CGPoint(x: 297, y: 270))
    shape.addLine(to: CGPoint(x: 527, y: 270))
    shape.addQuadCurve(to: CGPoint(x: 554, y: 281), control: CGPoint(x: 543, y: 270))
    shape.addLine(to: CGPoint(x: 643, y: 370))
    shape.addQuadCurve(to: CGPoint(x: 654, y: 396), control: CGPoint(x: 654, y: 381))
    shape.addLine(to: CGPoint(x: 654, y: 699))
    shape.addQuadCurve(to: CGPoint(x: 606, y: 747), control: CGPoint(x: 654, y: 747))
    shape.addLine(to: CGPoint(x: 297, y: 747))
    shape.addQuadCurve(to: CGPoint(x: 249, y: 699), control: CGPoint(x: 249, y: 747))
    shape.addLine(to: CGPoint(x: 249, y: 318))
    shape.addQuadCurve(to: CGPoint(x: 297, y: 270), control: CGPoint(x: 249, y: 270))
    shape.closeSubpath()
    return shape
}

private func gradient(_ context: CGContext, shape: CGPath, colors: [CGColor], start: CGPoint, end: CGPoint) {
    guard let fill = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: nil) else { return }
    context.saveGState()
    context.addPath(shape)
    context.clip()
    context.drawLinearGradient(fill, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()
}

private func drawNote(_ context: CGContext) {
    context.setFillColor(color(0x263870))
    context.saveGState()
    context.translateBy(x: 385, y: 609)
    context.rotate(by: -.pi / 7)
    context.fillEllipse(in: CGRect(x: -56, y: -38, width: 112, height: 76))
    context.restoreGState()

    let stem = CGMutablePath()
    stem.move(to: CGPoint(x: 426, y: 597))
    stem.addLine(to: CGPoint(x: 426, y: 446))
    stem.addCurve(to: CGPoint(x: 514, y: 487), control1: CGPoint(x: 463, y: 454),
                  control2: CGPoint(x: 489, y: 462))
    context.setLineWidth(35)
    context.setLineCap(.round)
    context.setStrokeColor(color(0x263870))
    context.addPath(stem)
    context.strokePath()
}

private func drawArrow(_ context: CGContext) {
    let arrow = CGMutablePath()
    arrow.move(to: CGPoint(x: 554, y: 585))
    arrow.addLine(to: CGPoint(x: 777, y: 585))
    arrow.move(to: CGPoint(x: 713, y: 519))
    arrow.addLine(to: CGPoint(x: 779, y: 585))
    arrow.addLine(to: CGPoint(x: 713, y: 651))
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.setStrokeColor(color(0x20336E))
    context.setLineWidth(73)
    context.addPath(arrow)
    context.strokePath()
    context.setStrokeColor(color(0x69F4D2))
    context.setLineWidth(41)
    context.addPath(arrow)
    context.strokePath()
}

private func makeIcon(pixels: Int) -> CGImage? {
    guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                  bytesPerRow: pixels * 4, space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    let scale = CGFloat(pixels) / 1024
    context.translateBy(x: 0, y: CGFloat(pixels))
    context.scaleBy(x: scale, y: -scale)

    let panel = CGPath(roundedRect: CGRect(x: 91, y: 82, width: 842, height: 842),
                       cornerWidth: 186, cornerHeight: 186, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -21), blur: 26 * scale, color: color(0x172854, opacity: 0.45))
    context.setFillColor(color(0x243A82))
    context.addPath(panel)
    context.fillPath()
    context.restoreGState()
    gradient(context, shape: panel, colors: [color(0x6685E0), color(0x4058B3), color(0x253675)],
             start: CGPoint(x: 145, y: 82), end: CGPoint(x: 872, y: 970))
    context.setStrokeColor(color(0xD6E3FF, opacity: 0.25))
    context.setLineWidth(6)
    context.addPath(panel)
    context.strokePath()

    let page = sheet()
    if pixels >= 64 {
        context.saveGState()
        context.translateBy(x: -51, y: -46)
        context.setFillColor(color(0xC8DCFF, opacity: 0.32))
        context.addPath(page)
        context.fillPath()
        context.restoreGState()
    }
    gradient(context, shape: page, colors: [color(0xF9FBFF), color(0xCCDAFF)],
             start: CGPoint(x: 249, y: 270), end: CGPoint(x: 650, y: 800))

    let fold = CGMutablePath()
    fold.move(to: CGPoint(x: 527, y: 270))
    fold.addLine(to: CGPoint(x: 527, y: 352))
    fold.addQuadCurve(to: CGPoint(x: 555, y: 380), control: CGPoint(x: 527, y: 380))
    fold.addLine(to: CGPoint(x: 652, y: 380))
    fold.addLine(to: CGPoint(x: 554, y: 281))
    fold.closeSubpath()
    context.setFillColor(color(0x9FB6EE))
    context.addPath(fold)
    context.fillPath()
    drawNote(context)
    drawArrow(context)
    return context.makeImage()
}

private func renderIconSet(at directory: URL) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    for size in [16, 32, 128, 256, 512] {
        for density in [1, 2] {
            let suffix = density == 2 ? "@2x" : ""
            let imageURL = directory.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
            guard let bitmap = makeIcon(pixels: size * density),
                  let destination = CGImageDestinationCreateWithURL(imageURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            CGImageDestinationAddImage(destination, bitmap, nil)
            guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        }
    }
}

guard CommandLine.arguments.count == 2 else {
    throw CocoaError(.fileWriteInvalidFileName)
}
try renderIconSet(at: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
