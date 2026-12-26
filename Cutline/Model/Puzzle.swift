// Object › Make Puzzle… (Editor/PuzzleWindow.swift): turns an image or a shape into a jigsaw puzzle with about the number of
// pieces asked for. A grid of pieces covers the shape's box; the sides between them get a tab each, in a direction and with
// a small irregularity that come from a seed (Shuffle picks another one). The sides are clipped by the shape, and the
// scraps a grid leaves along a curved edge are joined to the piece beside them, so a circle or a traced sticker gets no
// slivers. Every side is one line, cut once, and lines that go on across the grid stay one line, so the tool lifts less.
//
// The result is one path (in the cut color): the sides first and the outline last, so the pieces stay put until the end.
// The artwork stays below it, in a group with it, and its own cut line goes to Don't Cut (the puzzle's outline replaces
// it); a shape that was only a cut line goes away. Nothing new in the file: paths and groups as always. One undo step.
import CoreGraphics
import Foundation

/// What the Make Puzzle window asks for.
nonisolated struct PuzzleSettings: Equatable, Sendable {
    var pieces = 24
    /// How big the tabs are, as a fraction of the piece's short side (the neck's half width).
    var tab = 0.09
    /// Picks the tabs' directions and irregularities.
    var seed: UInt64 = 1

    static let pieceRange = 2...500
    /// Bigger than this, the tabs of one piece could meet.
    static let tabRange = 0.06...0.11
    /// Pieces with a side shorter than this (mm) get a warning: they tear easily.
    static let smallSide = 15.0
}

nonisolated struct PuzzleLayout: @unchecked Sendable {
    /// The sides between the pieces (open lines, in cutting order) and the shape's outline.
    let seams: CGPath
    let outline: CGPath
    /// How many pieces really come out.
    let pieces: Int
    let columns: Int
    let rows: Int
    /// One piece of the grid, in mm.
    let cell: CGSize

    var path: CGPath {
        let all = CGMutablePath()
        all.addPath(seams)
        all.addPath(outline)
        return all
    }
}

nonisolated enum Puzzle {
    /// The puzzle of `shape` (page mm, even-odd), with the grid turned by `angle` degrees (a turned object's own angle).
    static func make(_ shape: CGPath, angle: Double = 0, settings: PuzzleSettings) -> PuzzleLayout? {
        let radians = -angle * .pi / 180
        var back = CGAffineTransform(rotationAngle: -radians), forth = CGAffineTransform(rotationAngle: radians)
        guard let flat = angle == 0 ? shape : shape.copy(using: &back), let layout = upright(flat, settings) else { return nil }
        guard angle != 0 else { return layout }
        guard let seams = layout.seams.copy(using: &forth) else { return nil }
        return PuzzleLayout(seams: seams, outline: shape, pieces: layout.pieces, columns: layout.columns, rows: layout.rows,
                            cell: layout.cell)
    }

    /// Tries grids until the pieces that come out are as close as possible to the ones asked for: on a rectangle the first
    /// one is right; on other shapes, part of the grid falls outside.
    private static func upright(_ shape: CGPath, _ settings: PuzzleSettings) -> PuzzleLayout? {
        let box = shape.boundingBoxOfPath
        guard !box.isNull, !box.isInfinite, box.width > 1, box.height > 1 else { return nil }
        let wanted = min(max(settings.pieces, PuzzleSettings.pieceRange.lowerBound), PuzzleSettings.pieceRange.upperBound)
        guard let mask = Mask(shape, box: box), mask.share > 0.001 else { return nil }
        var target = Double(wanted) / mask.share
        var best: PuzzleLayout?
        var tried = Set<[Int]>()
        func attempt(_ columns: Int, _ rows: Int) -> PuzzleLayout? {
            // Not in long, thin pieces.
            let cellAspect = max(box.width * Double(rows) / (box.height * Double(columns)), 1e-9)
            guard columns > 0, rows > 0, tried.isEmpty || wanted < 6 || max(cellAspect, 1 / cellAspect) < 1.6, tried.insert([columns, rows]).inserted,
                  let layout = layout(shape, mask, box: box, columns: columns, rows: rows, settings) else { return nil }
            if best.map({ abs(layout.pieces - wanted) < abs($0.pieces - wanted) }) ?? true { best = layout }
            return layout
        }
        for _ in 0..<5 {
            let grid = grid(for: target, box: box)
            guard let layout = attempt(grid.columns, grid.rows), layout.pieces != wanted else { break }
            target *= Double(wanted) / Double(max(layout.pieces, 1))
        }
        // The grids next to the best one, when there are few pieces (one more or less shows, and they are quick to make).
        if let center = best, center.pieces != wanted, wanted <= 150 {
            for (dx, dy) in [(1, 0), (0, 1), (-1, 0), (0, -1), (1, -1), (-1, 1), (1, 1), (-1, -1)] {
                if attempt(center.columns + dx, center.rows + dy)?.pieces == wanted { break }
            }
        }
        return best
    }

    /// The columns and rows with about `count` pieces: close to the count first, then close to square pieces.
    static func grid(for count: Double, box: CGRect) -> (columns: Int, rows: Int) {
        let aspect = box.width / box.height
        let ideal = (count * aspect).squareRoot()
        var best = (columns: 1, rows: max(1, Int(count.rounded()))), bestScore = Double.infinity
        for columns in max(1, Int(ideal * 0.6))...max(1, Int((ideal * 1.7).rounded(.up))) {
            let exact = count / Double(columns)
            for rows in Set([max(1, Int(exact.rounded(.down))), max(1, Int(exact.rounded(.up)))]).sorted() {
                let cellAspect = aspect * Double(rows) / Double(columns)
                let score = abs(Double(columns * rows) - count) / count * 40 + 4 * pow(log(cellAspect), 2)
                if score < bestScore { (best, bestScore) = ((columns, rows), score) }
            }
        }
        return best
    }

    // MARK: One grid

    private static func layout(_ shape: CGPath, _ mask: Mask, box: CGRect, columns: Int, rows: Int,
                               _ settings: PuzzleSettings) -> PuzzleLayout? {
        let cell = CGSize(width: box.width / Double(columns), height: box.height / Double(rows))
        let tab = min(max(settings.tab, PuzzleSettings.tabRange.lowerBound), PuzzleSettings.tabRange.upperBound)
        let reach = min(cell.width, cell.height)
        func corner(_ column: Int, _ row: Int) -> CGPoint {
            CGPoint(x: box.minX + Double(column) * cell.width, y: box.minY + Double(row) * cell.height)
        }
        // Every side between two pieces: the horizontal ones by row, then the vertical ones by column.
        var sides: [Line] = []
        func side(_ a: CGPoint, _ b: CGPoint, _ id: UInt64) {
            var random = Generator(seed: settings.seed &* 0x9E37_79B9_7F4A_7C15 ^ id)
            let up = Bool.random(using: &random)
            let wobble = (0..<5).map { _ in Double.random(in: -0.035...0.035, using: &random) }
            // A tab that would stick out of the shape goes the other way; when neither fits, the side is straight.
            for flip in [up, !up] {
                let line = tabbed(a, b, tab: tab, reach: reach, up: flip, wobble)
                if mask.holds(line) || !mask.touches(a, b) { return sides.append(line) }
            }
            sides.append(Line(start: a, pieces: [.straight(from: a, to: b)]))
        }
        for row in 1..<max(rows, 1) {
            for column in 0..<columns { side(corner(column, row), corner(column + 1, row), UInt64(row * 4096 + column) << 1) }
        }
        for column in 1..<max(columns, 1) {
            for row in 0..<rows { side(corner(column, row), corner(column, row + 1), UInt64(column * 4096 + row) << 1 | 1) }
        }
        let outline = shape
        guard !sides.isEmpty else {
            return PuzzleLayout(seams: CGMutablePath(), outline: outline, pieces: 1, columns: columns, rows: rows, cell: cell)
        }
        let all = CGMutablePath()
        for line in sides { line.add(to: all) }
        var parts = sides.flatMap { mask.clip($0, by: shape) }.filter { $0.length > 0.05 }

        // The pieces as they come out, and which two each part lies between.
        let map = mask.regions(cutBy: all)
        var root = Array(0..<map.areas.count)
        func find(_ i: Int) -> Int {
            var i = i
            while root[i] != i { i = root[i] }
            return i
        }
        let between = parts.map { map.neighbors(of: $0) }
        var areas = map.areas
        // Scraps join the piece they share the longest side with, the smallest first.
        let least = 0.3 * cell.width * cell.height
        var settled = Set<Int>()
        while true {
            let roots = areas.indices.filter { $0 > 0 && root[$0] == $0 && areas[$0] > 0 && areas[$0] < least && !settled.contains($0) }
            guard let scrap = roots.min(by: { areas[$0] < areas[$1] }) else { break }
            var shared: [Int: Double] = [:]
            for (i, pair) in between.enumerated() {
                guard let pair else { continue }
                let a = find(pair.0), b = find(pair.1)
                if a != b, a == scrap || b == scrap { shared[a == scrap ? b : a, default: 0] += parts[i].length }
            }
            guard let neighbor = shared.max(by: { ($0.value, -$0.key) < ($1.value, -$1.key) })?.key else {
                settled.insert(scrap)   // on its own: a small island of the shape
                continue
            }
            root[scrap] = neighbor
            areas[neighbor] += areas[scrap]
        }
        // A line with the same piece on both sides would only be a slit in it.
        parts = zip(parts, between).filter { _, pair in pair.map { find($0.0) != find($0.1) } ?? true }.map(\.0)
        // Specks (less than 1 mm²) are the shape's own edge, not pieces.
        let count = areas.indices.filter { $0 > 0 && root[$0] == $0 && areas[$0] >= 1 }.count

        let seams = CGMutablePath()
        for line in inOrder(joined(parts)) { line.add(to: seams) }
        return PuzzleLayout(seams: seams, outline: outline, pieces: max(count, 1), columns: columns, rows: rows, cell: cell)
    }

    /// A side with its tab, from corner to corner: three curves (the way to the neck, the head and the way out).
    private static func tabbed(_ a: CGPoint, _ b: CGPoint, tab: Double, reach: Double, up: Bool, _ wobble: [Double]) -> Line {
        let length = hypot(b.x - a.x, b.y - a.y)
        let along = CGVector(dx: (b.x - a.x) / length, dy: (b.y - a.y) / length)
        let sign = up ? 1.0 : -1.0
        let across = CGVector(dx: -along.dy * sign, dy: along.dx * sign)
        let t = tab * reach
        let j = wobble.map { $0 * reach }
        /// `l` = part of the side's length plus `extra` mm along it; `w` mm across.
        func p(_ l: Double, _ extra: Double, _ w: Double) -> CGPoint {
            CGPoint(x: a.x + along.dx * (l * length + extra) + across.dx * w, y: a.y + along.dy * (l * length + extra) + across.dy * w)
        }
        let (enter, shift, lift, lean, leave) = (j[0], j[1], j[2] * 0.5, j[3] * 0.5, j[4])
        return Line(start: a, pieces: [
            Curve(p(0.2, 0, enter), p(0.5, shift + lean, -t + lift), p(0.5, -t + shift, t + lift)),
            Curve(p(0.5, -2 * t + shift - lean, 3 * t + lift), p(0.5, 2 * t + shift - lean, 3 * t + lift), p(0.5, t + shift, t + lift)),
            Curve(p(0.5, shift + lean, -t + lift), p(0.8, 0, leave), b),
        ])
    }

    // MARK: Lines

    struct Curve {
        var c1: CGPoint, c2: CGPoint, end: CGPoint
        var isStraight = false

        init(_ c1: CGPoint, _ c2: CGPoint, _ end: CGPoint) {
            self.c1 = c1
            self.c2 = c2
            self.end = end
        }

        static func straight(from a: CGPoint, to b: CGPoint) -> Curve {
            var curve = Curve(a, b, b)
            curve.isStraight = true
            return curve
        }

        func point(from a: CGPoint, _ t: Double) -> CGPoint {
            func mix(_ p: CGPoint, _ q: CGPoint) -> CGPoint { CGPoint(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t) }
            if isStraight { return mix(a, end) }
            let p = mix(a, c1), q = mix(c1, c2), r = mix(c2, end)
            return mix(mix(p, q), mix(q, r))
        }

        /// The part between two parameters, for a curve that starts at `a`.
        func part(from a: CGPoint, _ t0: Double, _ t1: Double) -> (start: CGPoint, curve: Curve) {
            let from = point(from: a, t0), to = point(from: a, t1)
            if isStraight { return (from, .straight(from: from, to: to)) }
            /// The curve's derivative.
            func slope(_ t: Double) -> CGVector {
                let u = 1 - t
                func d(_ a: Double, _ b: Double, _ c: Double, _ e: Double) -> Double { 3 * (u * u * (b - a) + 2 * u * t * (c - b) + t * t * (e - c)) }
                return CGVector(dx: d(a.x, c1.x, c2.x, end.x), dy: d(a.y, c1.y, c2.y, end.y))
            }
            let k = (t1 - t0) / 3, s0 = slope(t0), s1 = slope(t1)
            return (from, Curve(CGPoint(x: from.x + s0.dx * k, y: from.y + s0.dy * k), CGPoint(x: to.x - s1.dx * k, y: to.y - s1.dy * k), to))
        }
    }

    struct Line {
        var start: CGPoint
        var pieces: [Curve]
        var end: CGPoint { pieces.last?.end ?? start }

        func add(to path: CGMutablePath) {
            path.move(to: start)
            for piece in pieces {
                if piece.isStraight { path.addLine(to: piece.end) } else { path.addCurve(to: piece.end, control1: piece.c1, control2: piece.c2) }
            }
        }

        /// Points along the line, 12 for each curve.
        var points: [CGPoint] {
            var result = [start]
            for piece in pieces {
                let a = result[result.count - 1]
                for i in 1...12 {
                    let t = Double(i) / 12, u = 1 - t
                    if piece.isStraight {
                        result.append(CGPoint(x: a.x * u + piece.end.x * t, y: a.y * u + piece.end.y * t))
                    } else {
                        let (k0, k1, k2, k3) = (u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t)
                        result.append(CGPoint(x: k0 * a.x + k1 * piece.c1.x + k2 * piece.c2.x + k3 * piece.end.x,
                                              y: k0 * a.y + k1 * piece.c1.y + k2 * piece.c2.y + k3 * piece.end.y))
                    }
                }
            }
            return result
        }

        var length: Double {
            let p = points
            return zip(p, p.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
        }

        var reversed: Line {
            var result = Line(start: end, pieces: [])
            for i in pieces.indices.reversed() {
                let to = i == 0 ? start : pieces[i - 1].end
                result.pieces.append(pieces[i].isStraight ? .straight(from: pieces[i].end, to: to) : Curve(pieces[i].c2, pieces[i].c1, to))
            }
            return result
        }
    }

    /// Lines that meet end to end and go on the same way become one.
    private static func joined(_ parts: [Line]) -> [Line] {
        func key(_ p: CGPoint) -> [Int] { [Int((p.x * 50).rounded()), Int((p.y * 50).rounded())] }
        /// The overall way of a line, from its start to its end.
        func way(_ line: Line) -> CGVector {
            let dx = line.end.x - line.start.x, dy = line.end.y - line.start.y, d = max(hypot(dx, dy), 1e-9)
            return CGVector(dx: dx / d, dy: dy / d)
        }
        var used = Array(repeating: false, count: parts.count)
        var at: [[Int]: [Int]] = [:]
        for (i, line) in parts.enumerated() {
            at[key(line.start), default: []].append(i)
            at[key(line.end), default: []].append(i)
        }
        func extend(_ chain: Line) -> Line {
            var chain = chain, heading = way(chain)
            while true {
                var next: Line?, index = -1, best = 0.7   // cosine: at most about 45° away
                for i in at[key(chain.end)] ?? [] where !used[i] {
                    let line = key(parts[i].start) == key(chain.end) ? parts[i] : parts[i].reversed
                    let w = way(line), cosine = w.dx * heading.dx + w.dy * heading.dy
                    if cosine > best { (next, index, best) = (line, i, cosine) }
                }
                guard let next else { return chain }
                used[index] = true
                chain.pieces += next.pieces
                heading = way(next)
            }
        }
        var result: [Line] = []
        for i in parts.indices where !used[i] {
            used[i] = true
            result.append(extend(extend(parts[i]).reversed).reversed)
        }
        return result
    }

    /// Each time the line whose end is nearest to where the tool is.
    private static func inOrder(_ lines: [Line]) -> [Line] {
        var left = lines, result: [Line] = []
        guard let box = lines.map(\.start).min(by: { ($0.y, $0.x) < ($1.y, $1.x) }) else { return [] }
        var tool = box
        func distance(_ p: CGPoint) -> Double { hypot(p.x - tool.x, p.y - tool.y) }
        while !left.isEmpty {
            var index = 0, reverse = false, best = Double.infinity
            for (i, line) in left.enumerated() {
                if distance(line.start) < best { (index, reverse, best) = (i, false, distance(line.start)) }
                if distance(line.end) < best { (index, reverse, best) = (i, true, distance(line.end)) }
            }
            let line = left.remove(at: index)
            result.append(reverse ? line.reversed : line)
            tool = result[result.count - 1].end
        }
        return result
    }

    /// The same numbers for the same seed on every Mac (SplitMix64).
    struct Generator: RandomNumberGenerator {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    // MARK: The shape in pixels

    /// The shape drawn small, to tell what is inside it and to count the pieces.
    struct Mask {
        static let longSide = 1400.0
        let box: CGRect
        let width: Int, height: Int
        /// Pixels per mm.
        let scale: Double
        let pixels: [UInt8]
        /// How much of the box the shape fills.
        let share: Double

        init?(_ shape: CGPath, box: CGRect) {
            self.box = box
            scale = Self.longSide / max(box.width, box.height)
            // Two empty pixels around it.
            width = Int((box.width * scale).rounded(.up)) + 4
            height = Int((box.height * scale).rounded(.up)) + 4
            guard let drawn = Self.draw(width, height, box, scale, { context in
                context.addPath(shape)
                context.fillPath(using: .evenOdd)
            }) else { return nil }
            pixels = drawn
            let filled = drawn.withUnsafeBufferPointer { p in
                var n = 0
                for v in p where v != 0 { n += 1 }
                return n
            }
            share = min(1, Double(filled) / (box.width * scale * box.height * scale))
        }

        private static func draw(_ width: Int, _ height: Int, _ box: CGRect, _ scale: Double, _ body: (CGContext) -> Void) -> [UInt8]? {
            var pixels = [UInt8](repeating: 0, count: width * height)
            let done = pixels.withUnsafeMutableBytes { bytes -> Bool in
                guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                context.setShouldAntialias(false)
                context.setFillColor(gray: 1, alpha: 1)
                context.setStrokeColor(gray: 1, alpha: 1)
                // Row 0 is the top of the bitmap, as y in page mm.
                context.translateBy(x: 0, y: Double(height))
                context.scaleBy(x: 1, y: -1)
                context.translateBy(x: 2, y: 2)
                context.scaleBy(x: scale, y: scale)
                context.translateBy(x: -box.minX, y: -box.minY)
                body(context)
                return true
            }
            return done ? pixels : nil
        }

        func index(_ p: CGPoint) -> Int? {
            let x = Int(((p.x - box.minX) * scale + 2).rounded(.down)), y = Int(((p.y - box.minY) * scale + 2).rounded(.down))
            return x >= 0 && y >= 0 && x < width && y < height ? y * width + x : nil
        }

        private func isInside(_ p: CGPoint) -> Bool { index(p).map { pixels[$0] != 0 } ?? false }

        /// Inside the shape itself: the pixels tell, except next to its edge.
        private func isInside(_ p: CGPoint, _ shape: CGPath) -> Bool {
            guard let i = index(p) else { return false }
            let x = i % width, y = i / width
            if x > 0, y > 0, x < width - 1, y < height - 1 {
                let v = pixels[i]
                if [i - 1, i + 1, i - width, i + width, i - width - 1, i - width + 1, i + width - 1, i + width + 1].allSatisfy({ pixels[$0] == v }) {
                    return v != 0
                }
            }
            return shape.contains(p, using: .evenOdd)
        }

        /// The parts of a line inside the shape. (CoreGraphics' own `lineIntersection` adds straight pieces to curves that
        /// start outside.)
        func clip(_ line: Line, by shape: CGPath) -> [Line] {
            var result: [Line] = [], open = false
            var a = line.start
            for piece in line.pieces {
                let steps = 24
                /// At its ends a side may lie right on the outline: what counts there is the point just before.
                func inside(_ i: Int) -> Bool {
                    let t = i == 0 ? 0.002 : i == steps ? 0.998 : Double(i) / Double(steps)
                    return isInside(piece.point(from: a, t), shape)
                }
                var state = inside(0), from = 0.0
                func keep(_ t0: Double, _ t1: Double) {
                    guard t1 - t0 > 1e-6 else { return }
                    let part = t0 == 0 && t1 == 1 ? (start: a, curve: piece) : piece.part(from: a, t0, t1)
                    if open, t0 == 0 { result[result.count - 1].pieces.append(part.curve) } else {
                        result.append(Line(start: part.start, pieces: [part.curve]))
                    }
                    open = t1 == 1
                }
                if !state { open = false }
                for i in 1...steps {
                    let next = inside(i)
                    guard next != state else { continue }
                    var low = Double(i - 1) / Double(steps), high = Double(i) / Double(steps)
                    for _ in 0..<20 {
                        let middle = (low + high) / 2
                        if shape.contains(piece.point(from: a, middle), using: .evenOdd) == state { low = middle } else { high = middle }
                    }
                    if state { keep(from, low) } else { from = high }
                    state = next
                }
                if state { keep(from, 1) } else { open = false }
                a = piece.end
            }
            return result
        }

        /// The whole tab is inside the shape, with a little room around it (the ends of the side may be out).
        func holds(_ line: Line) -> Bool {
            // The way in and out of the neck counts too: cut by the outline there, the tab would be a loose bit.
            guard line.points.dropFirst(5).dropLast(5).allSatisfy(isInside) else { return false }
            let head = line.points.dropFirst(9).dropLast(9)
            let center = head.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x / Double(head.count), y: $0.y + $1.y / Double(head.count)) }
            return head.allSatisfy { p in
                isInside(p) && isInside(CGPoint(x: p.x + (p.x - center.x) * 0.35, y: p.y + (p.y - center.y) * 0.35))
            }
        }

        /// Some of the straight way from a to b is inside the shape.
        func touches(_ a: CGPoint, _ b: CGPoint) -> Bool {
            (0...20).contains { i in
                let t = Double(i) / 20
                return isInside(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }

        /// The shape split by the lines: each region numbered from 1, with its area.
        func regions(cutBy lines: CGPath) -> Regions {
            let cut = Self.draw(width, height, box, scale) { context in
                context.addPath(lines)
                context.setLineWidth(1.6 / scale)
                context.setLineCap(.square)
                context.strokePath()
            } ?? []
            var labels = [Int32](repeating: 0, count: width * height)
            var counts = [0]
            let (width, count) = (width, width * height)
            pixels.withUnsafeBufferPointer { shape in
                cut.withUnsafeBufferPointer { cut in
                    labels.withUnsafeMutableBufferPointer { labels in
                        guard cut.count == count else { return }
                        var stack: [Int] = []
                        for first in 0..<count where shape[first] != 0 && cut[first] == 0 && labels[first] == 0 {
                            let label = Int32(counts.count)
                            var area = 0
                            labels[first] = label
                            stack.append(first)
                            while let i = stack.popLast() {
                                area += 1
                                // The two empty pixels around the shape keep every neighbor in the bitmap.
                                for n in [i - 1, i + 1, i - width, i + width] where shape[n] != 0 && cut[n] == 0 && labels[n] == 0 {
                                    labels[n] = label
                                    stack.append(n)
                                }
                            }
                            counts.append(area)
                        }
                    }
                }
            }
            return Regions(mask: self, labels: labels, areas: counts.map { Double($0) / (scale * scale) })
        }
    }

    struct Regions {
        let mask: Mask
        let labels: [Int32]
        /// mm², by label (0 = nothing).
        let areas: [Double]

        /// The two regions a line lies between, by most of its points; nil when it can't be told.
        func neighbors(of line: Line) -> (Int, Int)? {
            let points = line.points
            var votes: [[Int]: Int] = [:]
            for (a, b) in zip(points, points.dropFirst()) {
                let dx = b.x - a.x, dy = b.y - a.y, d = hypot(dx, dy)
                guard d > 1e-9 else { continue }
                let middle = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), off = 2.5 / mask.scale
                func label(_ side: Double) -> Int {
                    mask.index(CGPoint(x: middle.x - dy / d * off * side, y: middle.y + dx / d * off * side)).map { Int(labels[$0]) } ?? 0
                }
                let one = label(1), other = label(-1)
                if one > 0, other > 0, one != other { votes[[min(one, other), max(one, other)], default: 0] += 1 }
            }
            return votes.max { ($0.value, $1.key[0]) < ($1.value, $0.key[0]) }.map { ($0.key[0], $0.key[1]) }
        }
    }
}

/// What the window works out off the main thread.
nonisolated struct PuzzleSource: @unchecked Sendable, Equatable {
    /// The outline the puzzle fills, page mm.
    let shape: CGPath
    /// The turn of the object it comes from, so a turned picture gets a turned grid.
    let angle: Double
}

extension Document {
    /// What the puzzle is made from: the selected closed cut lines (a traced sticker's contour, not its picture's box);
    /// without any, the selected pictures and closed shapes.
    var puzzleTargets: [CanvasObject] {
        let closed = selectedObjects.filter { !$0.emptyText && !untouchable($0) && CanvasObject.allClosed($0.shapePath.cgPath) }
        let lines = closed.filter(\.goesToCutter)
        return lines.isEmpty ? closed : lines
    }

    var canMakePuzzle: Bool { textEditing == nil && nest == nil && !puzzleTargets.isEmpty }

    var puzzleSource: PuzzleSource? {
        let targets = puzzleTargets
        guard let first = targets.first else { return nil }
        // Where the blade would go: with a printed stroke, its outer edge (Model/PrintedStrokeCut.swift).
        let shape = targets.count == 1 ? first.cutPath
            : targets.dropFirst().reduce(first.cutPath.normalized(using: .evenOdd)) { $0.union($1.cutPath.normalized(using: .evenOdd)) }
        let angle = targets.allSatisfy { abs($0.rotation - first.rotation) < 0.001 } ? first.rotation : 0
        return PuzzleSource(shape: shape, angle: angle)
    }

    /// Puts the puzzle on the canvas over what it was made from (see the top of the file). One undo step.
    func addPuzzle(_ layout: PuzzleLayout) {
        let targets = puzzleTargets
        guard let front = objectsInOrder.last(where: { o in targets.contains { $0.id == o.id } }),
              let free = CanvasObject.freePath(layout.path) else { return }
        registrar()
        var puzzle = CanvasObject(shape: .shapePath(free.subpaths), frame: free.frame,
                                  strokeColor: targets.first(where: \.goesToCutter)?.strokeColor ?? .red)
        puzzle.strokeWidth = 0
        puzzle.fill = nil
        puzzle.cutsLine = true
        puzzle.layer = front.layer
        puzzle.label = String(localized: "Puzzle")

        // The artwork stays, without its own cut; a shape that was only a line goes away.
        func isArtwork(_ o: CanvasObject) -> Bool { o.image != nil || o.fill != nil || o.gradient != nil || o.strokeWidth > 0 }
        let ids = Set(targets.map(\.id))
        let going = Set(targets.filter { !isArtwork($0) }.map(\.id))
        let staying = selection.subtracting(going)
        for i in objects.indices where ids.contains(objects[i].id) && objects[i].cutsLine { objects[i].cutOff = true }
        let place = (objects.lastIndex { $0.id == front.id } ?? objects.count - 1) + 1
        objects.insert(puzzle, at: place)
        objects.removeAll { going.contains($0.id) }
        selection = staying.union([puzzle.id])
        guard !staying.isEmpty else { return }
        // Together, so they move as one: in the group they already have, or in a new one.
        let groups = Set(objects.filter { staying.contains($0.id) }.map(\.groups.first))
        if groups.count == 1, let group = groups.first ?? nil, let i = objects.firstIndex(where: { $0.id == puzzle.id }) {
            objects[i].groups = [group]
        } else {
            groupSelectionInPlace()
        }
    }
}
