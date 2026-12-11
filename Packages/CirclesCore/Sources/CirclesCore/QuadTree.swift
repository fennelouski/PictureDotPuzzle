import CoreGraphics
import Foundation

/// The shape of a canvas: a few square root cells, each of which can be split `maxDepth` times.
public struct CanvasGrid: Codable, Sendable, Hashable {
    public let columns: Int
    public let rows: Int
    /// Deepest level a dot can reach. Level 0 is a root cell.
    public let maxDepth: Int

    public init(columns: Int, rows: Int, maxDepth: Int) {
        self.columns = max(1, min(columns, 32))
        self.rows = max(1, min(rows, 32))
        self.maxDepth = max(0, min(maxDepth, 10))
    }

    public init(aspect: CanvasAspect, maxDepth: Int) {
        self.init(columns: aspect.cells.columns, rows: aspect.cells.rows, maxDepth: maxDepth)
    }

    /// A grid whose smallest dots are about `minDotPixels` across when the canvas is drawn
    /// `longSidePixels` long, without exceeding `maxLeaves` dots.
    public static func fitting(aspect: CanvasAspect, longSidePixels: CGFloat, minDotPixels: CGFloat = 3,
                               maxLeaves: Int = 400_000) -> CanvasGrid {
        let (columns, rows) = aspect.cells
        let rootPixels = longSidePixels / CGFloat(max(columns, rows))
        var depth = 0
        while depth < 10,
              rootPixels / CGFloat(1 << (depth + 1)) >= minDotPixels,
              columns * rows * (1 << (2 * (depth + 1))) <= maxLeaves {
            depth += 1
        }
        return CanvasGrid(columns: columns, rows: rows, maxDepth: depth)
    }

    public var aspectRatio: CGFloat { CGFloat(columns) / CGFloat(rows) }
    public var rootCount: Int { columns * rows }
    /// Whether the canvas opens as one big dot that first splits into the root cells.
    public var hasWhole: Bool { rootCount > 1 }
    public func columns(at level: Int) -> Int { columns << level }
    public func rows(at level: Int) -> Int { rows << level }
    public func cellCount(at level: Int) -> Int { rootCount << (2 * level) }
    public var leafCapacity: Int { cellCount(at: maxDepth) }

    /// Number of splits needed to finish the canvas.
    public var totalSplits: Int {
        var total = hasWhole ? 1 : 0
        for level in 0..<maxDepth { total += cellCount(at: level) }
        return total
    }
}

/// One cell of the tree. `level == -1` is the opening dot that covers the whole canvas.
public struct Cell: Hashable, Sendable, Codable {
    public var level: Int
    public var x: Int
    public var y: Int

    public init(level: Int, x: Int, y: Int) {
        self.level = level
        self.x = x
        self.y = y
    }

    public static let whole = Cell(level: -1, x: 0, y: 0)
    public var isWhole: Bool { level < 0 }
    public var parent: Cell { level <= 0 ? .whole : Cell(level: level - 1, x: x >> 1, y: y >> 1) }
}

/// What the GPU draws for one dot. 16 bytes, layout matched by the Metal shader.
public struct DotInstance: Sendable, Equatable {
    public var x: UInt16
    public var y: UInt16
    /// -1 for the whole-canvas dot.
    public var level: Int16
    /// Stable per-dot random bits (shape wobble, sparkle phase).
    public var seed: UInt16
    /// Scene time the dot appeared, in seconds. Drives the pop animation.
    public var birth: Float
    public var reserved: Float = 0

    public var cell: Cell { Cell(level: Int(level), x: Int(x), y: Int(y)) }
}

/// One recorded split, enough to replay a reveal.
public struct SplitEvent: Sendable, Equatable, Codable {
    public var time: Float
    public var level: Int8
    public var x: UInt16
    public var y: UInt16

    public init(time: Float, cell: Cell) {
        self.time = time
        self.level = Int8(cell.level)
        self.x = UInt16(cell.x)
        self.y = UInt16(cell.y)
    }

    public var cell: Cell { Cell(level: Int(level), x: Int(x), y: Int(y)) }
}

/// The dots currently on a canvas, kept as a flat array ready for instanced drawing.
///
/// Not thread-safe: mutate and read from one thread (the main thread for the live canvas; an
/// export uses its own copy).
public struct QuadTree: Sendable {
    public let grid: CanvasGrid
    /// Current dots, in no particular order.
    public private(set) var instances: [DotInstance] = []
    /// Splits performed so far, in order. Cleared by `reset()`.
    public private(set) var log: [SplitEvent] = []
    public private(set) var splitCount = 0
    /// Splits made at each level; index 0 is the whole-canvas dot when the grid has one.
    private var levelSplits: [Int]

    /// Index into `instances` for each cell that is currently a dot, or -1. One array per level.
    private var slots: [[Int32]]
    private var wholeSlot: Int32 = -1

    // Dirty tracking for the single renderer that mirrors `instances` into a GPU buffer.
    private var dirtyFull = true
    private var dirtyReplaced: [Int] = []
    private var dirtyAppendStart = 0

    public init(grid: CanvasGrid) {
        self.grid = grid
        slots = (0...grid.maxDepth).map { Array(repeating: -1, count: grid.cellCount(at: $0)) }
        levelSplits = Array(repeating: 0, count: grid.maxDepth + 1)
        reset()
    }

    /// Back to the opening state.
    public mutating func reset(time: Float = -1000) {
        for level in slots.indices {
            slots[level].withUnsafeMutableBufferPointer { $0.update(repeating: -1) }
        }
        instances.removeAll(keepingCapacity: true)
        log.removeAll(keepingCapacity: true)
        splitCount = 0
        for index in levelSplits.indices { levelSplits[index] = 0 }
        if grid.hasWhole {
            instances.append(DotInstance(x: 0, y: 0, level: -1, seed: 0x5eed, birth: time))
            wholeSlot = 0
        } else {
            instances.append(DotInstance(x: 0, y: 0, level: 0, seed: 0x5eed, birth: time))
            slots[0][0] = 0
            wholeSlot = -1
        }
        dirtyFull = true
        dirtyReplaced.removeAll(keepingCapacity: true)
        dirtyAppendStart = 0
    }

    // MARK: Queries

    public var dotCount: Int { instances.count }
    /// How revealed the picture looks, 0...1. Each level counts the same, so the first few big splits
    /// move it as much as the thousands of tiny ones at the end (a plain split count would sit near
    /// zero until the last moments).
    public var progress: Double {
        let whole = grid.hasWhole ? 1 : 0
        let levels = grid.maxDepth + whole
        guard levels > 0 else { return 1 }
        var sum = whole == 1 ? Double(levelSplits[0]) : 0
        for level in 0..<grid.maxDepth {
            sum += Double(levelSplits[level + 1]) / Double(grid.cellCount(at: level))
        }
        return sum / Double(levels)
    }
    public var isComplete: Bool { splitCount >= grid.totalSplits }
    /// True while the canvas still shows only the opening dot.
    public var isUntouched: Bool { splitCount == 0 }

    public func isDot(_ cell: Cell) -> Bool { slot(of: cell) >= 0 }
    public func canSplit(_ cell: Cell) -> Bool { cell.level < grid.maxDepth && isDot(cell) }

    /// The dot covering a point given in unit coordinates (origin top-left of the canvas).
    public func dot(atUnitPoint point: CGPoint) -> Cell? {
        guard point.x.isFinite, point.y.isFinite else { return nil }
        if wholeSlot >= 0 { return .whole }
        let u = min(max(point.x, 0), 0.999_999), v = min(max(point.y, 0), 0.999_999)
        for level in 0...grid.maxDepth {
            let x = Int(u * CGFloat(grid.columns(at: level))), y = Int(v * CGFloat(grid.rows(at: level)))
            if slots[level][y * grid.columns(at: level) + x] >= 0 { return Cell(level: level, x: x, y: y) }
        }
        return nil
    }

    /// The center and side length of a cell in unit coordinates of the canvas width and height.
    public func unitFrame(of cell: Cell) -> CGRect {
        if cell.isWhole {
            let side = CGFloat(min(grid.columns, grid.rows))
            let w = side / CGFloat(grid.columns), h = side / CGFloat(grid.rows)
            return CGRect(x: 0.5 - w / 2, y: 0.5 - h / 2, width: w, height: h)
        }
        let columns = CGFloat(grid.columns(at: cell.level)), rows = CGFloat(grid.rows(at: cell.level))
        return CGRect(x: CGFloat(cell.x) / columns, y: CGFloat(cell.y) / rows, width: 1 / columns, height: 1 / rows)
    }

    // MARK: Mutation

    /// Splits the dot under a unit point. Returns the cell that was split, or nil if nothing can split there.
    @discardableResult
    public mutating func split(atUnitPoint point: CGPoint, time: Float) -> Cell? {
        guard let cell = dot(atUnitPoint: point), split(cell, time: time) else { return nil }
        return cell
    }

    /// Splits one dot into its children. Returns false if the cell is not a dot or is already the smallest size.
    @discardableResult
    public mutating func split(_ cell: Cell, time: Float) -> Bool {
        guard cell.level < grid.maxDepth else { return false }
        let index = slot(of: cell)
        guard index >= 0 else { return false }

        if cell.isWhole {
            wholeSlot = -1
            var first = true
            for y in 0..<grid.rows {
                for x in 0..<grid.columns {
                    place(Cell(level: 0, x: x, y: y), time: time, reusing: first ? Int(index) : nil)
                    first = false
                }
            }
        } else {
            slots[cell.level][cell.y * grid.columns(at: cell.level) + cell.x] = -1
            let level = cell.level + 1, x = cell.x << 1, y = cell.y << 1
            place(Cell(level: level, x: x, y: y), time: time, reusing: Int(index))
            place(Cell(level: level, x: x + 1, y: y), time: time, reusing: nil)
            place(Cell(level: level, x: x, y: y + 1), time: time, reusing: nil)
            place(Cell(level: level, x: x + 1, y: y + 1), time: time, reusing: nil)
        }
        splitCount += 1
        levelSplits[cell.level + 1] += 1
        log.append(SplitEvent(time: time, cell: cell))
        return true
    }

    /// Replays a recorded split. Invalid events are ignored.
    @discardableResult
    public mutating func apply(_ event: SplitEvent, time: Float? = nil) -> Bool {
        let cell = event.cell
        guard cell.isWhole || (cell.level >= 0 && cell.level < grid.maxDepth
                               && cell.x >= 0 && cell.x < grid.columns(at: cell.level)
                               && cell.y >= 0 && cell.y < grid.rows(at: cell.level)) else { return false }
        return split(cell, time: time ?? event.time)
    }

    /// Splits everything down to `depth` at once (no log entries are skipped; each split is recorded).
    public mutating func splitAll(toDepth depth: Int, time: Float) {
        let target = min(depth, grid.maxDepth)
        if wholeSlot >= 0 { split(.whole, time: time) }
        guard target > 0 else { return }
        var index = 0
        while index < instances.count {
            let cell = instances[index].cell
            // A split replaces `index` with the first child, so revisit the same index.
            if cell.level < target, split(cell, time: time) { continue }
            index += 1
        }
    }

    private func slot(of cell: Cell) -> Int32 {
        if cell.isWhole { return wholeSlot }
        guard cell.level <= grid.maxDepth, cell.x >= 0, cell.y >= 0,
              cell.x < grid.columns(at: cell.level), cell.y < grid.rows(at: cell.level) else { return -1 }
        return slots[cell.level][cell.y * grid.columns(at: cell.level) + cell.x]
    }

    private mutating func place(_ cell: Cell, time: Float, reusing index: Int?) {
        // A cheap integer hash so each dot keeps the same random bits for its whole life.
        var h = UInt32(truncatingIfNeeded: cell.x &* 73_856_093 ^ cell.y &* 19_349_663 ^ (cell.level + 2) &* 83_492_791)
        h ^= h >> 13; h = h &* 0x5bd1_e995; h ^= h >> 15
        let dot = DotInstance(x: UInt16(cell.x), y: UInt16(cell.y), level: Int16(cell.level),
                              seed: UInt16(truncatingIfNeeded: h), birth: time)
        let target: Int
        if let index {
            instances[index] = dot
            target = index
            if !dirtyFull, index < dirtyAppendStart { dirtyReplaced.append(index) }
        } else {
            target = instances.count
            instances.append(dot)
        }
        slots[cell.level][cell.y * grid.columns(at: cell.level) + cell.x] = Int32(target)
    }

    // MARK: Renderer sync

    /// What changed in `instances` since the last call.
    public struct Changes: Sendable {
        /// Everything must be copied again.
        public var full: Bool
        /// Indices whose contents were replaced in place.
        public var replaced: [Int]
        /// New instances occupy `appendedFrom..<instances.count`.
        public var appendedFrom: Int
        public var isEmpty: Bool { !full && replaced.isEmpty && appendedFrom < 0 }
    }

    /// Returns and clears the pending changes. Only one consumer may use this.
    public mutating func takeChanges() -> Changes {
        let appended = dirtyAppendStart < instances.count ? dirtyAppendStart : -1
        let changes = Changes(full: dirtyFull, replaced: dirtyReplaced, appendedFrom: dirtyFull ? 0 : appended)
        dirtyFull = false
        dirtyReplaced.removeAll(keepingCapacity: true)
        dirtyAppendStart = instances.count
        return changes
    }

    /// Forces the next `takeChanges()` to report a full copy (a new renderer attached).
    public mutating func markAllDirty() { dirtyFull = true }
}
