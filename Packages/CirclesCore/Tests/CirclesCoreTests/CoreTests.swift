import CoreGraphics
import Foundation
import Testing
@testable import CirclesCore

@Suite struct QuadTreeTests {
    @Test func squareGridStartsWithOneDotAndSplitsInFour() {
        var tree = QuadTree(grid: CanvasGrid(aspect: .square, maxDepth: 3))
        #expect(tree.dotCount == 1)
        #expect(tree.dot(atUnitPoint: CGPoint(x: 0.9, y: 0.1)) == Cell(level: 0, x: 0, y: 0))
        let first = tree.split(atUnitPoint: CGPoint(x: 0.9, y: 0.1), time: 0)
        #expect(first == Cell(level: 0, x: 0, y: 0))
        #expect(tree.dotCount == 4)
        #expect(tree.dot(atUnitPoint: CGPoint(x: 0.9, y: 0.1)) == Cell(level: 1, x: 1, y: 0))
        #expect(tree.dot(atUnitPoint: CGPoint(x: 0.1, y: 0.9)) == Cell(level: 1, x: 0, y: 1))
    }

    @Test func storyGridOpensWithWholeDot() {
        var tree = QuadTree(grid: CanvasGrid(aspect: .story916, maxDepth: 2))
        #expect(tree.dotCount == 1)
        #expect(tree.dot(atUnitPoint: CGPoint(x: 0.5, y: 0.5)) == .whole)
        let didSplit = tree.split(.whole, time: 0)
        #expect(didSplit)
        #expect(tree.dotCount == 144)
        #expect(tree.dot(atUnitPoint: CGPoint(x: 0.999, y: 0.999)) == Cell(level: 0, x: 8, y: 15))
    }

    @Test func splitAllCompletesAndCountsMatch() {
        for aspect in CanvasAspect.allCases {
            let grid = CanvasGrid(aspect: aspect, maxDepth: 3)
            var tree = QuadTree(grid: grid)
            tree.splitAll(toDepth: 3, time: 0)
            #expect(tree.isComplete)
            #expect(tree.dotCount == grid.leafCapacity)
            #expect(tree.splitCount == grid.totalSplits)
            #expect(tree.progress == 1)
            let extra = tree.split(atUnitPoint: CGPoint(x: 0.3, y: 0.3), time: 1)
            #expect(extra == nil)
            // Every instance is unique and findable.
            #expect(Set(tree.instances.map(\.cell)).count == tree.dotCount)
        }
    }

    @Test func slotsStayConsistentUnderRandomSplits() {
        var tree = QuadTree(grid: CanvasGrid(aspect: .portrait45, maxDepth: 4))
        var random = SeededRandom(seed: 7)
        for step in 0..<3000 {
            tree.split(atUnitPoint: CGPoint(x: random.unit(), y: random.unit()), time: Float(step))
        }
        for (index, instance) in tree.instances.enumerated() {
            #expect(tree.isDot(instance.cell))
            let frame = tree.unitFrame(of: instance.cell)
            #expect(tree.dot(atUnitPoint: CGPoint(x: frame.midX, y: frame.midY)) == instance.cell, "instance \(index)")
        }
        // Area is conserved: dots tile the canvas exactly.
        let area = tree.instances.reduce(0.0) { $0 + Double(tree.unitFrame(of: $1.cell).width * tree.unitFrame(of: $1.cell).height) }
        #expect(abs(area - 1) < 1e-9)
    }

    @Test func changesDescribeEveryMutation() {
        var tree = QuadTree(grid: CanvasGrid(aspect: .square, maxDepth: 4))
        var mirror: [DotInstance] = []
        func sync(_ tree: inout QuadTree) {
            let changes = tree.takeChanges()
            if changes.full { mirror = tree.instances; return }
            for index in changes.replaced { mirror[index] = tree.instances[index] }
            if changes.appendedFrom >= 0 { mirror.append(contentsOf: tree.instances[changes.appendedFrom...]) }
        }
        sync(&tree)
        var random = SeededRandom(seed: 3)
        for step in 0..<400 {
            for _ in 0..<Int(random.unit() * 5) {
                tree.split(atUnitPoint: CGPoint(x: random.unit(), y: random.unit()), time: Float(step))
            }
            sync(&tree)
            #expect(mirror == tree.instances)
        }
        #expect(tree.takeChanges().isEmpty)
    }

    @Test func progressWeighsEveryLevelEqually() {
        var tree = QuadTree(grid: CanvasGrid(aspect: .square, maxDepth: 4))
        #expect(tree.progress == 0)
        tree.split(Cell(level: 0, x: 0, y: 0), time: 0)
        #expect(tree.progress == 0.25) // one of four levels done
        tree.splitAll(toDepth: 2, time: 0)
        #expect(tree.progress == 0.5)
        var story = QuadTree(grid: CanvasGrid(aspect: .story916, maxDepth: 3))
        story.split(.whole, time: 0)
        #expect(story.progress == 0.25) // the whole-canvas dot is a level of its own
        story.splitAll(toDepth: 3, time: 0)
        #expect(story.progress == 1 && story.isComplete)
    }

    @Test func fittingGridRespectsPixelAndLeafLimits() {
        let grid = CanvasGrid.fitting(aspect: .square, longSidePixels: 1200, minDotPixels: 3, maxLeaves: 400_000)
        #expect(grid.maxDepth == 8) // 1200 / 256 = 4.7 px; 512 would be 2.3 px
        let story = CanvasGrid.fitting(aspect: .story916, longSidePixels: 2600, minDotPixels: 3, maxLeaves: 400_000)
        #expect(story.leafCapacity <= 400_000)
        #expect(story.maxDepth >= 4)
    }
}

@Suite struct RevealTests {
    @Test func planFinishesTheTreeFromAnyState() {
        for order in RevealOrder.allCases {
            var tree = QuadTree(grid: CanvasGrid(aspect: .portrait34, maxDepth: 3))
            tree.split(.whole, time: 0)
            tree.split(atUnitPoint: CGPoint(x: 0.2, y: 0.7), time: 0)
            let plan = RevealPlanner.plan(from: tree, order: order, seed: 42)
            #expect(plan.count == tree.grid.totalSplits - tree.splitCount)
            for event in plan {
                let applied = tree.apply(event)
                #expect(applied, "order \(order) produced an invalid split")
            }
            #expect(tree.isComplete)
        }
    }

    @Test func planIsDeterministicAndSeedDependent() {
        let tree = QuadTree(grid: CanvasGrid(aspect: .square, maxDepth: 4))
        let a = RevealPlanner.plan(from: tree, order: .random, seed: 9)
        let b = RevealPlanner.plan(from: tree, order: .random, seed: 9)
        let c = RevealPlanner.plan(from: tree, order: .random, seed: 10)
        #expect(a == b)
        #expect(a != c)
    }

    @Test func smartPlanFavorsHeavyRegion() throws {
        // All weight in the top-left quadrant: its deepest splits should come earlier on average.
        var values = [Float](repeating: 0.05, count: 64)
        for y in 0..<4 { for x in 0..<4 { values[y * 8 + x] = 1 } }
        let weights = try #require(WeightMap(columns: 8, rows: 8, values: values))
        let tree = QuadTree(grid: CanvasGrid(aspect: .square, maxDepth: 5))
        let plan = RevealPlanner.plan(from: tree, order: .smart, seed: 1, weights: weights)
        func meanIndex(_ inside: Bool) -> Double {
            let indices = plan.enumerated().filter { _, e in
                guard e.level == 4 else { return false }
                let isInside = e.x < 8 && e.y < 8
                return isInside == inside
            }.map { Double($0.offset) }
            return indices.reduce(0, +) / Double(indices.count)
        }
        #expect(meanIndex(true) < meanIndex(false))
    }

    @Test func partialDepthPlanStopsEarly() {
        let tree = QuadTree(grid: CanvasGrid(aspect: .square, maxDepth: 6))
        let plan = RevealPlanner.plan(from: tree, order: .centerOut, toDepth: 2)
        #expect(plan.count == 1 + 4)
    }

    @Test func retimingIsMonotonicAndFillsDuration() {
        let tree = QuadTree(grid: CanvasGrid(aspect: .square, maxDepth: 4))
        let plan = ReplayTimeline.retimed(RevealPlanner.plan(from: tree, order: .random), duration: 6, start: 1)
        #expect(plan.first?.time == 1)
        #expect(abs((plan.last?.time ?? 0) - 7) < 1e-4)
        #expect(zip(plan, plan.dropFirst()).allSatisfy { $0.time <= $1.time })
        #expect(ReplayTimeline.count(of: plan, dueBy: 0.5) == 0)
        #expect(ReplayTimeline.count(of: plan, dueBy: 7.01) == plan.count)
    }

    @Test func replayLogRoundTripsAndRejectsGarbage() throws {
        var tree = QuadTree(grid: CanvasGrid(aspect: .landscape43, maxDepth: 3))
        var random = SeededRandom(seed: 11)
        for step in 0..<500 { tree.split(atUnitPoint: CGPoint(x: random.unit(), y: random.unit()), time: Float(step) * 0.01) }
        let log = ReplayLog(grid: tree.grid, events: tree.log)
        let decoded = try #require(ReplayLog(data: log.encoded()))
        #expect(decoded == log)
        #expect(decoded.tree().instances == tree.instances)
        #expect(ReplayLog(data: Data([1, 2, 3])) == nil)
        var corrupt = log.encoded()
        corrupt.removeLast(4)
        #expect(ReplayLog(data: corrupt) == nil)
        // A split that cannot apply is dropped instead of trusted.
        var bogus = ReplayLog(grid: tree.grid, events: [SplitEvent(time: 0, cell: Cell(level: 2, x: 1, y: 1))]).encoded()
        let recovered = try #require(ReplayLog(data: bogus))
        #expect(recovered.events.isEmpty)
        bogus[0] = 0
        #expect(ReplayLog(data: bogus) == nil)
    }
}

@Suite struct PresetTests {
    @Test func presetsHaveSocialSizes() {
        #expect(ExportPreset.story.pixelSize == CGSize(width: 1080, height: 1920))
        #expect(ExportPreset.story.matchingAspect == .story916)
        #expect(ExportPreset.feedPortrait.matchingAspect == .portrait45)
        #expect(ExportPreset.feedTall.matchingAspect == .portrait34)
        #expect(ExportPreset.landscape.matchingAspect == .landscape169)
        #expect(Set(ExportPreset.all.map(\.id)).count == ExportPreset.all.count)
        // H.264 needs even dimensions.
        for preset in ExportPreset.all where preset.kind == .video {
            #expect(preset.pixelWidth % 2 == 0 && preset.pixelHeight % 2 == 0)
        }
    }

    @Test func canvasRectFillsOrFitsInsideFrame() {
        #expect(ExportPreset.story.canvasRect(canvasAspect: 9.0 / 16) == CGRect(x: 0, y: 0, width: 1080, height: 1920))
        let fitted = ExportPreset.story.canvasRect(canvasAspect: 1, captionHeight: 200)
        #expect(fitted.width == 1080 && fitted.height == 1080)
        #expect(fitted.maxY <= 1920 - 200)
        let wide = ExportPreset.squareVideo.canvasRect(canvasAspect: 16.0 / 9)
        #expect(wide.width == 1080 && wide.height == 607)
        #expect(CGRect(x: 0, y: 0, width: 1080, height: 1080).contains(wide))
    }

    @Test func closestAspectPicksSensibly() {
        #expect(CanvasAspect.closest(toWidth: 3024, height: 4032) == .portrait34)
        #expect(CanvasAspect.closest(toWidth: 1000, height: 1000) == .square)
        #expect(CanvasAspect.closest(toWidth: 1170, height: 2532) == .story916)
        #expect(CanvasAspect.closest(toWidth: 4032, height: 3024) == .landscape43)
        #expect(CanvasAspect.closest(toWidth: 0, height: 10) == .square)
    }
}

@Suite struct CirclesTextTests {
    @Test func standalonePackageUsesReadableCounts() {
        #expect(CirclesText.points(0) == "0 points")
        #expect(CirclesText.points(1) == "1 point")
        #expect(CirclesText.pictures(1) == "1 picture")
        #expect(CirclesText.pictures(23) == "23 pictures")
        #expect(CirclesText.unopened(1) == "1 picture could not be opened.")
        #expect(CirclesText.unopened(2) == "2 pictures could not be opened.")
        #expect(CirclesText.position(3, 10) == "3 of 10")
    }
}
