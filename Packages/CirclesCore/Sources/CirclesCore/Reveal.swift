import CoreGraphics
import Foundation

/// SplitMix64. Deterministic so a seed always gives the same reveal.
public struct SeededRandom: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in 0..<1.
    public mutating func unit() -> Double { Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0) }
}

/// A grid of 0...1 weights laid over the canvas (row-major, origin top-left), such as saliency or depth.
public struct WeightMap: Sendable, Equatable {
    public let columns: Int
    public let rows: Int
    public let values: [Float]

    public init?(columns: Int, rows: Int, values: [Float]) {
        guard columns > 0, rows > 0, values.count == columns * rows else { return nil }
        self.columns = columns
        self.rows = rows
        self.values = values
    }

    /// Weight at a unit point.
    public func value(atUnitX u: CGFloat, y v: CGFloat) -> Float {
        let x = min(columns - 1, max(0, Int(u * CGFloat(columns))))
        let y = min(rows - 1, max(0, Int(v * CGFloat(rows))))
        return values[y * columns + x]
    }
}

/// Plans the order an automatic reveal splits dots in.
public enum RevealPlanner {
    /// Every split needed to take `tree` from its current state to `depth` (default: finished), in play order.
    /// Event times are left at 0; use `ReplayTimeline` to spread them over a duration.
    public static func plan(from tree: QuadTree, order: RevealOrder, seed: UInt64 = 1,
                            weights: WeightMap? = nil, toDepth depth: Int? = nil) -> [SplitEvent] {
        let grid = tree.grid
        let target = min(depth ?? grid.maxDepth, grid.maxDepth)
        var random = SeededRandom(seed: seed)
        var heap = Heap()
        var events: [SplitEvent] = []
        events.reserveCapacity(grid.totalSplits - tree.splitCount)

        func priority(_ cell: Cell) -> Double {
            // Bigger dots always go before smaller ones would overtake them by a full level, so the
            // picture sharpens evenly; `bias` (0...1) orders dots within that and lets strong regions
            // run about one level ahead.
            let frame = tree.unitFrame(of: cell)
            let cx = frame.midX, cy = frame.midY
            let bias: Double
            switch order {
            case .random:
                bias = random.unit()
            case .centerOut:
                bias = 1 - min(1, hypot(cx - 0.5, cy - 0.5) / 0.7072)
            case .topDown:
                bias = 1 - cy
            case .spiral:
                let angle = (atan2(cy - 0.5, cx - 0.5) + .pi) / (2 * .pi)
                let ring = min(1, hypot(cx - 0.5, cy - 0.5) / 0.7072)
                bias = 1 - (ring * 0.75 + angle * 0.25)
            case .smart, .depth:
                bias = Double(weights?.value(atUnitX: cx, y: cy) ?? Float(1 - min(1, hypot(cx - 0.5, cy - 0.5) / 0.7072)))
            }
            let jitter = random.unit() * 0.08
            let lead = (order == .smart || order == .depth) ? 1.6 : 0.9
            return -Double(cell.level) + bias * lead + jitter
        }

        for instance in tree.instances where instance.cell.level < target {
            heap.push(instance.cell, priority(instance.cell))
        }
        while let cell = heap.pop() {
            events.append(SplitEvent(time: 0, cell: cell))
            if cell.isWhole {
                guard target > 0 else { continue }
                for y in 0..<grid.rows { for x in 0..<grid.columns {
                    let child = Cell(level: 0, x: x, y: y)
                    heap.push(child, priority(child))
                } }
            } else if cell.level + 1 < target {
                let level = cell.level + 1, x = cell.x << 1, y = cell.y << 1
                for (dx, dy) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
                    let child = Cell(level: level, x: x + dx, y: y + dy)
                    heap.push(child, priority(child))
                }
            }
        }
        return events
    }

    /// A max-heap of cells by priority.
    private struct Heap {
        private var items: [(cell: Cell, priority: Double)] = []

        mutating func push(_ cell: Cell, _ priority: Double) {
            items.append((cell, priority))
            var child = items.count - 1
            while child > 0 {
                let parent = (child - 1) / 2
                guard items[child].priority > items[parent].priority else { break }
                items.swapAt(child, parent)
                child = parent
            }
        }

        mutating func pop() -> Cell? {
            guard let top = items.first else { return nil }
            let last = items.removeLast()
            if !items.isEmpty {
                items[0] = last
                var parent = 0
                while true {
                    let left = parent * 2 + 1, right = left + 1
                    var best = parent
                    if left < items.count, items[left].priority > items[best].priority { best = left }
                    if right < items.count, items[right].priority > items[best].priority { best = right }
                    if best == parent { break }
                    items.swapAt(parent, best)
                    parent = best
                }
            }
            return top.cell
        }
    }
}

/// Spreads split events over time.
public enum ReplayTimeline {
    /// Re-times events (keeping their order) to fill `duration` seconds starting at `start`.
    ///
    /// The number of dots grows fourfold per level, so evenly spaced events would rush the big early
    /// splits and spend almost the whole time on specks. `exponent` below 1 slows the start: event
    /// `i` of `n` lands at `duration * (i / n) ^ exponent`.
    public static func retimed(_ events: [SplitEvent], duration: Double, start: Double = 0,
                               exponent: Double = 0.3) -> [SplitEvent] {
        guard events.count > 1, duration > 0 else {
            return events.map { var e = $0; e.time = Float(start); return e }
        }
        let n = Double(events.count - 1)
        return events.enumerated().map { index, event in
            var e = event
            e.time = Float(start + duration * pow(Double(index) / n, exponent))
            return e
        }
    }

    /// Number of events due by `time` in an array sorted by time.
    public static func count(of events: [SplitEvent], dueBy time: Float, from start: Int = 0) -> Int {
        var low = start, high = events.count
        while low < high {
            let mid = (low + high) / 2
            if events[mid].time <= time { low = mid + 1 } else { high = mid }
        }
        return low
    }
}

/// A recorded reveal that can be stored and replayed.
public struct ReplayLog: Sendable, Equatable {
    public var grid: CanvasGrid
    public var events: [SplitEvent]

    public init(grid: CanvasGrid, events: [SplitEvent]) {
        self.grid = grid
        self.events = events
    }

    private static let magic: UInt32 = 0x4352_434C // "CRCL"

    /// Compact binary form: 12-byte header then 9 bytes per event.
    public func encoded() -> Data {
        var data = Data(capacity: 12 + events.count * 9)
        func append<T>(_ value: T) { withUnsafeBytes(of: value) { data.append(contentsOf: $0) } }
        append(Self.magic.littleEndian)
        append(UInt8(grid.columns)); append(UInt8(grid.rows)); append(UInt8(grid.maxDepth)); append(UInt8(1))
        append(UInt32(events.count).littleEndian)
        for event in events {
            append(event.time.bitPattern.littleEndian)
            append(event.level)
            append(event.x.littleEndian)
            append(event.y.littleEndian)
        }
        return data
    }

    /// Reads `encoded()` output. Returns nil for anything malformed; events that cannot apply are dropped.
    public init?(data: Data) {
        guard data.count >= 12 else { return nil }
        let bytes = [UInt8](data)
        func u32(_ offset: Int) -> UInt32 {
            UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
        }
        guard u32(0) == Self.magic, bytes[7] == 1 else { return nil }
        let grid = CanvasGrid(columns: Int(bytes[4]), rows: Int(bytes[5]), maxDepth: Int(bytes[6]))
        guard grid.columns == Int(bytes[4]), grid.rows == Int(bytes[5]), grid.maxDepth == Int(bytes[6]) else { return nil }
        let count = Int(u32(8))
        guard count <= grid.totalSplits, bytes.count == 12 + count * 9 else { return nil }
        var events: [SplitEvent] = []
        events.reserveCapacity(count)
        var tree = QuadTree(grid: grid)
        for index in 0..<count {
            let o = 12 + index * 9
            let time = Float(bitPattern: u32(o))
            let level = Int(Int8(bitPattern: bytes[o + 4]))
            let x = Int(UInt16(bytes[o + 5]) | UInt16(bytes[o + 6]) << 8)
            let y = Int(UInt16(bytes[o + 7]) | UInt16(bytes[o + 8]) << 8)
            guard time.isFinite, level >= -1, level < grid.maxDepth else { continue }
            let event = SplitEvent(time: time, cell: Cell(level: level, x: level < 0 ? 0 : x, y: level < 0 ? 0 : y))
            if tree.apply(event) { events.append(event) }
        }
        self.grid = grid
        self.events = events
    }

    /// The tree after applying the first `count` events (all by default).
    public func tree(upTo count: Int? = nil) -> QuadTree {
        var tree = QuadTree(grid: grid)
        for event in events.prefix(count ?? events.count) { tree.apply(event) }
        return tree
    }
}
