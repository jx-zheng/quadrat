import AppKit

let arguments = CommandLine.arguments
// The design mockup is not in the repo. With no mockup path, this does nothing.
if arguments.count < 4 || arguments[1].isEmpty {
    fputs("side_by_side: no mockup path, nothing to write\n", stderr)
    exit(0)
}

guard let left = NSImage(contentsOf: URL(fileURLWithPath: arguments[1])),
      let right = NSImage(contentsOf: URL(fileURLWithPath: arguments[2])) else {
    fputs("could not read both images\n", stderr)
    exit(1)
}

let height = 900.0
func fitted(_ image: NSImage) -> NSSize {
    let source = image.size
    guard source.height > 0 else { return NSSize(width: height, height: height) }
    let scale = height / source.height
    return NSSize(width: source.width * scale, height: height)
}

let leftSize = fitted(left)
let rightSize = fitted(right)
let gap = 16.0
let canvas = NSSize(width: leftSize.width + gap + rightSize.width, height: height)
let output = NSImage(size: canvas)
output.lockFocus()
NSColor.black.setFill()
NSRect(origin: .zero, size: canvas).fill()
left.draw(in: NSRect(x: 0, y: 0, width: leftSize.width, height: leftSize.height))
right.draw(in: NSRect(x: leftSize.width + gap, y: 0, width: rightSize.width, height: rightSize.height))
output.unlockFocus()

guard let tiff = output.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff),
      let png = rep.representation(using: .png, properties: [:]) else {
    fputs("could not encode the comparison\n", stderr)
    exit(1)
}
let url = URL(fileURLWithPath: arguments[3])
try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
do {
    try png.write(to: url)
} catch {
    fputs("could not write \(url.path)\n", stderr)
    exit(1)
}
