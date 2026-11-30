import Foundation
import AppKit
import CoreGraphics

struct NodeInput: Codable {
    let id: String
    let label: String
    let tone: String?
}

struct EdgeInput: Codable {
    let from: String
    let to: String
    let label: String?
}

struct GraphInput: Codable {
    let nodes: [NodeInput]
    let edges: [EdgeInput]
}

struct NodeLayout {
    let id: String
    let label: String
    let tone: String
    let col: Int
    let row: Int
    var rect: CGRect
}

func wrapText(_ text: String, maxWidth: CGFloat, font: NSFont) -> [String] {
    let attrs: [NSAttributedString.Key: Any] = [.font: font]
    let words = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    if words.isEmpty { return [""] }
    var lines: [String] = []
    var current = words[0]
    for w in words.dropFirst() {
        let candidate = current + " " + w
        let size = (candidate as NSString).size(withAttributes: attrs)
        if size.width <= maxWidth {
            current = candidate
        } else {
            lines.append(current)
            current = w
        }
    }
    lines.append(current)
    return lines
}

func measureText(_ text: String, font: NSFont) -> CGSize {
    let attrs: [NSAttributedString.Key: Any] = [.font: font]
    return (text as NSString).size(withAttributes: attrs)
}

func bezierPoint(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint, t: CGFloat) -> CGPoint {
    let u = 1 - t
    let tt = t * t
    let uu = u * u
    let uuu = uu * u
    let ttt = tt * t
    let x = uuu * p0.x + 3 * uu * t * p1.x + 3 * u * tt * p2.x + ttt * p3.x
    let y = uuu * p0.y + 3 * uu * t * p1.y + 3 * u * tt * p2.y + ttt * p3.y
    return CGPoint(x: x, y: y)
}

func bezierTangent(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint, t: CGFloat) -> CGPoint {
    let u = 1 - t
    let dx = 3 * u * u * (p1.x - p0.x) + 6 * u * t * (p2.x - p1.x) + 3 * t * t * (p3.x - p2.x)
    let dy = 3 * u * u * (p1.y - p0.y) + 6 * u * t * (p2.y - p1.y) + 3 * t * t * (p3.y - p2.y)
    return CGPoint(x: dx, y: dy)
}

func drawArrowhead(ctx: CGContext, tip: CGPoint, dir: CGPoint, color: CGColor) {
    let len = hypot(dir.x, dir.y)
    guard len > 0.0001 else { return }
    let ux = dir.x / len
    let uy = dir.y / len
    let px = -uy
    let py = ux
    let arrowLen: CGFloat = 7.5
    let arrowHalfW: CGFloat = 3.2
    let base = CGPoint(x: tip.x - ux * arrowLen, y: tip.y - uy * arrowLen)
    let left = CGPoint(x: base.x + px * arrowHalfW, y: base.y + py * arrowHalfW)
    let right = CGPoint(x: base.x - px * arrowHalfW, y: base.y - py * arrowHalfW)
    ctx.saveGState()
    ctx.setFillColor(color)
    ctx.beginPath()
    ctx.move(to: tip)
    ctx.addLine(to: left)
    ctx.addLine(to: right)
    ctx.closePath()
    ctx.fillPath()
    ctx.restoreGState()
}

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [r / 255.0, g / 255.0, b / 255.0, a])!
}

func main() throws {
    let args = CommandLine.arguments
    guard args.count >= 3 else {
        fputs("Usage: render-diagram <input.json|-> <output.png>\n", stderr)
        exit(1)
    }
    let inputPath = args[1]
    let outputPath = args[2]

    let data: Data
    if inputPath == "-" {
        data = FileHandle.standardInput.readDataToEndOfFile()
    } else {
        data = try Data(contentsOf: URL(fileURLWithPath: inputPath))
    }

    let graph = try JSONDecoder().decode(GraphInput.self, from: data)
    guard !graph.nodes.isEmpty else {
        fputs("Empty graph\n", stderr)
        exit(1)
    }

    // Deduplicate nodes preserving input order
    var seenIds = Set<String>()
    var nodes: [NodeInput] = []
    for n in graph.nodes {
        if seenIds.insert(n.id).inserted {
            nodes.append(n)
        }
    }
    let nodeIndex = Dictionary(uniqueKeysWithValues: nodes.enumerated().map { ($0.element.id, $0.offset) })
    let validEdges = graph.edges.filter { nodeIndex[$0.from] != nil && nodeIndex[$0.to] != nil && $0.from != $0.to }

    // Break cycles using DFS starting from sources (preserving node order)
    var adj: [String: [String]] = [:]
    var inDeg: [String: Int] = [:]
    for n in nodes { adj[n.id] = []; inDeg[n.id] = 0 }
    for e in validEdges {
        adj[e.from, default: []].append(e.to)
        inDeg[e.to, default: 0] += 1
    }

    var state: [String: Int] = [:] // 0 unvisited, 1 visiting, 2 done
    var backEdgeKeys = Set<String>()
    func dfs(_ u: String) {
        state[u] = 1
        for v in adj[u] ?? [] {
            let st = state[v] ?? 0
            if st == 1 {
                backEdgeKeys.insert("\(u)->\(v)")
            } else if st == 0 {
                dfs(v)
            }
        }
        state[u] = 2
    }
    let startOrder = nodes.sorted { (a, b) -> Bool in
        let da = inDeg[a.id] ?? 0
        let db = inDeg[b.id] ?? 0
        if da != db { return da < db }
        return (nodeIndex[a.id] ?? 0) < (nodeIndex[b.id] ?? 0)
    }
    for n in startOrder where (state[n.id] ?? 0) == 0 {
        dfs(n.id)
    }

    // Longest-path layering on DAG edges
    var dagIn: [String: Int] = [:]
    var dagAdj: [String: [String]] = [:]
    for n in nodes { dagIn[n.id] = 0; dagAdj[n.id] = [] }
    for e in validEdges where !backEdgeKeys.contains("\(e.from)->\(e.to)") {
        dagAdj[e.from, default: []].append(e.to)
        dagIn[e.to, default: 0] += 1
    }

    var colMap: [String: Int] = [:]
    for n in nodes { colMap[n.id] = 0 }
    var queue = nodes.filter { (dagIn[$0.id] ?? 0) == 0 }.map { $0.id }
    var processed = 0
    while !queue.isEmpty {
        let u = queue.removeFirst()
        processed += 1
        for v in dagAdj[u] ?? [] {
            colMap[v] = max(colMap[v] ?? 0, (colMap[u] ?? 0) + 1)
            dagIn[v] = (dagIn[v] ?? 1) - 1
            if dagIn[v] == 0 {
                queue.append(v)
            }
        }
    }
    if processed < nodes.count {
        for n in nodes where colMap[n.id] == nil { colMap[n.id] = 0 }
    }

    let maxCol = colMap.values.max() ?? 0
    var columns: [[NodeInput]] = Array(repeating: [], count: maxCol + 1)
    for n in nodes {
        columns[colMap[n.id] ?? 0].append(n)
    }

    // Fonts
    let nodeFont = NSFont.systemFont(ofSize: 12.0, weight: .regular)
    let edgeFont = NSFont.systemFont(ofSize: 10.5, weight: .regular)

    // Measure node boxes
    let maxTextW: CGFloat = 148
    let padX: CGFloat = 14
    let padY: CGFloat = 11
    let lineH: CGFloat = 15.5
    var nodeSizes: [String: CGSize] = [:]
    var nodeLines: [String: [String]] = [:]
    for n in nodes {
        let lines = wrapText(n.label, maxWidth: maxTextW, font: nodeFont)
        nodeLines[n.id] = lines
        let w = max(84, (lines.map { measureText($0, font: nodeFont).width }.max() ?? 60) + padX * 2)
        let h = max(38, CGFloat(lines.count) * lineH + padY * 2)
        nodeSizes[n.id] = CGSize(width: ceil(w), height: ceil(h))
    }

    // Column widths & dynamic horizontal gaps based on adjacent edge label widths
    let colWidths: [CGFloat] = columns.map { colNodes in
        colNodes.map { nodeSizes[$0.id]?.width ?? 90 }.max() ?? 90
    }
    var colGaps: [CGFloat] = Array(repeating: 82, count: max(0, columns.count - 1))
    for e in validEdges {
        let c1 = colMap[e.from] ?? 0
        let c2 = colMap[e.to] ?? 0
        if c2 == c1 + 1, let lbl = e.label, !lbl.isEmpty {
            let lw = measureText(lbl, font: edgeFont).width
            colGaps[c1] = max(colGaps[c1], min(155, lw + 32))
        }
    }

    // Check if there are backward or long-skip edges needing top/bottom arch headroom
    var hasTopArch = false
    var hasBottomArch = false
    for e in validEdges {
        let c1 = colMap[e.from] ?? 0
        let c2 = colMap[e.to] ?? 0
        if c2 < c1 {
            hasTopArch = true
        } else if c2 > c1 + 1 {
            let colNodes = columns[c1]
            let rowIdx = colNodes.firstIndex(where: { $0.id == e.from }) ?? 0
            if colNodes.count > 1 && rowIdx >= colNodes.count / 2 {
                hasBottomArch = true
            } else {
                hasTopArch = true
            }
        }
    }

    let marginX: CGFloat = 22
    let topHeadroom: CGFloat = hasTopArch ? 54 : 20
    let marginBottom: CGFloat = hasBottomArch ? 52 : 20
    let gapY: CGFloat = 24

    let colHeights: [CGFloat] = columns.map { colNodes in
        let sumH = colNodes.reduce(CGFloat(0)) { $0 + (nodeSizes[$1.id]?.height ?? 40) }
        return sumH + CGFloat(max(0, colNodes.count - 1)) * gapY
    }
    let contentH = max(colHeights.max() ?? 60, 72)

    var colX: [CGFloat] = []
    var curX = marginX
    for i in 0..<columns.count {
        colX.append(curX)
        curX += colWidths[i]
        if i < colGaps.count { curX += colGaps[i] }
    }
    let totalW = ceil(curX + marginX)
    let totalH = ceil(topHeadroom + contentH + marginBottom)

    // Compute rects (top-down logical coordinates, flipped when drawing into CGContext)
    var layouts: [String: NodeLayout] = [:]
    for c in 0..<columns.count {
        let colNodes = columns[c]
        let startY = topHeadroom + (contentH - colHeights[c]) / 2.0
        var y = startY
        for (r, n) in colNodes.enumerated() {
            let sz = nodeSizes[n.id] ?? CGSize(width: 90, height: 40)
            let x = colX[c] + (colWidths[c] - sz.width) / 2.0
            layouts[n.id] = NodeLayout(
                id: n.id,
                label: n.label,
                tone: (n.tone ?? "neutral").lowercased(),
                col: c,
                row: r,
                rect: CGRect(x: x, y: y, width: sz.width, height: sz.height)
            )
            y += sz.height + gapY
        }
    }

    // Create 2x retina bitmap context
    let scale: CGFloat = 2.0
    let pxW = Int(ceil(totalW * scale))
    let pxH = Int(ceil(totalH * scale))
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pxW,
        pixelsHigh: pxH,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: totalW, height: totalH)

    NSGraphicsContext.saveGraphicsState()
    let baseCtx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    baseCtx.translateBy(x: 0, y: totalH)
    baseCtx.scaleBy(x: 1, y: -1)
    let nsCtx = NSGraphicsContext(cgContext: baseCtx, flipped: true)
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext

    // White background
    ctx.setFillColor(rgb(255, 255, 255))
    ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))

    let edgeColor = rgb(29, 78, 216) // crisp royal blue matching screenshot

    // Precompute port offsets for forward edges so multi-edges spread cleanly
    var outPorts: [String: [Int]] = [:]
    var inPorts: [String: [Int]] = [:]
    for (idx, e) in validEdges.enumerated() {
        let c1 = layouts[e.from]!.col
        let c2 = layouts[e.to]!.col
        if c2 > c1 {
            outPorts[e.from, default: []].append(idx)
            inPorts[e.to, default: []].append(idx)
        }
    }
    for (k, list) in outPorts {
        outPorts[k] = list.sorted { layouts[validEdges[$0].to]!.rect.midY < layouts[validEdges[$1].to]!.rect.midY }
    }
    for (k, list) in inPorts {
        inPorts[k] = list.sorted { layouts[validEdges[$0].from]!.rect.midY < layouts[validEdges[$1].from]!.rect.midY }
    }

    func portOffset(edgeIdx: Int, list: [Int], height: CGFloat) -> CGFloat {
        guard list.count > 1, let pos = list.firstIndex(of: edgeIdx) else { return 0 }
        let span = min(height * 0.48, CGFloat(list.count - 1) * 10.0)
        return -span / 2.0 + span * CGFloat(pos) / CGFloat(list.count - 1)
    }

    // Draw edges first, collect edge labels to draw cleanly on top of lines
    struct DrawnLabel {
        let text: String
        let center: CGPoint
    }
    var drawnLabels: [DrawnLabel] = []
    var archIndex = 0

    for (idx, e) in validEdges.enumerated() {
        let fromL = layouts[e.from]!
        let toL = layouts[e.to]!
        let r1 = fromL.rect
        let r2 = toL.rect

        var p0: CGPoint
        var p1: CGPoint
        var p2: CGPoint
        var p3: CGPoint
        var labelT: CGFloat = 0.5

        if toL.col == fromL.col + 1 {
            // Standard adjacent forward edge
            let dy1 = portOffset(edgeIdx: idx, list: outPorts[e.from] ?? [], height: r1.height)
            let dy2 = portOffset(edgeIdx: idx, list: inPorts[e.to] ?? [], height: r2.height)
            p0 = CGPoint(x: r1.maxX, y: r1.midY + dy1)
            p3 = CGPoint(x: r2.minX - 1.5, y: r2.midY + dy2)
            let dx = max(24, (p3.x - p0.x) * 0.45)
            p1 = CGPoint(x: p0.x + dx, y: p0.y)
            p2 = CGPoint(x: p3.x - dx, y: p3.y)
        } else if toL.col > fromL.col + 1 {
            // Skip-column forward edge: arch below if starting in lower half of a multi-row column, else above
            let colNodes = columns[fromL.col]
            let goBelow = colNodes.count > 1 && fromL.row >= colNodes.count / 2
            let archLift = CGFloat(30 + archIndex * 18)
            archIndex += 1
            if goBelow {
                let maxYBetween = (fromL.col...toL.col).flatMap { columns[$0] }.compactMap { layouts[$0.id]?.rect.maxY }.max() ?? max(r1.maxY, r2.maxY)
                let archY = min(totalH - 12, maxYBetween + archLift)
                p0 = CGPoint(x: r1.maxX, y: r1.maxY - r1.height * 0.3)
                p3 = CGPoint(x: r2.minX - 1.5, y: r2.maxY - r2.height * 0.3)
                p1 = CGPoint(x: p0.x + (p3.x - p0.x) * 0.25, y: archY)
                p2 = CGPoint(x: p0.x + (p3.x - p0.x) * 0.75, y: archY)
            } else {
                let minYBetween = (fromL.col...toL.col).flatMap { columns[$0] }.compactMap { layouts[$0.id]?.rect.minY }.min() ?? min(r1.minY, r2.minY)
                let archY = max(14, minYBetween - archLift)
                p0 = CGPoint(x: r1.maxX, y: r1.minY + r1.height * 0.3)
                p3 = CGPoint(x: r2.minX - 1.5, y: r2.minY + r2.height * 0.3)
                p1 = CGPoint(x: p0.x + (p3.x - p0.x) * 0.25, y: archY)
                p2 = CGPoint(x: p0.x + (p3.x - p0.x) * 0.75, y: archY)
            }
        } else if toL.col < fromL.col {
            // Backward feedback edge (e.g. Security rules -> Browser): smooth arch above
            let archLift = CGFloat(34 + archIndex * 20)
            archIndex += 1
            let minYBetween = (toL.col...fromL.col).flatMap { columns[$0] }.compactMap { layouts[$0.id]?.rect.minY }.min() ?? min(r1.minY, r2.minY)
            let archY = max(14, minYBetween - archLift)
            p0 = CGPoint(x: r1.minX, y: r1.minY + r1.height * 0.28)
            p3 = CGPoint(x: r2.maxX + 1.5, y: r2.minY + r2.height * 0.28)
            p1 = CGPoint(x: p0.x - (p0.x - p3.x) * 0.26, y: archY)
            p2 = CGPoint(x: p0.x - (p0.x - p3.x) * 0.74, y: archY)
        } else {
            // Same column edge
            let goingDown = r2.midY > r1.midY
            p0 = CGPoint(x: r1.midX, y: goingDown ? r1.maxY : r1.minY)
            p3 = CGPoint(x: r2.midX, y: goingDown ? r2.minY - 1.5 : r2.maxY + 1.5)
            let offset: CGFloat = 20
            p1 = CGPoint(x: p0.x + offset, y: (p0.y + p3.y) / 2)
            p2 = CGPoint(x: p3.x + offset, y: (p0.y + p3.y) / 2)
            labelT = 0.5
        }

        ctx.saveGState()
        ctx.setStrokeColor(edgeColor)
        ctx.setLineWidth(1.25)
        ctx.setLineCap(.round)
        ctx.beginPath()
        ctx.move(to: p0)
        ctx.addCurve(to: p3, control1: p1, control2: p2)
        ctx.strokePath()
        ctx.restoreGState()

        let tangent = bezierTangent(p0, p1, p2, p3, t: 0.98)
        drawArrowhead(ctx: ctx, tip: p3, dir: tangent, color: edgeColor)

        if let lbl = e.label?.trimmingCharacters(in: .whitespacesAndNewlines), !lbl.isEmpty {
            let pt = bezierPoint(p0, p1, p2, p3, t: labelT)
            drawnLabels.append(DrawnLabel(text: lbl, center: pt))
        }
    }

    // Draw edge labels with crisp white pill masks behind them
    let edgeAttrs: [NSAttributedString.Key: Any] = [
        .font: edgeFont,
        .foregroundColor: NSColor(calibratedRed: 0.28, green: 0.33, blue: 0.41, alpha: 1.0)
    ]
    for dl in drawnLabels {
        let sz = (dl.text as NSString).size(withAttributes: edgeAttrs)
        let bgRect = CGRect(
            x: dl.center.x - sz.width / 2 - 4,
            y: dl.center.y - sz.height / 2 - 1.5,
            width: sz.width + 8,
            height: sz.height + 3
        )
        ctx.setFillColor(rgb(255, 255, 255))
        ctx.fill(bgRect)
        let drawPt = NSPoint(x: dl.center.x - sz.width / 2, y: dl.center.y - sz.height / 2)
        (dl.text as NSString).draw(at: drawPt, withAttributes: edgeAttrs)
    }

    // Draw nodes
    for n in nodes {
        guard let nl = layouts[n.id] else { continue }
        let fillColor: CGColor
        let strokeColor: CGColor
        let textColor: NSColor
        switch nl.tone {
        case "bad", "red", "error", "before":
            fillColor = rgb(253, 226, 226)
            strokeColor = rgb(166, 52, 52)
            textColor = NSColor(calibratedRed: 0.18, green: 0.11, blue: 0.11, alpha: 1.0)
        case "good", "green", "ok", "after":
            fillColor = rgb(220, 252, 231)
            strokeColor = rgb(38, 115, 66)
            textColor = NSColor(calibratedRed: 0.08, green: 0.19, blue: 0.12, alpha: 1.0)
        default:
            fillColor = rgb(255, 255, 255)
            strokeColor = rgb(30, 58, 138)
            textColor = NSColor(calibratedRed: 0.12, green: 0.16, blue: 0.23, alpha: 1.0)
        }

        let path = CGPath(roundedRect: nl.rect, cornerWidth: 2.0, cornerHeight: 2.0, transform: nil)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(fillColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(strokeColor)
        ctx.setLineWidth(1.25)
        ctx.strokePath()
        ctx.restoreGState()

        let lines = nodeLines[n.id] ?? [n.label]
        let totalTextH = CGFloat(lines.count) * lineH
        var textY = nl.rect.minY + (nl.rect.height - totalTextH) / 2.0
        let attrs: [NSAttributedString.Key: Any] = [
            .font: nodeFont,
            .foregroundColor: textColor
        ]
        for line in lines {
            let sz = (line as NSString).size(withAttributes: attrs)
            let pt = NSPoint(x: nl.rect.minX + (nl.rect.width - sz.width) / 2.0, y: textY + (lineH - sz.height) / 2.0)
            (line as NSString).draw(at: pt, withAttributes: attrs)
            textY += lineH
        }
    }

    NSGraphicsContext.restoreGraphicsState()

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        fputs("Failed to encode PNG\n", stderr)
        exit(1)
    }
    try pngData.write(to: URL(fileURLWithPath: outputPath))

    let meta = ["width": Int(totalW), "height": Int(totalH)]
    let outJson = try JSONSerialization.data(withJSONObject: meta)
    print(String(data: outJson, encoding: .utf8)!)
}

do {
    try main()
} catch {
    fputs("Error: \(error)\n", stderr)
    exit(1)
}
