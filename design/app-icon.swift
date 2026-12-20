import AppKit
import CoreGraphics

// Buddy Notes app icon, 1024 x 1024, no transparency.
// Ice-blue chamfered note card shaped like a speech bubble on black.
// Sound bars on top turn into lines of text below: voice becomes notes.

let S: CGFloat = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
// Flip so y grows downward, like a design canvas.
ctx.translateBy(x: 0, y: S); ctx.scaleBy(x: 1, y: -1)

func rgb(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((h >> 16) & 255) / 255, green: CGFloat((h >> 8) & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a)
}

// Background: near-black with a faint cool glow behind the card.
ctx.setFillColor(rgb(0x050608)); ctx.fill(CGRect(x: 0, y: 0, width: S, height: S))
let glow = CGGradient(colorsSpace: cs, colors: [rgb(0x1B3A55, 0.55), rgb(0x050608, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 470), startRadius: 0, endCenter: CGPoint(x: 512, y: 470), endRadius: 520, options: [])

// Card: chamfered rectangle with a chamfered speech tail at bottom left.
let L: CGFloat = 222, R: CGFloat = 802, T: CGFloat = 190, B: CGFloat = 770, c: CGFloat = 92
let card = CGMutablePath()
card.move(to: CGPoint(x: L + c, y: T))
card.addLine(to: CGPoint(x: R - c, y: T))
card.addLine(to: CGPoint(x: R, y: T + c))
card.addLine(to: CGPoint(x: R, y: B - c))
card.addLine(to: CGPoint(x: R - c, y: B))
card.addLine(to: CGPoint(x: 452, y: B))
card.addLine(to: CGPoint(x: 322, y: 880))   // tail tip
card.addLine(to: CGPoint(x: 322, y: B))
card.addLine(to: CGPoint(x: L + c, y: B))
card.addLine(to: CGPoint(x: L, y: B - c))
card.addLine(to: CGPoint(x: L, y: T + c))
card.closeSubpath()

ctx.saveGState()
ctx.addPath(card); ctx.clip()
let fill = CGGradient(colorsSpace: cs, colors: [rgb(0xDDF3FF), rgb(0xA9DCFF)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(fill, start: CGPoint(x: 0, y: T), end: CGPoint(x: 0, y: 880), options: [])
// Soft top highlight for depth.
let shine = CGGradient(colorsSpace: cs, colors: [rgb(0xFFFFFF, 0.55), rgb(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(shine, start: CGPoint(x: 0, y: T), end: CGPoint(x: 0, y: T + 160), options: [])
ctx.restoreGState()

// Cut-outs in the card colour of the background.
let ink = rgb(0x050608)
ctx.setFillColor(ink)
func pill(_ r: CGRect) {
    ctx.addPath(CGPath(roundedRect: r, cornerWidth: min(r.width, r.height) / 2, cornerHeight: min(r.width, r.height) / 2, transform: nil))
    ctx.fillPath()
}

// Sound bars (voice), centred on y = 372.
let heights: [CGFloat] = [70, 140, 214, 128, 236, 150, 84]
let barW: CGFloat = 38, gap: CGFloat = 26
let total = CGFloat(heights.count) * barW + CGFloat(heights.count - 1) * gap
var x = 512 - total / 2
for h in heights {
    pill(CGRect(x: x, y: 372 - h / 2, width: barW, height: h))
    x += barW + gap
}

// Lines of text (notes).
pill(CGRect(x: 302, y: 548, width: 420, height: 44))
pill(CGRect(x: 302, y: 628, width: 300, height: 44))
// A small "done" tick at the end of the short line: notes are ready.
ctx.setStrokeColor(ink); ctx.setLineWidth(40); ctx.setLineCap(.round); ctx.setLineJoin(.round)
ctx.move(to: CGPoint(x: 646, y: 652)); ctx.addLine(to: CGPoint(x: 672, y: 678)); ctx.addLine(to: CGPoint(x: 722, y: 620))
ctx.strokePath()

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
print("ok")
