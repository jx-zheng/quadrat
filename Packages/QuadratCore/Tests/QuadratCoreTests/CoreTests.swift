import Foundation
import XCTest
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
@testable import QuadratCore

final class ByteFormatTests: XCTestCase {
    func testDecimalUnitsMatchFinderStyle() {
        XCTAssertEqual(ByteFormat.bytes(58_000_000_000), "58.0 GB")
        XCTAssertEqual(ByteFormat.bytes(866_000_000_000), "866 GB")
        XCTAssertEqual(ByteFormat.bytes(995_000_000_000), "995 GB")
        XCTAssertEqual(ByteFormat.bytes(18_200_000_000), "18.2 GB")
        XCTAssertEqual(ByteFormat.bytes(6_500_000_000), "6.5 GB")
        XCTAssertEqual(ByteFormat.bytes(1_000_000_000_000), "1.00 TB")
        XCTAssertEqual(ByteFormat.bytes(4_900_000_000_000), "4.90 TB")
        XCTAssertEqual(ByteFormat.bytes(8_000_000_000_000), "8.00 TB")
        XCTAssertEqual(ByteFormat.bytes(12_500_000_000_000), "12.5 TB")
        XCTAssertEqual(ByteFormat.grouped(1_862_400), "1,862,400")
        XCTAssertEqual(ByteFormat.grouped(0), "0")
        XCTAssertEqual(ByteFormat.percent(58_000_000_000, of: 1_000_000_000_000), "5.8%")
        XCTAssertEqual(ByteFormat.percent(870, of: 1000), "87.0%")
        XCTAssertEqual(ByteFormat.percent(866_000_000_000, of: 995_000_000_000), "87.0%")
    }

    func testVolumeUsedIsCapacityMinusFree() {
        let share = DiskShare(capacity: 995_000_000_000, free: 129_000_000_000, volumeName: "Macintosh HD")
        let used = share.capacity - share.free
        XCTAssertEqual(used, 866_000_000_000)
        XCTAssertEqual(ByteFormat.bytes(used), "866 GB")
        XCTAssertEqual(ByteFormat.percent(used, of: share.capacity), "87.0%")
    }
}

final class NameBlobTests: XCTestCase {
    func testInternsAfterThirdUse() {
        var blob = NameBlob()
        let first = blob.add("node_modules")
        let second = blob.add("node_modules")
        let third = blob.add("node_modules")
        XCTAssertNotEqual(first.offset, second.offset)
        XCTAssertEqual(third.offset, first.offset)
        XCTAssertEqual(blob.string(offset: third.offset, length: third.length), "node_modules")
        let unique = blob.add("only-once-\(UUID().uuidString)")
        XCTAssertEqual(blob.string(offset: unique.offset, length: unique.length).hasPrefix("only-once-"), true)
    }

    func testCompactNamesPreservesLiveNamesAndReclaimsCollapsedBytes() {
        var store = NodeStore()
        let root = store.addRoot(name: "Disk", kind: .developer)
        let keepDir = store.addNode(parent: root, name: "KeptFolder", allocBytes: 0, logicalBytes: 0, kind: .developer, flags: .directory)
        let keepFile = store.addNode(parent: keepDir, name: "Archive.tar", allocBytes: 4 << 20, logicalBytes: 4 << 20, kind: .documents, flags: [])
        let victimDir = store.addNode(parent: root, name: "TinyTree", allocBytes: 0, logicalBytes: 0, kind: .caches, flags: .directory)
        for index in 0..<250 {
            _ = store.addNode(
                parent: victimDir,
                name: String(format: "unique-ephemeral-leaf-name-%04d-%@", index, UUID().uuidString),
                allocBytes: 4096,
                logicalBytes: 4096,
                kind: .caches,
                flags: []
            )
        }
        store.recomputeAll()
        let beforeBytes = store.names.storedBytes
        store.collapseSubtree(victimDir)
        store.compactNames()
        XCTAssertLessThan(store.names.storedBytes, beforeBytes / 4)
        XCTAssertEqual(store.name(of: root), "Disk")
        XCTAssertEqual(store.name(of: keepDir), "KeptFolder")
        XCTAssertEqual(store.name(of: keepFile), "Archive.tar")
        XCTAssertEqual(store.name(of: victimDir), "TinyTree")
    }
}

final class FoldingTests: XCTestCase {
    func testKeepsLargeFilesAndTopThirtyTwo() {
        var files: [Folding.FileChoice] = []
        for index in 0..<40 {
            files.append(.init(key: String(format: "s%02d", index), bytes: 100))
        }
        files.append(.init(key: "big", bytes: 2 << 20))
        let result = Folding.partition(files)
        XCTAssertTrue(result.keep.contains("big"))
        XCTAssertEqual(result.keep.count, 32)
        XCTAssertEqual(result.fold.count, 9)
    }

    func testKeepsEveryFileAtLeastOneMebibyte() {
        let files = (0..<40).map { Folding.FileChoice(key: "f\($0)", bytes: 2 << 20) }
        let result = Folding.partition(files)
        XCTAssertEqual(result.keep.count, 40)
        XCTAssertTrue(result.fold.isEmpty)
    }

    func testKeepsAllWhenFewerThanThirtyTwo() {
        let files = (0..<10).map { Folding.FileChoice(key: "f\($0)", bytes: 10) }
        let result = Folding.partition(files)
        XCTAssertEqual(result.keep.count, 10)
        XCTAssertTrue(result.fold.isEmpty)
    }

    func testTieBreakIsStableByKey() {
        let files = [
            Folding.FileChoice(key: "b", bytes: 10),
            Folding.FileChoice(key: "a", bytes: 10),
            Folding.FileChoice(key: "c", bytes: 10)
        ]
        let first = Folding.partition(files).keep
        let second = Folding.partition(files.reversed()).keep
        XCTAssertEqual(first, second)
    }
}

final class AggregationTests: XCTestCase {
    func testBottomUpTotalsAndTrashSubtract() {
        var store = NodeStore()
        let root = store.addRoot(name: "disk")
        let docs = store.addNode(parent: root, name: "Docs", allocBytes: 0, logicalBytes: 0, kind: .documents, flags: .directory)
        _ = store.addNode(parent: docs, name: "a.pdf", allocBytes: 8192, logicalBytes: 8192, kind: .documents, flags: [])
        _ = store.addNode(parent: docs, name: "b.pdf", allocBytes: 4096, logicalBytes: 4096, kind: .documents, flags: [])
        let pictures = store.addNode(parent: root, name: "Pictures", allocBytes: 0, logicalBytes: 0, kind: .photos, flags: .directory)
        let photo = store.addNode(parent: pictures, name: "c.jpg", allocBytes: 16384, logicalBytes: 16384, kind: .photos, flags: [])
        store.recomputeAll()
        XCTAssertEqual(store.bytes(docs, .allocated), 12288)
        XCTAssertEqual(store.bytes(root, .allocated), 28672)
        XCTAssertEqual(store.itemCount[Int(docs)], 2)
        XCTAssertEqual(store.itemCount[Int(root)], 3)
        store.removeAndSubtract(photo)
        XCTAssertEqual(store.bytes(root, .allocated), 12288)
        XCTAssertEqual(store.bytes(pictures, .allocated), 0)
        XCTAssertFalse(store.children(of: pictures).contains(photo))
    }

    func testLowerBoundBubblesFromInaccessibleChild() {
        var store = NodeStore()
        let root = store.addRoot(name: "disk")
        let blocked = store.addNode(
            parent: root,
            name: "Mail",
            allocBytes: 0,
            logicalBytes: 0,
            kind: .other,
            flags: [.directory, .inaccessible, .lowerBound]
        )
        _ = blocked
        store.recomputeAll()
        XCTAssertTrue(store.flags(root).contains(.lowerBound))
    }

    func testHardLinkCountsOnce() {
        let rootPath = "/volumes/test"
        let listing = MapListing(map: [
            rootPath: .entries([
                ListedEntry(name: "a.bin", allocBytes: 8192, logicalBytes: 8192, linkCount: 2, device: 4, fileID: 99),
                ListedEntry(name: "b.bin", allocBytes: 8192, logicalBytes: 8192, linkCount: 2, device: 4, fileID: 99),
                ListedEntry(name: "c.bin", allocBytes: 4096, logicalBytes: 4096, linkCount: 1, device: 4, fileID: 100)
            ])
        ])
        let engine = ScanEngine(workerCount: 1)
        let store = engine.scan(rootPath: rootPath, displayName: "Test", lister: listing, rootDevice: 4)
        XCTAssertEqual(store.bytes(store.rootID, .allocated), 12288)
        let names = Set(store.children(of: store.rootID).map { store.name(of: $0) })
        XCTAssertEqual(names, ["a.bin", "b.bin", "c.bin"])
        let duplicate = store.children(of: store.rootID).first { store.flags($0).contains(.hardLinkDuplicate) }
        XCTAssertNotNil(duplicate)
        XCTAssertEqual(store.bytes(duplicate!, .allocated), 0)
    }

    func testInaccessibleDirectoryIncrementsCount() {
        let rootPath = "/volumes/test"
        let listing = MapListing(map: [
            rootPath: .entries([
                ListedEntry(name: "Secret", isDirectory: true)
            ]),
            rootPath + "/Secret": .inaccessible
        ])
        let engine = ScanEngine(workerCount: 1)
        let store = engine.scan(rootPath: rootPath, displayName: "Test", lister: listing, rootDevice: 1)
        let stats = engine.statistics()
        XCTAssertGreaterThanOrEqual(stats.inaccessible, 1)
        XCTAssertTrue(store.flags(store.rootID).contains(.lowerBound))
    }

    func testParallelScanMatchesSerialTotals() {
        let root = "/synth"
        let listing = SyntheticListing(rootPath: root, directories: 30, filesPerDirectory: 80)
        let serial = ScanEngine(workerCount: 1)
        let serialStore = serial.scan(rootPath: root, displayName: "S", lister: listing, rootDevice: 1)
        let parallel = ScanEngine(workerCount: 4)
        let parallelStore = parallel.scan(rootPath: root, displayName: "S", lister: listing, rootDevice: 1)
        XCTAssertEqual(serial.statistics().items, parallel.statistics().items)
        XCTAssertEqual(serialStore.bytes(serialStore.rootID, .allocated), parallelStore.bytes(parallelStore.rootID, .allocated))
        XCTAssertEqual(serialStore.nodeCount, parallelStore.nodeCount)
        XCTAssertEqual(serialStore.itemCount[Int(serialStore.rootID)], parallelStore.itemCount[Int(parallelStore.rootID)])
    }
}

final class SquarifyTests: XCTestCase {
    func testAreaProportionalNoOverlapDeterministic() {
        let items = [
            Squarify.Item(id: 1, weight: 6),
            Squarify.Item(id: 2, weight: 6),
            Squarify.Item(id: 3, weight: 4),
            Squarify.Item(id: 4, weight: 3),
            Squarify.Item(id: 5, weight: 2),
            Squarify.Item(id: 6, weight: 2),
            Squarify.Item(id: 7, weight: 1)
        ]
        let width = 100.0
        let height = 60.0
        let first = Squarify.layout(items: items, x: 0, y: 0, width: width, height: height, gap: 0)
        let second = Squarify.layout(items: items.shuffled(), x: 0, y: 0, width: width, height: height, gap: 0)
        XCTAssertEqual(first, second, "layout depends on weight and id, not input order")

        let canvas = width * height
        let totalWeight = items.reduce(0.0) { $0 + $1.weight }
        var covered = 0.0
        for box in first {
            covered += box.area
            let weight = items.first { $0.id == box.id }!.weight
            let error = abs(box.area / canvas - weight / totalWeight)
            XCTAssertLessThanOrEqual(error, 0.005, "id \(box.id) area error \(error)")
        }
        XCTAssertEqual(covered, canvas, accuracy: 0.01)
        assertNoOverlap(first)

        let aspects = first.map { max($0.width, $0.height) / max(1e-9, min($0.width, $0.height)) }
        XCTAssertLessThan(aspects.max() ?? 0, 50, "worst aspect stayed bounded for this set")
    }

    func testEqualWeightsKeepIdOrder() {
        let items = [
            Squarify.Item(id: 3, weight: 5),
            Squarify.Item(id: 1, weight: 5),
            Squarify.Item(id: 2, weight: 5)
        ]
        let boxes = Squarify.layout(items: items, x: 0, y: 0, width: 90, height: 30, gap: 0)
        XCTAssertEqual(boxes.map(\.id), [1, 2, 3])
        assertNoOverlap(boxes)
    }

    func testGapSeparatesNeighbours() {
        let boxes = Squarify.layout(
            items: [Squarify.Item(id: 1, weight: 1), Squarify.Item(id: 2, weight: 1)],
            x: 0, y: 0, width: 100, height: 40, gap: 2
        )
        XCTAssertEqual(boxes.count, 2)
        let ordered = boxes.sorted { $0.x < $1.x }
        let gap = ordered[1].x - (ordered[0].x + ordered[0].width)
        XCTAssertEqual(gap, 2, accuracy: 0.05)
        assertNoOverlap(boxes)
    }

    func testGapDoesNotOverlap() {
        let items = (1...12).map { Squarify.Item(id: UInt32($0), weight: Double($0)) }
        let boxes = Squarify.layout(items: items, x: 0, y: 0, width: 200, height: 120, gap: 2)
        assertNoOverlap(boxes)
    }

    private func assertNoOverlap(_ boxes: [LayoutBox], file: StaticString = #filePath, line: UInt = #line) {
        for i in boxes.indices {
            for j in boxes.indices where j > i {
                let a = boxes[i]
                let b = boxes[j]
                let overlapW = min(a.x + a.width, b.x + b.width) - max(a.x, b.x)
                let overlapH = min(a.y + a.height, b.y + b.height) - max(a.y, b.y)
                let area = max(0, overlapW) * max(0, overlapH)
                XCTAssertLessThan(area, 0.01, "overlap \(a.id) \(b.id)", file: file, line: line)
            }
        }
    }
}

final class TileRuleTests: XCTestCase {
    func testTinySiblingsFoldAndNoSliversRemain() {
        var items = [Squarify.Item(id: 1, weight: 10_000)]
        items += (2...40).map { Squarify.Item(id: UInt32($0), weight: 1) }
        let prepared = TileFold.prepare(items, width: 240, height: 160, minimumExtent: 4, parent: 7)
        XCTAssertFalse(prepared.contains { $0.id == 2 })
        XCTAssertTrue(prepared.contains { TileFold.isRemainder($0.id) })
        let laid = Squarify.layout(items: prepared, x: 0, y: 0, width: 240, height: 160, gap: 2)
        let boxes = TileFold.absorbSlivers(laid, minimumExtent: 4)
        for box in boxes {
            XCTAssertGreaterThanOrEqual(box.width, 4, "id \(box.id) width \(box.width)")
            XCTAssertGreaterThanOrEqual(box.height, 4, "id \(box.id) height \(box.height)")
        }
    }

    func testSliverIsAbsorbedByTheTileItTouches() {
        let boxes = [
            LayoutBox(id: 1, x: 0, y: 0, width: 80, height: 40),
            LayoutBox(id: 2, x: 0, y: 40, width: 80, height: 2)
        ]
        let absorbed = TileFold.absorbSlivers(boxes, minimumExtent: 4)
        XCTAssertEqual(absorbed.count, 1)
        XCTAssertEqual(absorbed[0].height, 42, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(absorbed[0].width, 4)
        XCTAssertGreaterThanOrEqual(absorbed[0].height, 4)
    }

    func testLabelSitsInsideTheTileAndHidesWhenCramped() {
        let frame = LabelPlacement.frame(tileX: 10, tileY: 20, tileWidth: 90, tileHeight: 48, header: 0)
        XCTAssertTrue(frame.visible)
        XCTAssertGreaterThanOrEqual(frame.x, 10)
        XCTAssertGreaterThanOrEqual(frame.y, 20)
        XCTAssertLessThanOrEqual(frame.x + frame.width, 100)
        XCTAssertLessThanOrEqual(frame.y + frame.height, 68)
        let hidden = LabelPlacement.frame(tileX: 0, tileY: 0, tileWidth: 20, tileHeight: 10, header: 0)
        XCTAssertFalse(hidden.visible)
        let header = LabelPlacement.frame(tileX: 0, tileY: 0, tileWidth: 120, tileHeight: 80, header: 19)
        XCTAssertTrue(header.visible)
        XCTAssertEqual(header.y, 1, accuracy: 0.01)
        XCTAssertLessThanOrEqual(header.height, 19)
    }
}

final class HitTestTests: XCTestCase {
    func testHitsDeepestNodeAndHeader() {
        var store = NodeStore()
        let root = store.addRoot(name: "disk")
        let docs = store.addNode(parent: root, name: "Documents", allocBytes: 0, logicalBytes: 0, kind: .documents, flags: .directory)
        _ = store.addNode(parent: docs, name: "Notes.pdf", allocBytes: 40_000_000_000, logicalBytes: 40_000_000_000, kind: .documents, flags: [])
        _ = store.addNode(parent: root, name: "Movie.mov", allocBytes: 10_000_000_000, logicalBytes: 10_000_000_000, kind: .media, flags: [])
        store.recomputeAll()
        let layout = TreemapLayout.build(store: store, rootID: root, width: 400, height: 300, options: TreemapOptions(gap: 0, maxHeaderDepth: 4))
        guard let docsNode = layout.nodes.first(where: { $0.id == docs && $0.depth == 1 }) else {
            return XCTFail("missing documents tile")
        }
        if docsNode.header > 0 {
            let headerHit = HitTest.hit(layout, x: docsNode.x + 4, y: docsNode.y + 2)
            XCTAssertEqual(headerHit, docs)
        }
        let kids = layout.children(of: layout.nodes.firstIndex(where: { $0.id == docs && $0.depth == 1 }) ?? 0)
        XCTAssertFalse(kids.isEmpty)
        let childIndex = kids[kids.startIndex]
        let child = layout.nodes[childIndex]
        let hit = HitTest.hit(layout, x: child.x + child.width / 2, y: child.y + child.height / 2)
        XCTAssertEqual(hit, child.id)
        XCTAssertEqual(store.name(of: child.id), "Notes.pdf")
        XCTAssertNil(HitTest.hit(layout, x: -5, y: -5))
    }
}

final class LayoutPolicyTests: XCTestCase {
    func testVisibleDepthIsCappedAtTwoAndCanReachThree() {
        let store = branchedStore()
        let shallow = TreemapLayout.build(
            store: store.store, rootID: store.root, width: 800, height: 600,
            options: TreemapOptions(gap: 0, maxVisibleDepth: 2, minTileWidth: 40, minTileHeight: 24)
        )
        XCTAssertFalse(shallow.nodes.contains { $0.depth > 2 })
        XCTAssertTrue(shallow.nodes.contains { $0.id == store.mid && $0.isDepthCapped })
        XCTAssertFalse(shallow.nodes.contains { $0.id == store.deep })
        XCTAssertFalse(shallow.nodes.contains { $0.id == store.deeper })

        let deeper = TreemapLayout.build(
            store: store.store, rootID: store.root, width: 800, height: 600,
            options: TreemapOptions(gap: 0, maxVisibleDepth: 3, minTileWidth: 40, minTileHeight: 24)
        )
        XCTAssertFalse(deeper.nodes.contains { $0.depth > 3 })
        // deep has a single directory child, so the capped tile is that leaf, not another row of headers.
        XCTAssertTrue(deeper.nodes.contains { $0.id == store.deeper && $0.isDepthCapped && $0.headerTitle == "deep / deeper" })
        XCTAssertFalse(deeper.nodes.contains { $0.id == store.deep })
        XCTAssertFalse(deeper.nodes.contains { store.store.name(of: $0.id) == "x" })
        XCTAssertEqual(TreemapOptions(maxVisibleDepth: 9).maxVisibleDepth, 8)
        XCTAssertEqual(TreemapOptions(maxVisibleDepth: 0).maxVisibleDepth, 1)
    }

    func testTilesUnder40By24FoldIntoOneRemainder() {
        var store = NodeStore()
        let root = store.addRoot(name: "disk")
        let folder = store.addNode(parent: root, name: "Photos", allocBytes: 0, logicalBytes: 0, kind: .photos, flags: .directory)
        _ = store.addNode(parent: folder, name: "huge", allocBytes: 80_000_000_000, logicalBytes: 80_000_000_000, kind: .photos, flags: [])
        for index in 0..<40 {
            _ = store.addNode(parent: folder, name: "tiny-\(index)", allocBytes: 4096, logicalBytes: 4096, kind: .photos, flags: [])
        }
        _ = store.addNode(parent: root, name: "other", allocBytes: 20_000_000_000, logicalBytes: 20_000_000_000, kind: .other, flags: [])
        store.recomputeAll()
        let layout = TreemapLayout.build(
            store: store, rootID: root, width: 900, height: 600,
            options: TreemapOptions(gap: 2, maxVisibleDepth: 2, minTileWidth: 40, minTileHeight: 24)
        )
        let names = layout.nodes.filter { $0.depth > 1 }.map(\.label)
        XCTAssertFalse(names.contains { $0.hasPrefix("tiny-") }, "tiny files stay inside the fold")
        let huge = layout.nodes.filter { $0.label == "huge" }
        XCTAssertEqual(huge.count, 1)
        XCTAssertGreaterThan(huge[0].width, 40)
        XCTAssertGreaterThan(huge[0].height, 24)
    }

    func testLabelsRequireTheFullNameAndSize() {
        XCTAssertFalse(LabelFit.fits(name: "Application Support", sizeText: "12.4 GB", tileWidth: 52, tileHeight: 28, header: 0))
        XCTAssertTrue(LabelFit.fits(name: "Mail", sizeText: "4.2 GB", tileWidth: 220, tileHeight: 80, header: 0))
        XCTAssertTrue(LabelFit.fits(name: "Final Cut Library.fcpbundle", sizeText: "61.0 GB", tileWidth: 160, tileHeight: 280, header: 0))
        XCTAssertFalse(LabelFit.fits(name: "Final Cut Library.fcpbundle", sizeText: "61.0 GB", tileWidth: 160, tileHeight: 40, header: 0))
        XCTAssertTrue(LabelFit.fits(name: "Users / you / Library", sizeText: "52.3 GB", tileWidth: 520, tileHeight: 90, header: 19))
        XCTAssertFalse(LabelFit.fits(name: "Users / you / Library", sizeText: "52.3 GB", tileWidth: 80, tileHeight: 40, header: 19))

        var store = NodeStore()
        let root = store.addRoot(name: "disk")
        for index in 0..<6 {
            _ = store.addNode(
                parent: root,
                name: "Application Support \(index)",
                allocBytes: 8_000_000_000,
                logicalBytes: 8_000_000_000,
                kind: .other,
                flags: []
            )
        }
        store.recomputeAll()
        let layout = TreemapLayout.build(
            store: store, rootID: root, width: 180, height: 80,
            options: TreemapOptions(gap: 2, maxVisibleDepth: 2, minTileWidth: 20, minTileHeight: 16)
        )
        for tile in layout.nodes where tile.depth > 0 && tile.showsLabel {
            XCTAssertTrue(LabelFit.fits(
                name: tile.label,
                sizeText: ByteFormat.bytes(tile.sizeBytes),
                tileWidth: tile.width,
                tileHeight: tile.height,
                header: 0
            ))
            XCTAssertFalse(tile.label.contains("…"))
        }
        XCTAssertFalse(layout.nodes.contains { $0.showsLabel && $0.label.contains("Application Support") })
    }

    func testSingleChildChainsCollapseToABreadcrumb() {
        var store = NodeStore()
        let root = store.addRoot(name: "disk")
        let users = store.addNode(parent: root, name: "Users", allocBytes: 0, logicalBytes: 0, kind: .other, flags: .directory)
        let person = store.addNode(parent: users, name: "you", allocBytes: 0, logicalBytes: 0, kind: .other, flags: .directory)
        let library = store.addNode(parent: person, name: "Library", allocBytes: 0, logicalBytes: 0, kind: .other, flags: .directory)
        _ = store.addNode(parent: library, name: "Mail", allocBytes: 30_000_000_000, logicalBytes: 30_000_000_000, kind: .other, flags: [])
        _ = store.addNode(parent: library, name: "Messages", allocBytes: 22_000_000_000, logicalBytes: 22_000_000_000, kind: .caches, flags: [])
        _ = store.addNode(parent: root, name: "Applications", allocBytes: 12_000_000_000, logicalBytes: 12_000_000_000, kind: .apps, flags: [])
        store.recomputeAll()
        let layout = TreemapLayout.build(
            store: store, rootID: root, width: 800, height: 500,
            options: TreemapOptions(gap: 0, maxVisibleDepth: 2, minTileWidth: 40, minTileHeight: 24)
        )
        let chain = layout.nodes.filter { $0.headerTitle == "Users / you / Library" }
        XCTAssertEqual(chain.count, 1)
        XCTAssertEqual(chain[0].id, library)
        XCTAssertEqual(chain[0].depth, 1)
        XCTAssertFalse(layout.nodes.contains { $0.id == users })
        XCTAssertFalse(layout.nodes.contains { $0.id == person })
        let children = layout.children(of: layout.nodes.firstIndex(where: { $0.id == library }) ?? 0)
        XCTAssertEqual(children.count, 2)
    }

    func testTileAreaMatchesBytesIncludingFolds() {
        var store = NodeStore()
        let root = store.addRoot(name: "disk")
        _ = store.addNode(parent: root, name: "Users", allocBytes: 50_000_000_000, logicalBytes: 50_000_000_000, kind: .other, flags: [])
        _ = store.addNode(parent: root, name: "Applications", allocBytes: 30_000_000_000, logicalBytes: 30_000_000_000, kind: .apps, flags: [])
        for index in 0..<40 {
            _ = store.addNode(parent: root, name: "tiny-\(index)", allocBytes: 20_000_000, logicalBytes: 20_000_000, kind: .other, flags: [])
        }
        store.recomputeAll()
        let layout = TreemapLayout.build(
            store: store, rootID: root, width: 1000, height: 600,
            options: TreemapOptions(gap: 0, maxVisibleDepth: 1, minTileWidth: 40, minTileHeight: 24, maxTiles: 60)
        )
        let rootArea = 1000.0 * 600.0
        let rootBytes = Double(layout.nodes[layout.root].sizeBytes)
        XCTAssertGreaterThan(rootBytes, 0)
        let tiles = layout.nodes.filter { $0.depth > 0 }
        XCTAssertLessThanOrEqual(tiles.count, 60)
        XCTAssertFalse(tiles.contains { $0.label.hasPrefix("tiny-") })
        if let remainder = tiles.first(where: \.isRemainder) {
            XCTAssertGreaterThanOrEqual(remainder.foldedCount, 40)
        }
        for tile in tiles {
            let areaFraction = (tile.width * tile.height) / rootArea
            let byteFraction = Double(tile.sizeBytes) / rootBytes
            XCTAssertEqual(areaFraction, byteFraction, accuracy: 0.01, "\(tile.label) area \(areaFraction) bytes \(byteFraction)")
            XCTAssertFalse(tile.label.isEmpty, "unnamed tile")
        }
    }

    func testMessyViewShowsAtMostSixtyNamedTiles() {
        var store = NodeStore()
        let root = store.addRoot(name: "home")
        let users = store.addNode(parent: root, name: "Users", allocBytes: 0, logicalBytes: 0, kind: .other, flags: .directory)
        let person = store.addNode(parent: users, name: "person", allocBytes: 0, logicalBytes: 0, kind: .other, flags: .directory)
        let library = store.addNode(parent: person, name: "Library", allocBytes: 0, logicalBytes: 0, kind: .other, flags: .directory)
        for index in 0..<180 {
            let bytes = UInt64(index + 1) * 8_000_000
            _ = store.addNode(parent: library, name: "item-\(index)", allocBytes: bytes, logicalBytes: bytes, kind: .other, flags: [])
        }
        _ = store.addNode(parent: root, name: "Applications", allocBytes: 4_000_000_000, logicalBytes: 4_000_000_000, kind: .apps, flags: [])
        store.recomputeAll()
        let layout = TreemapLayout.build(
            store: store, rootID: root, width: 1200, height: 800,
            options: .browsing(metric: .allocated, zoomed: false)
        )
        let tiles = layout.nodes.filter { $0.depth > 0 }
        XCTAssertLessThanOrEqual(tiles.count, 60, "visible \(tiles.count)")
        XCTAssertFalse(tiles.isEmpty)
        for tile in tiles {
            XCTAssertFalse(tile.label.isEmpty, "unnamed tile id \(tile.id)")
            XCTAssertFalse(tile.label.contains("…"))
        }
        XCTAssertTrue(tiles.contains { $0.headerTitle.contains("Users / person / Library") || $0.label.contains("Users / person / Library") })
        XCTAssertTrue(tiles.contains { $0.childCount > 0 }, "a large folder keeps its children")
        XCTAssertFalse(tiles.contains { $0.header > 0 }, "browsing layout has no folder header strips")
    }

    func testSpatialIndexMatchesTheSmallestContainingTile() {
        var store = NodeStore()
        let root = store.addRoot(name: "disk")
        let docs = store.addNode(parent: root, name: "Documents", allocBytes: 0, logicalBytes: 0, kind: .documents, flags: .directory)
        let notes = store.addNode(parent: docs, name: "Notes.pdf", allocBytes: 40_000_000_000, logicalBytes: 40_000_000_000, kind: .documents, flags: [])
        let movie = store.addNode(parent: root, name: "Movie.mov", allocBytes: 10_000_000_000, logicalBytes: 10_000_000_000, kind: .media, flags: [])
        store.recomputeAll()
        let layout = TreemapLayout.build(
            store: store, rootID: root, width: 400, height: 300,
            options: TreemapOptions(gap: 0, maxHeaderDepth: 4, maxVisibleDepth: 2)
        )
        XCTAssertGreaterThan(layout.index.columns, 0)
        for gy in 0..<24 {
            for gx in 0..<32 {
                let x = (Double(gx) + 0.5) / 32 * 400
                let y = (Double(gy) + 0.5) / 24 * 300
                XCTAssertEqual(HitTest.hit(layout, x: x, y: y), brute(layout, x, y), "at \(x), \(y)")
            }
        }
        if let notesNode = layout.nodes.first(where: { $0.id == notes }) {
            let hit = HitTest.hit(layout, x: notesNode.x + notesNode.width / 2, y: notesNode.y + notesNode.height / 2)
            XCTAssertEqual(hit, notes)
        } else {
            XCTFail("notes tile missing")
        }
        XCTAssertNotNil(layout.nodes.first { $0.id == movie })
        XCTAssertNil(HitTest.hit(layout, x: -4, y: 10))
        XCTAssertNil(HitTest.hit(layout, x: 10, y: 400))
    }

    private func brute(_ layout: TreemapLayout, _ x: Double, _ y: Double) -> UInt32? {
        guard layout.nodes.indices.contains(layout.root), layout.nodes[layout.root].contains(x, y) else { return nil }
        var best = layout.root
        var bestArea = layout.nodes[layout.root].width * layout.nodes[layout.root].height
        for index in layout.nodes.indices where index != layout.root {
            let node = layout.nodes[index]
            guard node.contains(x, y) else { continue }
            let area = node.width * node.height
            if area < bestArea || (area == bestArea && node.depth > layout.nodes[best].depth) {
                bestArea = area
                best = index
            }
        }
        return layout.nodes[best].id
    }

    private struct Branched {
        var store: NodeStore
        var root: UInt32
        var mid: UInt32
        var deep: UInt32
        var deeper: UInt32
    }

    private func branchedStore() -> Branched {
        var store = NodeStore()
        let root = store.addRoot(name: "disk")
        let top = store.addNode(parent: root, name: "top", allocBytes: 0, logicalBytes: 0, kind: .other, flags: .directory)
        let mid = store.addNode(parent: top, name: "mid", allocBytes: 0, logicalBytes: 0, kind: .other, flags: .directory)
        let deep = store.addNode(parent: mid, name: "deep", allocBytes: 0, logicalBytes: 0, kind: .other, flags: .directory)
        let deeper = store.addNode(parent: deep, name: "deeper", allocBytes: 0, logicalBytes: 0, kind: .other, flags: .directory)
        _ = store.addNode(parent: deeper, name: "x", allocBytes: 30_000_000_000, logicalBytes: 30_000_000_000, kind: .other, flags: [])
        _ = store.addNode(parent: top, name: "sibling", allocBytes: 20_000_000_000, logicalBytes: 20_000_000_000, kind: .other, flags: [])
        _ = store.addNode(parent: mid, name: "side", allocBytes: 12_000_000_000, logicalBytes: 12_000_000_000, kind: .other, flags: [])
        _ = store.addNode(parent: root, name: "other", allocBytes: 8_000_000_000, logicalBytes: 8_000_000_000, kind: .other, flags: [])
        store.recomputeAll()
        return Branched(store: store, root: root, mid: mid, deep: deep, deeper: deeper)
    }
}

final class POSIXScanTests: XCTestCase {
    func testDoesNotFollowSymlinksAndSumsFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("quadrat-posix-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("notes.txt")
        try Data(repeating: 7, count: 5000).write(to: file)
        let sub = root.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 100).write(to: sub.appendingPathComponent("a.txt"))
        let link = root.appendingPathComponent("jump")
        symlink(sub.path, link.path)
        let engine = ScanEngine(workerCount: 2)
        let store = engine.scan(
            rootPath: root.path,
            displayName: "tmp",
            lister: POSIXListing(),
            rootDevice: PathDevice.device(of: root.path)
        )
        let names = Set(store.children(of: store.rootID).map { store.name(of: $0) })
        XCTAssertTrue(names.contains("notes.txt"))
        XCTAssertTrue(names.contains("nested"))
        XCTAssertTrue(names.contains("jump"))
        let linkNode = store.children(of: store.rootID).first { store.name(of: $0) == "jump" }
        XCTAssertTrue(store.flags(linkNode!).contains(.symlink))
        XCTAssertTrue(store.children(of: linkNode!).isEmpty, "symlinks are not walked")
        XCTAssertGreaterThan(store.bytes(store.rootID, .logical), 0)
        XCTAssertEqual(engine.statistics().inaccessible, 0)
    }
}

final class ReadableTileTests: XCTestCase {
    func testMessyFixtureTilesAllHaveFittingLabels() {
        let store = wideFolder(named: "Library", count: 180)
        assertEveryTileIsLabelled(store)
    }

    func testVolumeFixtureTilesAllHaveFittingLabels() {
        var store = NodeStore()
        let root = store.addRoot(name: "Macintosh HD")
        let system = store.addNode(parent: root, name: "System", allocBytes: 0, logicalBytes: 0, kind: .system, flags: .directory)
        let library = store.addNode(parent: system, name: "Library", allocBytes: 0, logicalBytes: 0, kind: .system, flags: .directory)
        for name in ["Extensions", "Frameworks", "AssetsV2", "Caches"] {
            _ = store.addNode(parent: library, name: name, allocBytes: 8_000_000_000, logicalBytes: 8_000_000_000, kind: .system, flags: .directory)
        }
        let users = store.addNode(parent: root, name: "Users", allocBytes: 0, logicalBytes: 0, kind: .other, flags: .directory)
        let you = store.addNode(parent: users, name: "you", allocBytes: 0, logicalBytes: 0, kind: .other, flags: .directory)
        for name in ["Documents", "Pictures", "Library", "Downloads"] {
            _ = store.addNode(parent: you, name: name, allocBytes: 12_000_000_000, logicalBytes: 12_000_000_000, kind: .documents, flags: [])
        }
        _ = store.addNode(parent: root, name: "Applications", allocBytes: 20_000_000_000, logicalBytes: 20_000_000_000, kind: .apps, flags: .directory)
        store.recomputeAll()
        assertEveryTileIsLabelled(store)
    }

    func testChildrenFillTheParentAndLargeNamesStay() {
        var store = NodeStore()
        let root = store.addRoot(name: "Macintosh HD")
        let users = store.addNode(parent: root, name: "Users", allocBytes: 0, logicalBytes: 0, kind: .developer, flags: .directory)
        let you = store.addNode(parent: users, name: "you", allocBytes: 0, logicalBytes: 0, kind: .developer, flags: .directory)
        let library = store.addNode(parent: you, name: "Library", allocBytes: 0, logicalBytes: 0, kind: .developer, flags: .directory)
        _ = store.addNode(parent: library, name: "Developer", allocBytes: 40_000_000_000, logicalBytes: 40_000_000_000, kind: .developer, flags: .directory)
        let pictures = store.addNode(parent: you, name: "Pictures", allocBytes: 0, logicalBytes: 0, kind: .photos, flags: .directory)
        _ = store.addNode(parent: pictures, name: "originals", allocBytes: 30_000_000_000, logicalBytes: 30_000_000_000, kind: .photos, flags: [])
        _ = store.addNode(parent: pictures, name: "exports", allocBytes: 4_000_000_000, logicalBytes: 4_000_000_000, kind: .photos, flags: [])
        let movies = store.addNode(parent: you, name: "Movies", allocBytes: 0, logicalBytes: 0, kind: .media, flags: .directory)
        _ = store.addNode(parent: movies, name: "Final Cut Library.fcpbundle", allocBytes: 20_000_000_000, logicalBytes: 20_000_000_000, kind: .media, flags: [])
        _ = store.addNode(parent: you, name: "Backup", allocBytes: 12_000_000_000, logicalBytes: 12_000_000_000, kind: .backups, flags: [])
        for index in 0..<24 {
            _ = store.addNode(parent: you, name: "note-\(index).txt", allocBytes: 200_000_000, logicalBytes: 200_000_000, kind: .documents, flags: [])
        }
        let apps = store.addNode(parent: root, name: "Applications", allocBytes: 0, logicalBytes: 0, kind: .apps, flags: .directory)
        for name in ["Xcode.app", "Safari.app", "Slack.app", "Zoom.app", "Music.app", "Pages.app", "Keynote.app", "Numbers.app"] {
            _ = store.addNode(parent: apps, name: name, allocBytes: 4_000_000_000, logicalBytes: 4_000_000_000, kind: .apps, flags: [])
        }
        store.recomputeAll()
        XCTAssertEqual(KindClassifier.classify(name: "Applications", parent: .other, isDirectory: true), .apps)

        let layout = TreemapLayout.build(
            store: store, rootID: root, width: 1200, height: 800,
            options: .browsing(metric: .allocated, zoomed: false)
        )
        assertChildrenCoverParents(layout)
        let tiles = layout.nodes.filter { $0.depth > 0 }
        XCTAssertTrue(tiles.contains { $0.label == "originals" }, "Pictures shows its children")
        XCTAssertTrue(tiles.contains { $0.label == "Final Cut Library.fcpbundle" }, "Movies shows its children")
        XCTAssertTrue(tiles.contains { $0.label.contains("files") }, "loose files are a named tile")
        let appNames = Set(tiles.map(\.label))
        XCTAssertTrue(appNames.contains("Xcode.app"))
        XCTAssertFalse(appNames.contains("8 smaller items"))
        for index in layout.nodes.indices {
            let node = layout.nodes[index]
            guard node.childCount > 0 else { continue }
            let kids = layout.children(of: index).map { layout.nodes[$0] }
            guard let fold = kids.first(where: \.isRemainder) else { continue }
            let content = node.width * (node.header > 0 ? node.height - node.header : node.height)
            XCTAssertLessThan(fold.width * fold.height, content * 0.5, "fold is a minority inside \(node.label)")
            let foldedShare = Double(fold.sizeBytes) / Double(node.sizeBytes)
            let areaShare = (fold.width * fold.height) / content
            XCTAssertEqual(areaShare, foldedShare, accuracy: 0.05, "fold area follows only the folded bytes")
        }
        XCTAssertLessThanOrEqual(LayoutAudit.check(store: store, width: 1200, height: 800).unlabeled, 1)
    }

    private func assertChildrenCoverParents(_ layout: TreemapLayout, file: StaticString = #filePath, line: UInt = #line) {
        for index in layout.nodes.indices {
            let node = layout.nodes[index]
            guard node.childCount > 0 else { continue }
            let body = node.header > 0 ? max(0, node.height - node.header) : node.height
            let content = node.width * body
            guard content > 1 else { continue }
            var covered = 0.0
            for child in layout.children(of: index) {
                let tile = layout.nodes[child]
                covered += max(0, tile.width) * max(0, tile.height)
            }
            XCTAssertGreaterThanOrEqual(
                covered / content, 0.95,
                "\(node.label) children cover \(covered / content)",
                file: file, line: line
            )
        }
    }

    func testSingleChildChainIsOneHeaderAndAppsDoNotOpen() {
        var store = NodeStore()
        let root = store.addRoot(name: "Macintosh HD")
        let users = store.addNode(parent: root, name: "Users", allocBytes: 0, logicalBytes: 0, kind: .developer, flags: .directory)
        let you = store.addNode(parent: users, name: "you", allocBytes: 0, logicalBytes: 0, kind: .developer, flags: .directory)
        _ = store.addNode(parent: you, name: "Documents", allocBytes: 20_000_000_000, logicalBytes: 20_000_000_000, kind: .documents, flags: [])
        let pictures = store.addNode(parent: you, name: "Pictures", allocBytes: 0, logicalBytes: 0, kind: .photos, flags: .directory)
        _ = store.addNode(parent: pictures, name: "originals", allocBytes: 30_000_000_000, logicalBytes: 30_000_000_000, kind: .photos, flags: [])
        let apps = store.addNode(parent: root, name: "Applications", allocBytes: 0, logicalBytes: 0, kind: .apps, flags: .directory)
        let xcode = store.addNode(parent: apps, name: "Xcode.app", allocBytes: 0, logicalBytes: 0, kind: .apps, flags: .directory)
        let contents = store.addNode(parent: xcode, name: "Contents", allocBytes: 0, logicalBytes: 0, kind: .apps, flags: .directory)
        _ = store.addNode(parent: contents, name: "Xcode", allocBytes: 12_000_000_000, logicalBytes: 12_000_000_000, kind: .apps, flags: [])
        store.recomputeAll()
        let layout = TreemapLayout.build(
            store: store, rootID: root, width: 1200, height: 800,
            options: .browsing(metric: .allocated, zoomed: false)
        )
        let labels = layout.nodes.filter { $0.depth > 0 && $0.width > 1 && $0.height > 1 }.map(\.label)
        XCTAssertTrue(labels.contains { $0 == "Users / you" || $0.hasPrefix("Users / you") }, "labels \(labels)")
        XCTAssertFalse(labels.contains("Users"))
        XCTAssertFalse(labels.contains("you"))
        XCTAssertTrue(labels.contains("Xcode.app"), "labels \(labels)")
        XCTAssertFalse(labels.contains("Contents"))
        XCTAssertFalse(labels.contains("MacOS"))
        let xcodeTile = layout.nodes.first { $0.label == "Xcode.app" && $0.width > 1 }
        XCTAssertEqual(xcodeTile?.childCount, 0)
        for node in layout.nodes where node.depth > 0 && node.width > 1 && node.height > 1 {
            XCTAssertGreaterThanOrEqual(node.width + 0.5, layout.options.minTileWidth, node.label)
            XCTAssertGreaterThanOrEqual(node.height + 0.5, layout.options.minTileHeight, node.label)
        }
    }

    func testThinSiblingsFoldInsteadOfUnlabeledStrips() {
        var store = NodeStore()
        let root = store.addRoot(name: "Macintosh HD")
        let apps = store.addNode(parent: root, name: "Applications", allocBytes: 0, logicalBytes: 0, kind: .apps, flags: .directory)
        for index in 0..<24 {
            let name = index == 0 ? "Xcode.app" : "App\(index).app"
            let bytes: UInt64 = index == 0 ? 20_000_000_000 : 800_000_000
            let app = store.addNode(parent: apps, name: name, allocBytes: 0, logicalBytes: 0, kind: .apps, flags: .directory)
            let contents = store.addNode(parent: app, name: "Contents", allocBytes: 0, logicalBytes: 0, kind: .apps, flags: .directory)
            _ = store.addNode(parent: contents, name: "MacOS", allocBytes: bytes, logicalBytes: bytes, kind: .apps, flags: [])
        }
        let users = store.addNode(parent: root, name: "Users", allocBytes: 0, logicalBytes: 0, kind: .developer, flags: .directory)
        let you = store.addNode(parent: users, name: "you", allocBytes: 0, logicalBytes: 0, kind: .developer, flags: .directory)
        let library = store.addNode(parent: you, name: "Library", allocBytes: 0, logicalBytes: 0, kind: .developer, flags: .directory)
        _ = store.addNode(parent: library, name: "Caches", allocBytes: 40_000_000_000, logicalBytes: 40_000_000_000, kind: .developer, flags: [])
        store.recomputeAll()
        assertEveryTileIsLabelled(store)
        let layout = TreemapLayout.build(
            store: store, rootID: root, width: 1440, height: 900,
            options: .browsing(metric: .allocated, zoomed: false)
        )
        let labels = layout.nodes.filter { $0.depth > 0 && $0.width > 1 && $0.height > 1 }.map(\.label)
        XCTAssertTrue(labels.contains { $0 == "Users / you" || $0.hasPrefix("Users / you") }, "labels \(labels)")
        XCTAssertFalse(labels.contains("Contents"))
        XCTAssertEqual(LayoutAudit.check(store: store, width: 1440, height: 900).unlabeled, 0)
    }

    func testBundleLeavesAreNamedAndNotOpened() {
        XCTAssertTrue(BundleLeaf.isLeaf("Xcode.app"))
        XCTAssertTrue(BundleLeaf.isLeaf("Helper.bundle"))
        XCTAssertFalse(BundleLeaf.isLeaf("Final Cut Library.fcpbundle"))
        XCTAssertTrue(BundleLeaf.isLeaf("Temurin.jdk"))
        XCTAssertTrue(BundleLeaf.isLeaf("Swift.framework"))
        XCTAssertTrue(BundleLeaf.isLeaf("QuickLook.plugin"))
        XCTAssertTrue(BundleLeaf.isLeaf("AppleHDA.kext"))
        XCTAssertTrue(BundleLeaf.isLeaf("Archive.xcarchive"))
        XCTAssertFalse(BundleLeaf.isLeaf("Applications"))
        XCTAssertFalse(BundleLeaf.isLeaf("Photos Library.photoslibrary"))
        XCTAssertEqual(ChainCollapse.displayTitle(names: ["Temurin.jdk", "Contents", "Home"]), "Temurin.jdk")

        var store = NodeStore()
        let root = store.addRoot(name: "Macintosh HD")
        let apps = store.addNode(parent: root, name: "Applications", allocBytes: 0, logicalBytes: 0, kind: .apps, flags: .directory)
        for name in ["Xcode.app", "Support.jdk", "Foo.framework", "Bar.bundle", "Quick.plugin", "IO.kext", "Build.xcarchive"] {
            let bundle = store.addNode(parent: apps, name: name, allocBytes: 8_000_000_000, logicalBytes: 8_000_000_000, kind: .apps, flags: .directory)
            let contents = store.addNode(parent: bundle, name: "Contents", allocBytes: 0, logicalBytes: 0, kind: .apps, flags: .directory)
            _ = store.addNode(parent: contents, name: "MacOS", allocBytes: 8_000_000_000, logicalBytes: 8_000_000_000, kind: .apps, flags: [])
        }
        store.recomputeAll()
        let layout = TreemapLayout.build(
            store: store, rootID: root, width: 1400, height: 900,
            options: .browsing(metric: .allocated, zoomed: false)
        )
        let visible = layout.nodes.filter { $0.depth > 0 && $0.width > 1 && $0.height > 1 }
        let labels = visible.map(\.label)
        XCTAssertTrue(labels.contains("Xcode.app"), "labels \(labels)")
        XCTAssertTrue(labels.contains("Support.jdk"), "labels \(labels)")
        XCTAssertTrue(labels.contains("Bar.bundle") || labels.contains { $0.hasSuffix(".bundle") }, "labels \(labels)")
        XCTAssertFalse(labels.contains("Contents"))
        XCTAssertFalse(labels.contains("MacOS"))
        for node in visible where BundleLeaf.isLeaf(node.label) {
            XCTAssertEqual(node.childCount, 0, node.label)
        }
    }

    func testScreenFourNamedTileCountIsBetweenFortyAndSixty() {
        for size in [(1211.0, 781.0), (1200.0, 760.0)] {
            let tiles = MacintoshDemoTree.namedTiles(width: size.0, height: size.1)
            XCTAssertGreaterThanOrEqual(tiles.count, 40, "\(Int(size.0))x\(Int(size.1)) named \(tiles.count)")
            XCTAssertLessThanOrEqual(tiles.count, 60, "\(Int(size.0))x\(Int(size.1)) named \(tiles.count)")
        }
        let tiles = MacintoshDemoTree.namedTiles(width: 1211, height: 781)
        let labels = tiles.map(\.label)
        XCTAssertGreaterThanOrEqual(tiles.count, 40, "named \(tiles.count) labels \(labels)")
        XCTAssertLessThanOrEqual(tiles.count, 60, "named \(tiles.count) labels \(labels)")
        XCTAssertTrue(labels.contains { $0.contains("Final Cut") }, "labels \(labels)")
        XCTAssertTrue(labels.contains("Screen Recordings"), "labels \(labels)")
        XCTAssertFalse(labels.contains { $0.contains("…") || $0.contains("...") }, "truncated \(labels)")
        XCTAssertFalse(labels.contains("Contents"))
        let browsing = TreemapOptions.browsing(metric: .allocated, zoomed: false)
        for tile in tiles {
            XCTAssertGreaterThanOrEqual(tile.width + 0.5, browsing.minTileWidth, tile.label)
            XCTAssertGreaterThanOrEqual(tile.height + 0.5, browsing.minTileHeight, tile.label)
            XCTAssertFalse(tile.label.isEmpty, tile.label)
        }
        let report = LayoutAudit.check(store: MacintoshDemoTree.build().store, width: 1200, height: 760)
        XCTAssertEqual(report.unlabeled, 0)
    }

    func testFolderShareStaysInsideTheDisk() {
        let share = DiskShare(capacity: 1_000_000_000_000, free: 800_000_000_000, volumeName: "Macintosh HD")
        XCTAssertGreaterThan(share.capacity, 0)
        let percent = share.percent(of: 50_000_000_000)
        XCTAssertGreaterThanOrEqual(percent, 0)
        XCTAssertLessThanOrEqual(percent, 100)
        XCTAssertEqual(percent, 5, accuracy: 0.01)
        XCTAssertEqual(DiskShare.percent(50_000_000_000, of: 0), 0)
    }

    func testBreadcrumbDropsRepeatedFirmlinkSegments() {
        XCTAssertEqual(
            BreadcrumbLine.line(from: ["Macintosh HD", "Macintosh HD / Users / you"]),
            "Macintosh HD / Users / you"
        )
        XCTAssertEqual(
            BreadcrumbLine.line(from: ["Macintosh HD", "System", "System / Library"]),
            "Macintosh HD / System / Library"
        )
        XCTAssertEqual(
            BreadcrumbLine.segments(from: ["/System/Volumes/Data/Users/you"]),
            ["Users", "you"]
        )
    }


    func testLargeHeaderTilesAreNotLeftEmpty() {
        let tree = HomeShapedTree.build(hashDirectories: 400, cacheHashes: 200, devices: 24)
        let layout = TreemapLayout.build(
            store: tree.store, rootID: tree.store.rootID, width: 1440, height: 900,
            options: .browsing(metric: .allocated, zoomed: false)
        )
        let rootArea = layout.nodes[layout.root].width * layout.nodes[layout.root].height
        let cutoff = rootArea * 0.02
        var empty: [String] = []
        for node in layout.nodes where node.depth > 0 && node.width > 1 && node.height > 1 {
            guard node.width * node.height + 0.5 >= cutoff else { continue }
            guard tree.store.isDirectory(node.id) else { continue }
            let hasStoreChild = Int(node.id) < tree.store.firstChild.count && tree.store.firstChild[Int(node.id)] != 0
            guard hasStoreChild else { continue }
            if BundleLeaf.isLeaf(tree.store.name(of: node.id)) { continue }
            var visible = 0
            if node.childCount > 0 {
                let start = node.childStart
                let end = start + node.childCount
                if start >= 0, end <= layout.childIndex.count {
                    for slot in start..<end {
                        let child = layout.childIndex[slot]
                        if layout.nodes.indices.contains(child), layout.nodes[child].width > 1, layout.nodes[child].height > 1 {
                            visible += 1
                        }
                    }
                }
            }
            if visible == 0, node.header >= 1 || !node.showsLabel || node.label.isEmpty {
                empty.append("\(node.label) \(Int(node.width))x\(Int(node.height)) header=\(Int(node.header))")
            }
        }
        XCTAssertTrue(empty.isEmpty, "empty large headers: \(empty)")
        let labels = layout.nodes.filter { $0.depth > 0 && $0.width > 1 && $0.height > 1 && $0.showsLabel }.map(\.label)
        XCTAssertTrue(labels.contains { $0.contains("Library") }, "labels \(labels)")
        XCTAssertTrue(labels.contains { $0.contains("Application Support") || $0.contains("Caches") || $0.contains("Developer") }, "labels \(labels)")
        XCTAssertFalse(labels.contains { OpaqueName.isHashOrUUID($0) }, "hash labels \(labels.filter { OpaqueName.isHashOrUUID($0) })")
    }

    func testJumpTargetsResolveHomeAndDeveloperByExactPath() {
        let tree = HomeShapedTree.build(hashDirectories: 8, cacheHashes: 4, devices: 2)
        let prefix = "/Users/you"
        let home = JumpTargets.resolve(store: tree.store, homePrefix: prefix, key: .home)
        let homeDev = JumpTargets.resolve(store: tree.store, homePrefix: prefix, key: .homeDeveloper)
        let libDev = JumpTargets.resolve(store: tree.store, homePrefix: prefix, key: .libraryDeveloper)
        let downloads = JumpTargets.resolve(store: tree.store, homePrefix: prefix, key: .downloads)
        XCTAssertEqual(home, tree.home)
        XCTAssertEqual(homeDev, tree.homeDeveloper)
        XCTAssertEqual(libDev, tree.libraryDeveloper)
        XCTAssertEqual(downloads, tree.downloads)
        XCTAssertNotEqual(homeDev, libDev)
        XCTAssertGreaterThan(tree.store.bytes(home!, .allocated), 0)
        XCTAssertNotEqual(tree.store.bytes(homeDev!, .allocated), tree.store.bytes(libDev!, .allocated))
        XCTAssertNil(JumpTargets.walk(store: tree.store, components: ["Users", "you", "NoSuchFolder"]))
    }

    func testAFoldDoesNotHideTheLargestNamedItems() {
        let tree = MacintoshDemoTree.build()
        let layout = TreemapLayout.build(
            store: tree.store, rootID: tree.store.rootID, width: 1211, height: 781,
            options: .browsing(metric: .allocated, zoomed: false)
        )
        let labels = layout.nodes.filter { $0.width > 1 && $0.showsLabel }.map(\.label)
        for name in ["Atlas", "Ledger", "Satchel", "iPhone 16 Pro"] {
            XCTAssertTrue(labels.contains { $0.contains(name) }, "\(name) folded away \(labels)")
        }
        for index in layout.nodes.indices {
            let parent = layout.nodes[index]
            let kids = layout.children(of: index).map { layout.nodes[$0] }.filter { $0.width > 1 && $0.height > 1 }
            let named = kids.filter { !$0.isRemainder && !TileFold.isFiles($0.id) && !TileFold.isRemainder($0.id) }
            guard let smallest = named.map(\.sizeBytes).min(), smallest > 0 else { continue }
            for fold in kids where fold.isRemainder || TileFold.isFiles(fold.id) {
                if parent.header == 0, parent.label == "Library" { continue }
                XCTAssertLessThanOrEqual(
                    fold.sizeBytes, smallest,
                    "\(fold.label) \(fold.sizeBytes) outweighs \(smallest) under \(parent.label)"
                )
            }
        }
    }

    func testRunnerVolumeSlabsShowNamedChildren() {
        var store = NodeStore()
        func dir(_ parent: UInt32, _ name: String, _ kind: ContentKind) -> UInt32 {
            store.addNode(parent: parent, name: name, allocBytes: 0, logicalBytes: 0, kind: kind, flags: .directory)
        }
        func file(_ parent: UInt32, _ name: String, _ gb: Double, _ kind: ContentKind) {
            let bytes = UInt64(gb * 1_000_000_000)
            _ = store.addNode(parent: parent, name: name, allocBytes: bytes, logicalBytes: bytes, kind: kind, flags: [])
        }
        let root = store.addRoot(name: "Macintosh HD", kind: .system)
        let system = dir(root, "System", .system)
        let sysLib = dir(system, "Library", .system)
        let assets = dir(sysLib, "AssetsV2", .system)
        let runtimes: [(String, String, Double)] = [
            ("com_apple_MobileAsset_iOSSimulatorRuntime", "iOSSimulatorRuntime_Cryptex.dmg", 48.6),
            ("com_apple_MobileAsset_xrOSSimulatorRuntime", "xrOSSimulatorRuntime_Cryptex.dmg", 43.7),
            ("com_apple_MobileAsset_watchOSSimulatorRuntime", "watchOSSimulatorRuntime_Cryptex.dmg", 15.0),
            ("com_apple_MobileAsset_appleTVOSSimulatorRuntime", "tvOSSimulatorRuntime_Cryptex.dmg", 14.2)
        ]
        for (folder, image, gb) in runtimes {
            let node = dir(assets, folder, .system)
            file(node, image, gb * 0.6, .system)
            file(node, "version.plist", gb * 0.25, .system)
            file(node, "Restore.plist", gb * 0.15, .system)
        }
        let users = dir(root, "Users", .developer)
        let you = dir(users, "you", .developer)
        let library = dir(you, "Library", .developer)
        let developer = dir(library, "Developer", .developer)
        let sim = dir(developer, "CoreSimulator", .developer)
        let devices = dir(sim, "Devices", .developer)
        for index in 0..<12 {
            let uuid = String(format: "%08x-11ee-4f00-9c00-%012x", index, index)
            let device = dir(devices, uuid, .developer)
            file(device, "iPhone \(index)", 1.2, .developer)
        }
        store.recomputeAll()
        let layout = TreemapLayout.build(
            store: store, rootID: root, width: 1440, height: 900,
            options: .browsing(metric: .allocated, zoomed: false)
        )
        assertNoLargeSlab(layout, minimumArea: 8_000)
        let labels = layout.nodes.filter { $0.width > 1 && $0.showsLabel }.map(\.label)
        XCTAssertTrue(labels.contains { $0.contains("Cryptex") }, "runtime children \(labels)")
        XCTAssertTrue(labels.contains { $0.contains("version.plist") }, "runtime children \(labels)")
        XCTAssertFalse(labels.contains { $0 == "com-apple" || $0.hasPrefix("com-apple ") }, "shortened header \(labels)")
        if let watch = layout.nodes.first(where: { $0.width > 1 && store.name(of: $0.id).contains("watchOS") }) {
            let drilled = TreemapLayout.build(
                store: store, rootID: watch.id, width: 1440, height: 900,
                options: .browsing(metric: .allocated, zoomed: true)
            )
            assertNoLargeSlab(drilled, minimumArea: 8_000)
        }
        func node(named name: String, under parent: UInt32) -> UInt32? {
            var found: UInt32?
            store.forEachChild(parent) { child in
                if store.name(of: child) == name { found = child }
            }
            return found
        }
        if let system = node(named: "System", under: root),
           let library = node(named: "Library", under: system),
           let assets = node(named: "AssetsV2", under: library) {
            let drilled = TreemapLayout.build(
                store: store, rootID: assets, width: 1440, height: 900,
                options: .browsing(metric: .allocated, zoomed: true)
            )
            let drillLabels = drilled.nodes.filter { $0.width > 1 && $0.showsLabel }.map(\.label)
            XCTAssertTrue(drillLabels.contains { $0.contains("tvOS") && $0.contains("Cryptex") } || drillLabels.contains { $0.contains("version.plist") }, "tvOS drill \(drillLabels)")
            XCTAssertFalse(drillLabels.contains { $0 == "com-apple" || $0.hasPrefix("com-apple ") }, "drill header \(drillLabels)")
        }
    }

    func testSimulatorCacheNamesItsLargestChildren() {
        var store = NodeStore()
        func dir(_ parent: UInt32, _ name: String) -> UInt32 {
            store.addNode(parent: parent, name: name, allocBytes: 0, logicalBytes: 0, kind: .developer, flags: .directory)
        }
        func file(_ parent: UInt32, _ name: String, _ gb: Double) {
            let bytes = UInt64(gb * 1_000_000_000)
            _ = store.addNode(parent: parent, name: name, allocBytes: bytes, logicalBytes: bytes, kind: .developer, flags: [])
        }
        let root = store.addRoot(name: "Macintosh HD", kind: .system)
        let sim = dir(root, "CoreSimulator")
        let caches = dir(sim, "Caches")
        let runtime = dir(caches, "A1B2C3D4-1111-4222-8333-0000000000AA")
        let build = dir(runtime, "24H232")
        for index in 0..<20 {
            let child = dir(build, "SymbolCache\(index)")
            file(child, "data", index == 0 ? 20 : 1.8)
        }
        store.recomputeAll()
        store.setItemCount(build, 5_000)
        let layout = TreemapLayout.build(
            store: store, rootID: build, width: 800, height: 600,
            options: .browsing(metric: .allocated, zoomed: true)
        )
        let labels = layout.nodes.filter { $0.width > 1 && $0.showsLabel }.map(\.label)
        XCTAssertTrue(labels.contains { $0.contains("SymbolCache0") }, "labels \(labels)")
        XCTAssertFalse(labels.contains { $0.contains("20 smaller items") }, "labels \(labels)")
    }

    private func assertNoLargeSlab(_ layout: TreemapLayout, minimumArea: Double, file: StaticString = #filePath, line: UInt = #line) {
        for index in layout.nodes.indices {
            let node = layout.nodes[index]
            guard node.depth > 0, node.width > 1, node.height > 1 else { continue }
            guard node.width * node.height >= minimumArea else { continue }
            let kids = layout.children(of: index).map { layout.nodes[$0] }.filter { $0.width > 1 && $0.height > 1 }
            let directory = node.isDepthCapped || node.header > 0 || !kids.isEmpty
            guard directory else { continue }
            let bodyTop = node.y + node.header
            let labelled = kids.contains { child in
                child.showsLabel && !child.label.isEmpty
                    && child.y + 0.5 >= bodyTop
                    && (node.header == 0 || child.width * child.height <= node.width * node.height * 0.98)
            }
            XCTAssertTrue(labelled, "empty slab \(node.label) \(Int(node.width))x\(Int(node.height))", file: file, line: line)
        }
    }

    func testChildrenAndFoldsFitInsideTheParent() {
        let trees = [
            MacintoshDemoTree.build().store,
            HomeShapedTree.build(hashDirectories: 40, cacheHashes: 20, devices: 8).store
        ]
        for store in trees {
            let layout = TreemapLayout.build(
                store: store, rootID: store.rootID, width: 1211, height: 781,
                options: .browsing(metric: .allocated, zoomed: false)
            )
            assertBytesFit(layout)
        }
        var store = NodeStore()
        let root = store.addRoot(name: "Macintosh HD", kind: .system)
        let runtime = store.addNode(
            parent: root, name: "CoreSimulator", allocBytes: 0, logicalBytes: 0,
            kind: .developer, flags: .directory
        )
        for index in 0..<6 {
            let hash = String(format: "%08x%08x%08x", index, 0xab, index)
            let folder = store.addNode(
                parent: runtime, name: hash, allocBytes: 0, logicalBytes: 0,
                kind: .developer, flags: .directory
            )
            _ = store.addNode(
                parent: folder, name: "iOS_18.\(index)_Simulator.dmg",
                allocBytes: 8_000_000_000, logicalBytes: 16_000_000_000,
                kind: .developer, flags: []
            )
        }
        store.recomputeAll()
        // The parent total is then frozen below the children, the way a stale rollup
        // or a clone's shared blocks can leave it.
        store.setAllocatedBytes(runtime, 20_000_000_000)
        let layout = TreemapLayout.build(
            store: store, rootID: root, width: 1200, height: 800,
            options: .browsing(metric: .allocated, zoomed: false)
        )
        assertBytesFit(layout)
        let labels = layout.nodes.map(\.label)
        XCTAssertTrue(labels.contains { $0.contains("Simulator") }, "labels \(labels)")
        let rootArea = layout.nodes[layout.root].width * layout.nodes[layout.root].height
        for node in layout.nodes where node.isRemainder && node.width > 1 && node.height > 1 {
            XCTAssertLessThan(node.width * node.height / rootArea, 0.15, node.label)
        }
    }

    private func assertBytesFit(_ layout: TreemapLayout, file: StaticString = #filePath, line: UInt = #line) {
        for index in layout.nodes.indices {
            let parent = layout.nodes[index]
            guard parent.childCount > 0, parent.sizeBytes > 0 else { continue }
            var sum: UInt64 = 0
            for child in layout.children(of: index) {
                let tile = layout.nodes[child]
                guard tile.width > 1, tile.height > 1 else { continue }
                XCTAssertLessThanOrEqual(
                    tile.sizeBytes, parent.sizeBytes,
                    "\(tile.label) \(tile.sizeBytes) exceeds \(parent.label) \(parent.sizeBytes)",
                    file: file, line: line
                )
                sum += tile.sizeBytes
            }
            XCTAssertLessThanOrEqual(
                sum, parent.sizeBytes,
                "children of \(parent.label) sum \(sum) over \(parent.sizeBytes)",
                file: file, line: line
            )
        }
    }

    func testDrillInTitleUsesTheCollapsedChain() {
        let tree = HomeShapedTree.build(hashDirectories: 8, cacheHashes: 4, devices: 2)
        let anki = ChainCollapse.upward(store: tree.store, from: tree.user1, metric: .allocated)
        XCTAssertTrue(anki.names.contains("Anki2"))
        XCTAssertTrue(anki.names.contains("User 1"))
        let ankiTitle = ChainCollapse.titleThatFits(names: anki.names, width: 420, bytes: tree.store.bytes(tree.user1, .allocated))
        XCTAssertEqual(ankiTitle, "Anki2 / User 1")
        let device = ChainCollapse.upward(store: tree.store, from: tree.deviceVersion, metric: .allocated)
        XCTAssertTrue(device.names.contains("iPhone17,4") || device.names.contains("iOS DeviceSupport"))
        let tight = ChainCollapse.titleThatFits(names: ["Anki2", "User 1"], width: 40, bytes: 655_000_000)
        XCTAssertEqual(tight, "Anki2")
    }

    func testLabelsBreakOnlyOnTokenBoundaries() {
        let broken = ["Xcode_26.1.1.ap", "p", "Machine.sparseimag", "e", "Atlas-", "gyeunrzcfq", "poli"]
        for piece in broken {
            XCTAssertFalse(LabelFit.tokens("Xcode_26.1.1.app").contains(piece), piece)
            XCTAssertFalse(LabelFit.tokens("Machine.sparseimage").contains(piece), piece)
            XCTAssertFalse(LabelFit.tokens("Atlas-gyeunrzcfqpoti").joined().contains("gyeunrzcfqpoli"), piece)
        }
        let app = LabelFit.tokens("Xcode_26.1.1.app")
        XCTAssertEqual(app.joined(), "Xcode_26.1.1.app")
        XCTAssertTrue(app.contains("Xcode_"))
        XCTAssertTrue(app.contains("26.1.1.app"))
        XCTAssertFalse(LabelFit.tokens("Atlas-gyeunrzcfqpoti").contains("gyeunrzcfq"))
        let spaced = LabelFit.tokens("Final Cut-Pro extra")
        XCTAssertFalse(spaced.contains { $0.hasSuffix("-") || $0.hasSuffix("_") }, "\(spaced)")
        XCTAssertTrue(spaced.contains { $0.contains("Cut-Pro") }, "\(spaced)")

        let phone = "iPhone15.3 17.6.1 (21G93)"
        let tight = LabelFit.render(name: phone, sizeText: "8.7 GB", tileWidth: 90, tileHeight: 52, header: 0)
        if let tight {
            XCTAssertLessThanOrEqual(tight.nameLines.count + 1, 3, "size line stays inside \(tight.text)")
            XCTAssertEqual(tight.sizeLine, "8.7 GB")
            XCTAssertNil(LabelFit.violation(name: phone, sizeText: "8.7 GB", tileWidth: 90, tileHeight: 52, header: 0))
        }
        let wide = LabelFit.render(name: phone, sizeText: "8.7 GB", tileWidth: 220, tileHeight: 80, header: 0)
        XCTAssertNotNil(wide)
        XCTAssertFalse(LabelFit.breaksInsideToken(source: phone, lines: wide?.nameLines ?? []))

        let chain = "Application Support / com.example.chain / nested / more / blob.bin"
        let narrow = LabelFit.render(name: chain, sizeText: "4.0 GB", tileWidth: 280, tileHeight: 64, header: 0)
        XCTAssertNotNil(narrow)
        XCTAssertTrue(narrow?.text.contains("…") == true || narrow?.text.contains("Application Support") == true)
        XCTAssertFalse(narrow?.text.contains("com.example.chain / nested / more") == true)
        XCTAssertNil(LabelFit.violation(name: chain, sizeText: "4.0 GB", tileWidth: 280, tileHeight: 64, header: 0))

        let mixed = LabelFit.render(name: "Final Cut-Pro extra", sizeText: "10 GB", tileWidth: 90, tileHeight: 72, header: 0)
        XCTAssertNotNil(mixed)
        XCTAssertFalse(mixed?.nameLines.contains { $0.hasSuffix("-") || $0.hasSuffix("_") } == true, mixed?.text ?? "")

        for store in [MacintoshDemoTree.build().store, HomeShapedTree.build(hashDirectories: 12, cacheHashes: 6, devices: 4).store] {
            let layout = TreemapLayout.build(
                store: store, rootID: store.rootID, width: 1440, height: 900,
                options: .browsing(metric: .allocated, zoomed: false)
            )
            for node in layout.nodes where node.depth > 0 && node.width > 1 && node.height > 1 && node.showsLabel {
                let problem = LabelFit.violation(
                    name: node.label, sizeText: ByteFormat.bytes(node.sizeBytes),
                    tileWidth: node.width, tileHeight: node.height, header: node.header
                )
                XCTAssertNil(problem, "\(node.label) \(problem ?? "")")
            }
        }
    }

    func testOpaqueNamesAreFolded() {
        XCTAssertTrue(OpaqueName.isHashOrUUID("FE8E1F00AABB"))
        XCTAssertTrue(OpaqueName.isHashOrUUID("4F1C0000-11ee-4f00-9c00-000000000001"))
        XCTAssertTrue(OpaqueName.isHashOrUUID("10078500"))
        XCTAssertFalse(OpaqueName.isHashOrUUID("Caches"))
        XCTAssertFalse(OpaqueName.isHashOrUUID("Google"))
        XCTAssertFalse(OpaqueName.isHashOrUUID("Xcode.app"))
        XCTAssertFalse(OpaqueName.isHashOrUUID("Anki2"))
        XCTAssertTrue(OpaqueName.isHashOrUUID("com_apple_00ab12cd"))
        XCTAssertTrue(OpaqueName.isHashOrUUID("a23e7ee14b043b745017ba5ac3d9a3aa7b57ab87.asset"))
        XCTAssertFalse(OpaqueName.isHashOrUUID("Final Cut Library.fcpbundle"))
        XCTAssertTrue(OpaqueName.isHashOrUUID("com.apple.4F1C0000-11ee-4f00-9c00-000000000001"))
        XCTAssertFalse(OpaqueName.isHashOrUUID("Photos Library.photoslibrary"))
    }

    func testHoverCardFollowsCursorWithinBounds() {
        let boundsW = 1200.0
        let boundsH = 760.0
        let cases: [(String, HoverCardLayout.Rect, Double, Double)] = [
            ("interior", HoverCardLayout.Rect(x: 100, y: 80, width: 200, height: 160), 140, 110),
            ("right edge", HoverCardLayout.Rect(x: 980, y: 200, width: 180, height: 140), 1100, 240),
            ("bottom edge", HoverCardLayout.Rect(x: 400, y: 600, width: 220, height: 140), 460, 680),
            ("bottom-right corner", HoverCardLayout.Rect(x: 900, y: 580, width: 260, height: 160), 1120, 700),
            ("top-left corner", HoverCardLayout.Rect(x: 0, y: 0, width: 180, height: 120), 20, 16),
            ("tiny tile", HoverCardLayout.Rect(x: 500, y: 300, width: 12, height: 10), 504, 304),
            ("huge tile", HoverCardLayout.Rect(x: 40, y: 40, width: 820, height: 560), 400, 300)
        ]
        for (name, tile, cursorX, cursorY) in cases {
            let origin = HoverCardLayout.origin(
                cursorX: cursorX, cursorY: cursorY, tile: tile,
                boundsWidth: boundsW, boundsHeight: boundsH
            )
            let card = HoverCardLayout.Rect(
                x: origin.x, y: origin.y,
                width: HoverCardLayout.cardWidth, height: HoverCardLayout.cardHeight
            )
            let coversCursor = cursorX >= card.minX && cursorX <= card.maxX
                && cursorY >= card.minY && cursorY <= card.maxY
            XCTAssertFalse(coversCursor, "\(name) card covers the cursor at \(origin)")
            XCTAssertGreaterThanOrEqual(origin.x, HoverCardLayout.padding, name)
            XCTAssertGreaterThanOrEqual(origin.y, HoverCardLayout.padding, name)
            XCTAssertLessThanOrEqual(origin.x + card.width, boundsW - HoverCardLayout.padding + 0.1, name)
            XCTAssertLessThanOrEqual(origin.y + card.height, boundsH - HoverCardLayout.padding + 0.1, name)
        }
        // Huge tile: card stays anchored above-right of the cursor rather than jumping to the tile's edge.
        let huge = HoverCardLayout.origin(
            cursorX: 400, cursorY: 300,
            tile: HoverCardLayout.Rect(x: 40, y: 40, width: 820, height: 560),
            boundsWidth: boundsW, boundsHeight: boundsH
        )
        XCTAssertEqual(huge.x, 400 + HoverCardLayout.offset, accuracy: 0.1)
        XCTAssertEqual(huge.y, 300 - HoverCardLayout.offset - HoverCardLayout.cardHeight, accuracy: 0.1)

        // Below-right of the pointer when above-right is off the top of the window.
        let open = HoverCardLayout.origin(
            cursorX: 40, cursorY: 40,
            tile: HoverCardLayout.Rect(x: 400, y: 400, width: 80, height: 60),
            boundsWidth: boundsW, boundsHeight: boundsH
        )
        XCTAssertEqual(open.x, 40 + HoverCardLayout.offset, accuracy: 0.1)
        XCTAssertEqual(open.y, 40 + HoverCardLayout.offset, accuracy: 0.1)
        let above = HoverCardLayout.origin(
            cursorX: 200, cursorY: 400,
            tile: HoverCardLayout.Rect(x: 200, y: 430, width: 80, height: 40),
            boundsWidth: boundsW, boundsHeight: boundsH
        )
        XCTAssertEqual(above.x, 200 + HoverCardLayout.offset, accuracy: 0.1)
        XCTAssertEqual(above.y, 400 - HoverCardLayout.offset - HoverCardLayout.cardHeight, accuracy: 0.1)
    }

    func testTileGridHitIndexDistinguishesDuplicateIDs() {
        let sharedAggregateID = TileFold.remainderID(parent: 42)
        let root = TreemapNode(
            id: 1, x: 0, y: 0, width: 800, height: 400,
            header: 0, childStart: 0, childCount: 2, showsLabel: false, depth: 0,
            isRemainder: false, isDepthCapped: false, foldedCount: 0, headerTitle: "", sizeBytes: 100, label: "root"
        )
        let left = TreemapNode(
            id: sharedAggregateID, x: 0, y: 0, width: 380, height: 400,
            header: 0, childStart: 0, childCount: 0, showsLabel: true, depth: 1,
            isRemainder: true, isDepthCapped: false, foldedCount: 5, headerTitle: "", sizeBytes: 50, label: "5 smaller items"
        )
        let right = TreemapNode(
            id: sharedAggregateID, x: 420, y: 0, width: 380, height: 400,
            header: 0, childStart: 0, childCount: 0, showsLabel: true, depth: 1,
            isRemainder: true, isDepthCapped: false, foldedCount: 5, headerTitle: "", sizeBytes: 50, label: "5 smaller items"
        )
        let nodes = [root, left, right]
        let grid = TileGrid.build(nodes: nodes, root: 0)
        XCTAssertEqual(grid.hitIndex(nodes: nodes, x: 150, y: 200), 1)
        XCTAssertEqual(grid.hitIndex(nodes: nodes, x: 600, y: 200), 2)
    }

    func testGroupingStopsAtTwoLevelsAndHashesStayFolded() {
        let tree = HomeShapedTree.build(hashDirectories: 40, cacheHashes: 12, devices: 8)
        let layout = TreemapLayout.build(
            store: tree.store, rootID: tree.store.rootID, width: 1440, height: 900,
            options: .browsing(metric: .allocated, zoomed: false)
        )
        let visible = layout.nodes.filter { $0.depth > 0 && $0.width > 1 && $0.height > 1 }
        let named = visible.filter { !$0.label.isEmpty }
        let rootArea = layout.nodes[layout.root].width * layout.nodes[layout.root].height
        XCTAssertGreaterThanOrEqual(named.count, 12, "named \(named.count) \(named.map(\.label))")
        XCTAssertLessThanOrEqual(named.count, 360, "named \(named.count)")
        for node in visible {
            XCTAssertLessThanOrEqual(node.depth, 6, node.label)
            if node.childCount > 0, node.depth > 2 {
                XCTAssertGreaterThanOrEqual(
                    node.width * node.height, 1_600,
                    "only a slab opens past two groups \(node.label)"
                )
            }
            XCTAssertFalse(node.label.contains("…") || node.label.contains("..."), node.label)
            XCTAssertFalse(OpaqueName.isHashOrUUID(node.label), node.label)
            if node.showsLabel, layout.options.maxHeaderDepth > 0 {
                XCTAssertTrue(LabelFit.fits(
                    name: node.label, sizeText: ByteFormat.bytes(node.sizeBytes),
                    tileWidth: node.width, tileHeight: node.height, header: node.header
                ), node.label)
            }
        }
        let labels = named.map(\.label)
        XCTAssertTrue(labels.contains { $0.contains("Xcode") }, "big apps stay named \(labels)")
        XCTAssertTrue(labels.contains { $0.contains("AssetsV2") || $0.contains("files") || $0.contains("smaller") }, "assets \(labels)")
        for node in visible where node.header > 0 && node.width * node.height >= rootArea * 0.02 {
            var kids = 0
            if node.childCount > 0 {
                for slot in node.childStart..<(node.childStart + node.childCount) {
                    let child = layout.childIndex[slot]
                    if layout.nodes[child].width > 1 && layout.nodes[child].height > 1 { kids += 1 }
                }
            }
            XCTAssertGreaterThan(kids, 0, "empty header \(node.label)")
        }
    }

    func testJumpTargetsFromAHomeRootStillFindDeveloper() {
        var store = NodeStore()
        let you = store.addRoot(name: "you")
        let library = store.addNode(parent: you, name: "Library", allocBytes: 0, logicalBytes: 0, kind: .developer, flags: .directory)
        let libDev = store.addNode(parent: library, name: "Developer", allocBytes: 0, logicalBytes: 0, kind: .developer, flags: .directory)
        _ = store.addNode(parent: libDev, name: "CoreSimulator", allocBytes: 13_800_000_000, logicalBytes: 13_800_000_000, kind: .developer, flags: [])
        let homeDev = store.addNode(parent: you, name: "Developer", allocBytes: 0, logicalBytes: 0, kind: .developer, flags: .directory)
        _ = store.addNode(parent: homeDev, name: "checkout", allocBytes: 3_200_000_000, logicalBytes: 3_200_000_000, kind: .developer, flags: [])
        _ = store.addNode(parent: you, name: "Downloads", allocBytes: 580_000_000, logicalBytes: 580_000_000, kind: .documents, flags: [])
        store.recomputeAll()
        let prefix = "/Users/you"
        XCTAssertEqual(JumpTargets.resolve(store: store, homePrefix: prefix, key: .home), you)
        XCTAssertEqual(JumpTargets.resolve(store: store, homePrefix: prefix, key: .homeDeveloper), homeDev)
        XCTAssertEqual(JumpTargets.resolve(store: store, homePrefix: prefix, key: .libraryDeveloper), libDev)
        XCTAssertGreaterThan(store.bytes(you, .allocated), 0)
        XCTAssertNotEqual(store.bytes(homeDev, .allocated), store.bytes(libDev, .allocated))
        let volume = HomeShapedTree.build(hashDirectories: 4, cacheHashes: 2, devices: 1)
        XCTAssertEqual(
            JumpTargets.walk(store: volume.store, components: ["Users", "you", "Developer"]),
            volume.homeDeveloper
        )
    }


    func testSynthShapedRootHasNoUnlabeledTiles() {
        var store = NodeStore()
        let root = store.addRoot(name: "Macintosh HD")
        let users = store.addNode(parent: root, name: "Users", allocBytes: 0, logicalBytes: 0, kind: .developer, flags: .directory)
        let you = store.addNode(parent: users, name: "you", allocBytes: 0, logicalBytes: 0, kind: .developer, flags: .directory)
        _ = store.addNode(parent: you, name: "Documents", allocBytes: 20_000_000_000, logicalBytes: 20_000_000_000, kind: .documents, flags: .directory)
        let apps = store.addNode(parent: root, name: "Applications", allocBytes: 0, logicalBytes: 0, kind: .apps, flags: .directory)
        for index in 0..<40 {
            let bytes = UInt64(40 - index) * 400_000_000
            _ = store.addNode(parent: apps, name: "App \(index).app", allocBytes: bytes, logicalBytes: bytes, kind: .apps, flags: [])
        }
        let sys = store.addNode(parent: root, name: "System", allocBytes: 0, logicalBytes: 0, kind: .system, flags: .directory)
        let lib = store.addNode(parent: sys, name: "Library", allocBytes: 0, logicalBytes: 0, kind: .system, flags: .directory)
        let assets = store.addNode(parent: lib, name: "AssetsV2", allocBytes: 0, logicalBytes: 0, kind: .system, flags: .directory)
        for index in 0..<80 {
            let bytes: UInt64 = 200_000_000
            _ = store.addNode(parent: assets, name: String(format: "com_apple_%08x", index), allocBytes: bytes, logicalBytes: bytes, kind: .system, flags: [])
        }
        for index in 0..<200 {
            let bytes = UInt64((index % 20) + 1) * 50_000_000
            let folder = store.addNode(parent: root, name: "d\(index)", allocBytes: 0, logicalBytes: 0, kind: .other, flags: .directory)
            for file in 0..<30 {
                _ = store.addNode(parent: folder, name: "f\(file)", allocBytes: bytes / 30, logicalBytes: bytes / 30, kind: .other, flags: [])
            }
        }
        store.recomputeAll()
        let layout = TreemapLayout.build(
            store: store, rootID: store.rootID, width: 1200, height: 800,
            options: .browsing(metric: .allocated, zoomed: false)
        )
        var bad: [String] = []
        for node in layout.nodes where node.depth > 0 && node.width > 1 && node.height > 1 {
            if layout.options.maxHeaderDepth == 0 {
                if node.label.isEmpty
                    || node.width + 0.5 < layout.options.minTileWidth
                    || node.height + 0.5 < layout.options.minTileHeight {
                    bad.append("\(node.label) \(Int(node.width))x\(Int(node.height))")
                }
            } else {
                let fits = LabelFit.fits(
                    name: node.label, sizeText: ByteFormat.bytes(node.sizeBytes),
                    tileWidth: node.width, tileHeight: node.height, header: node.header
                )
                if node.label.isEmpty || !node.showsLabel || !fits {
                    bad.append("\(node.label) \(Int(node.width))x\(Int(node.height)) h=\(Int(node.header)) show=\(node.showsLabel) fits=\(fits)")
                }
            }
        }
        XCTAssertTrue(bad.isEmpty, "unlabeled \(bad.count): \(bad.prefix(20))")
    }

    private func wideFolder(named: String, count: Int) -> NodeStore {
        var store = NodeStore()
        let root = store.addRoot(name: "disk")
        let folder = store.addNode(parent: root, name: named, allocBytes: 0, logicalBytes: 0, kind: .other, flags: .directory)
        for index in 0..<count {
            let bytes = UInt64(index + 1) * 4_000_000
            _ = store.addNode(parent: folder, name: "item-\(index)", allocBytes: bytes, logicalBytes: bytes, kind: .other, flags: [])
        }
        _ = store.addNode(parent: root, name: "Applications", allocBytes: 6_000_000_000, logicalBytes: 6_000_000_000, kind: .apps, flags: [])
        store.recomputeAll()
        return store
    }

    private func assertEveryTileIsLabelled(_ store: NodeStore, file: StaticString = #filePath, line: UInt = #line) {
        let report = LayoutAudit.check(store: store)
        XCTAssertGreaterThan(report.tiles, 0, file: file, line: line)
        XCTAssertEqual(report.unlabeled, 0, "unlabeled \(report.unlabeled) of \(report.tiles)", file: file, line: line)
        let layout = TreemapLayout.build(
            store: store, rootID: store.rootID, width: 1200, height: 800,
            options: .browsing(metric: .allocated, zoomed: false)
        )
        for node in layout.nodes where node.depth > 0 && node.width > 1 && node.height > 1 {
            XCTAssertGreaterThanOrEqual(node.width + 0.5, layout.options.minTileWidth, node.label, file: file, line: line)
            XCTAssertGreaterThanOrEqual(node.height + 0.5, layout.options.minTileHeight, node.label, file: file, line: line)
            XCTAssertFalse(node.label.isEmpty, file: file, line: line)
        }
    }

    func testTileGridPrefersLeafOverParentAndBrowsingIsGranular() {
        var store = NodeStore()
        let root = store.addRoot(name: "Macintosh HD", kind: .system)
        let apps = store.addNode(parent: root, name: "Applications", allocBytes: 0, logicalBytes: 0, kind: .apps, flags: .directory)
        for index in 0..<40 {
            let bytes = UInt64(45 - index) * 400_000_000
            _ = store.addNode(
                parent: apps,
                name: String(format: "App-%02d.app", index),
                allocBytes: bytes,
                logicalBytes: bytes,
                kind: .apps,
                flags: []
            )
        }
        let docs = store.addNode(parent: root, name: "Documents", allocBytes: 25_000_000_000, logicalBytes: 25_000_000_000, kind: .documents, flags: [])
        _ = docs
        store.recomputeAll()

        let layout = TreemapLayout.build(
            store: store, rootID: root, width: 1200, height: 760,
            options: .browsing(metric: .allocated, zoomed: false)
        )
        let appLeaves = layout.nodes.filter { $0.depth == 2 && $0.width > 1 && $0.height > 1 }
        XCTAssertGreaterThan(appLeaves.count, 16, "expected granular app tiles > 16, got \(appLeaves.count)")
        for leaf in appLeaves {
            let cx = leaf.x + leaf.width / 2
            let cy = leaf.y + leaf.height / 2
            let hit = layout.index.hitIndex(nodes: layout.nodes, x: cx, y: cy)
            XCTAssertNotNil(hit)
            if let hit {
                XCTAssertEqual(layout.nodes[hit].childCount, 0, "hitIndex returned parent instead of leaf")
                XCTAssertEqual(layout.nodes[hit].id, leaf.id)
            }
        }
    }
}

final class MemoryTests: XCTestCase {
    func testFoldedSyntheticTreeStaysCompact() {
        let root = "/synth"
        let directories = 5_000
        let files = 300
        let listing = SyntheticListing(rootPath: root, directories: directories, filesPerDirectory: files)
        XCTAssertGreaterThanOrEqual(listing.fileCount, 1_500_000)
        let engine = ScanEngine(workerCount: 4)
        let store = engine.scan(rootPath: root, displayName: "Synth", lister: listing, rootDevice: 1)
        let stats = engine.statistics()
        XCTAssertGreaterThanOrEqual(stats.items, 1_500_000)
        XCTAssertEqual(store.nodeCount, 1 + directories * 34)
        XCTAssertLessThan(store.estimatedPayloadBytes, 40_000_000)
        let bench = LayoutBench.measure(store: store, hoverSamples: 80, zoomSamples: 8)
        XCTAssertLessThan(bench.hoverP99Ms, 16)
        XCTAssertLessThan(bench.zoomP99Ms, 16)
    }

    func testMacShapedTreeStaysUnderMemoryBudget() {
        let listing = MacShapedListing(rootPath: "/mac")
        XCTAssertGreaterThanOrEqual(listing.directoryCount, 1_000_000)
        XCTAssertGreaterThanOrEqual(listing.fileCount + listing.directoryCount, 3_800_000)
        let engine = ScanEngine(workerCount: 4)
        let store = engine.scan(rootPath: "/mac", displayName: "Macintosh HD", lister: listing, rootDevice: 1)
        let stats = engine.statistics()
        XCTAssertGreaterThanOrEqual(stats.items, 3_800_000)
        XCTAssertGreaterThanOrEqual(stats.directories, 900_000)
        XCTAssertLessThan(store.liveNodeCount, 250_000, "folding should drop the million directories")
        XCTAssertLessThan(store.estimatedPayloadBytes, 60_000_000, "model \(store.estimatedPayloadBytes) bytes")
        // The previous / scan peaked at 781 MB with 2.17M retained nodes.
        // AppKit plus the Swift runtime sat around 40 MB once the name table was not a dictionary of every filename.
        let projectedPeakRSS = store.estimatedPayloadBytes + 40_000_000
        XCTAssertLessThan(projectedPeakRSS, 100_000_000, "projected RSS \(projectedPeakRSS)")
        XCTAssertGreaterThan(store.bytes(store.rootID, .allocated), 1 << 30)
        print("mac-shaped live=\(store.liveNodeCount) slots=\(store.nodeCount) payload=\(store.estimatedPayloadBytes) items=\(stats.items) dirs=\(stats.directories) projected=\(projectedPeakRSS)")
    }
}

final class SimulatorDeviceNameTests: XCTestCase {
    func testPlistNameIsUsedOnlyForCoreSimulatorDevices() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("quadrat-devices-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let namedUUID = "A1B2C3D4-1111-4222-8333-000000000001"
        let missingUUID = "A1B2C3D4-1111-4222-8333-000000000002"
        let brokenUUID = "A1B2C3D4-1111-4222-8333-000000000003"
        let otherUUID = "A1B2C3D4-1111-4222-8333-000000000004"
        let namedDir = root.appendingPathComponent("CoreSimulator/Devices/\(namedUUID)")
        let missingDir = root.appendingPathComponent("CoreSimulator/Devices/\(missingUUID)")
        let brokenDir = root.appendingPathComponent("CoreSimulator/Devices/\(brokenUUID)")
        let otherDir = root.appendingPathComponent("Other/Devices/\(otherUUID)")
        let stray = root.appendingPathComponent("CoreSimulator/deadbeefdeadbeef")
        for dir in [namedDir, missingDir, brokenDir, otherDir, stray] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>name</key><string>iPhone 16 Pro</string></dict></plist>
        """
        try Data(plist.utf8).write(to: namedDir.appendingPathComponent("device.plist"))
        try Data("not a plist".utf8).write(to: brokenDir.appendingPathComponent("device.plist"))
        let elsewhere = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>name</key><string>Not a Simulator</string></dict></plist>
        """
        try Data(elsewhere.utf8).write(to: otherDir.appendingPathComponent("device.plist"))
        // A device under 1 MiB is collapsed out of the store. The named one has to stay.
        var payload = Data(count: (1 << 20) + 8192)
        payload[0] = 7
        payload[payload.count - 1] = 7
        try payload.write(to: namedDir.appendingPathComponent("disk.img"))
        for dir in [missingDir, brokenDir, otherDir, stray] {
            try Data(count: 512).write(to: dir.appendingPathComponent("blob"))
        }

        XCTAssertNil(SimulatorDeviceNames.readName(from: Data("not a plist".utf8)))
        XCTAssertEqual(SimulatorDeviceNames.readName(from: Data(plist.utf8)), "iPhone 16 Pro")

        let engine = ScanEngine(workerCount: 1)
        var store = engine.scan(
            rootPath: root.path,
            displayName: "fixture",
            lister: POSIXListing(),
            rootDevice: PathDevice.device(of: root.path)
        )
        SimulatorDeviceNames.apply(store: &store, rootPath: root.path)

        func find(_ name: String) -> UInt32? {
            var found: UInt32?
            func walk(_ id: UInt32) {
                if found == nil, store.name(of: id) == name { found = id }
                store.forEachChild(id) { walk($0) }
            }
            walk(store.rootID)
            return found
        }
        let named = try XCTUnwrap(find("iPhone 16 Pro"))
        XCTAssertFalse(store.flags(named).contains(.opaqueName))
        XCTAssertNil(find(namedUUID))
        XCTAssertNil(find("Not a Simulator"))
        for uuid in [missingUUID, brokenUUID, "deadbeefdeadbeef"] {
            let node = try XCTUnwrap(find(uuid))
            XCTAssertTrue(store.flags(node).contains(.opaqueName), uuid)
            XCTAssertEqual(store.name(of: node), uuid)
        }

        var devices: UInt32 = 0
        func walkDevices(_ id: UInt32) {
            let parent = store.parent[Int(id)]
            if store.name(of: id) == "Devices", parent != 0, store.name(of: parent) == "CoreSimulator" {
                devices = id
            }
            store.forEachChild(id) { walkDevices($0) }
        }
        walkDevices(store.rootID)
        let layout = TreemapLayout.build(
            store: store, rootID: devices, width: 800, height: 600,
            options: .browsing(metric: .allocated, zoomed: false)
        )
        let labels = layout.nodes.filter { $0.width > 1 && $0.showsLabel }.map(\.label)
        XCTAssertTrue(labels.contains { $0.contains("iPhone 16 Pro") }, "labels \(labels)")
        XCTAssertFalse(labels.contains { $0.contains(missingUUID) }, "labels \(labels)")
        XCTAssertFalse(labels.contains { $0.contains(brokenUUID) }, "labels \(labels)")
    }

    func testWatchAndTVHeadersKeepTheProductToken() {
        let cases = [
            ("com_apple_MobileAsset_watchOSSimulatorRuntime", "watchos"),
            ("com_apple_MobileAsset_appleTVOSSimulatorRuntime", "tvos"),
            ("com_apple_MobileAsset_xrOSSimulatorRuntime", "xros"),
            ("com_apple_MobileAsset_iOSSimulatorRuntime", "ios"),
        ]
        for (name, token) in cases {
            let drawn = LabelFit.render(
                name: name, sizeText: "15.0 GB", tileWidth: 280, tileHeight: 80, header: 0
            )
            let wide = LabelFit.render(
                name: name, sizeText: "14.2 GB", tileWidth: 900, tileHeight: 180, header: 0
            )
            let wideShown = wide?.nameLines.joined(separator: " ") ?? ""
            let expected = token == "tvos" ? "tvOS" : token == "watchos" ? "watchOS" : token == "xros" ? "xrOS" : "iOS"
            XCTAssertEqual(wideShown, expected, name)
            let shown = drawn?.nameLines.joined() ?? ""
            XCTAssertFalse(shown == "com-apple" || shown.hasPrefix("com-apple"), "\(name) -> \(shown)")
            XCTAssertTrue(shown.lowercased().contains(token), "\(name) -> \(shown)")
        }
    }

    func testNestedRuntimeDrawsCryptexAndVersion() {
        var store = NodeStore()
        func dir(_ parent: UInt32, _ name: String) -> UInt32 {
            store.addNode(parent: parent, name: name, allocBytes: 0, logicalBytes: 0, kind: .system, flags: .directory)
        }
        func file(_ parent: UInt32, _ name: String, _ gb: Double) {
            let bytes = UInt64(gb * 1_000_000_000)
            _ = store.addNode(parent: parent, name: name, allocBytes: bytes, logicalBytes: bytes, kind: .system, flags: [])
        }
        let root = store.addRoot(name: "Macintosh HD", kind: .system)
        let assets = dir(root, "AssetsV2")
        for (folder, image, gb) in [
            ("com_apple_MobileAsset_watchOSSimulatorRuntime", "watchOSSimulatorRuntime_Cryptex.dmg", 15.0),
            ("com_apple_MobileAsset_appleTVOSSimulatorRuntime", "tvOSSimulatorRuntime_Cryptex.dmg", 14.2),
        ] {
            let runtime = dir(assets, folder)
            let nested = dir(dir(runtime, "AssetData"), "047-hash")
            file(nested, image, gb * 0.6)
            // The real plist is a few kilobytes. It still has to draw a full-width label.
            file(nested, "version.plist", 4_096.0 / 1_000_000_000)
            file(nested, "Restore.plist", gb * 0.15)
        }
        store.recomputeAll()
        let layout = TreemapLayout.build(
            store: store, rootID: root, width: 1440, height: 900,
            options: .browsing(metric: .allocated, zoomed: false)
        )
        let labels = layout.nodes.filter { $0.width > 1 && $0.showsLabel }.map(\.label)
        XCTAssertTrue(labels.contains("watchOS"), "labels \(labels)")
        XCTAssertTrue(labels.contains("tvOS"), "labels \(labels)")
        XCTAssertGreaterThanOrEqual(labels.filter { $0.contains("Cryptex") }.count, 2, "labels \(labels)")
        XCTAssertTrue(labels.contains { $0.contains("version.plist") }, "labels \(labels)")
        XCTAssertFalse(labels.contains { $0.contains("com_apple_MobileAsset_appleTV") }, "labels \(labels)")
        let bands = layout.nodes.filter { $0.showsLabel && $0.label.contains("version.plist") }
        XCTAssertGreaterThanOrEqual(bands.count, 2, "labels \(labels)")
        for band in bands {
            XCTAssertGreaterThanOrEqual(band.width, 120, "version band \(band.width)x\(band.height)")
            XCTAssertGreaterThanOrEqual(band.height, 40, "version band \(band.width)x\(band.height)")
        }
        // A runtime row on the volume is about 100 pt tall. tvOS was just under the old cutoff
        // and drew no plist band, while watchOS just cleared it.
        let tv = store.children(of: assets).first {
            store.name(of: $0).contains("appleTVOS")
        }
        let short = TreemapLayout.build(
            store: store, rootID: tv ?? assets, width: 360, height: 100,
            options: .browsing(metric: .allocated, zoomed: true)
        )
        let shortBands = short.nodes.filter { $0.showsLabel && $0.label.contains("version.plist") }
        XCTAssertFalse(shortBands.isEmpty, "short tvOS labels \(short.nodes.map(\.label))")
        for band in shortBands {
            XCTAssertGreaterThanOrEqual(band.height, 40, "short band \(band.width)x\(band.height)")
            XCTAssertGreaterThanOrEqual(band.width, 200, "short band \(band.width)x\(band.height)")
        }
    }
}

final class AggregateZoomTests: XCTestCase {
    func testZoomIntoAggregateThenNestedThenBackToRoot() {
        var store = NodeStore()
        let root = store.addRoot(name: "Disk", kind: .system)
        let folder = store.addNode(parent: root, name: "Folder", allocBytes: 0, logicalBytes: 0, kind: .documents, flags: .directory)
        for index in 0..<400 {
            let dir = store.addNode(parent: folder, name: String(format: "dir-%03d", index), allocBytes: 0, logicalBytes: 0, kind: .documents, flags: .directory)
            let bytes = UInt64(400 - index) * 1_000_000
            _ = store.addNode(parent: dir, name: "payload", allocBytes: bytes, logicalBytes: bytes, kind: .documents, flags: [])
        }
        store.recomputeAll()
        let layout = TreemapLayout.build(
            store: store, rootID: folder, width: 240, height: 160,
            options: .browsing(metric: .allocated, zoomed: true)
        )
        let visible = layout.nodes.filter { $0.depth > 0 && $0.width > 1 }.map(\.id)
        guard let remainder = visible.first(where: { TileFold.isRemainder($0) }) else {
            XCTFail("expected an aggregate, labels \(layout.nodes.map(\.label))")
            return
        }
        var stack: [UInt32] = [folder]
        var excluded: [UInt32: [UInt32]] = [:]
        let cut = AggregateTreemap.representedChildren(store: store, parent: folder, visibleIDs: visible)
        excluded[remainder] = cut
        stack.append(remainder)
        let rootCrumb = AggregateTreemap.breadcrumb(store: store, stack: [folder], counts: [:])
        XCTAssertEqual(rootCrumb, ["Disk", "Folder"])
        func counts(for id: UInt32) -> Int {
            AggregateTreemap.members(
                store: store, parent: TileFold.remainderParent(id),
                excluded: Set(excluded[id] ?? []), metric: .allocated, skipLooseFiles: false
            ).count
        }
        var countMap = [remainder: counts(for: remainder)]
        let entered = AggregateTreemap.breadcrumb(store: store, stack: stack, counts: countMap)
        XCTAssertEqual(entered.last, "\(countMap[remainder]!) smaller items")
        XCTAssertTrue(entered.contains("Folder"))
        let inside = AggregateTreemap.build(
            store: store, parent: folder, generation: TileFold.aggregateGeneration(remainder),
            excluded: Set(cut), skipLooseFiles: false,
            width: 240, height: 160, metric: .allocated
        )
        let children = inside.nodes.filter { $0.depth > 0 && $0.width > 1 }
        XCTAssertFalse(children.isEmpty)
        XCTAssertTrue(children.contains { !$0.isRemainder && store.name(of: $0.id).hasPrefix("dir-") })
        guard let nested = children.first(where: \.isRemainder) else {
            XCTFail("expected a nested aggregate \(children.map(\.label))")
            return
        }
        var nextCut = Set(cut)
        for node in children where !node.isRemainder { nextCut.insert(node.id) }
        excluded[nested.id] = nextCut.sorted()
        stack.append(nested.id)
        countMap[nested.id] = counts(for: nested.id)
        let nestedCrumb = AggregateTreemap.breadcrumb(store: store, stack: stack, counts: countMap)
        XCTAssertEqual(nestedCrumb.dropLast(2).map { $0 }, ["Disk", "Folder"])
        XCTAssertTrue(nestedCrumb[nestedCrumb.count - 2].hasSuffix("smaller items"))
        XCTAssertTrue(nestedCrumb.last!.hasSuffix("smaller items"))
        let deeper = AggregateTreemap.build(
            store: store, parent: folder, generation: TileFold.aggregateGeneration(nested.id),
            excluded: nextCut, skipLooseFiles: false,
            width: 240, height: 160, metric: .allocated
        )
        XCTAssertFalse(deeper.nodes.filter { $0.depth > 0 && !$0.isRemainder }.isEmpty)
        stack.removeLast()
        let backOne = AggregateTreemap.breadcrumb(store: store, stack: stack, counts: countMap)
        XCTAssertEqual(backOne, entered)
        stack.removeLast()
        XCTAssertEqual(AggregateTreemap.breadcrumb(store: store, stack: stack, counts: countMap), rootCrumb)
    }

    func testRevealAndTrashTargetsInsideAggregateAreRealItems() {
        var store = NodeStore()
        let root = store.addRoot(name: "Disk", kind: .system)
        let folder = store.addNode(parent: root, name: "Folder", allocBytes: 0, logicalBytes: 0, kind: .documents, flags: .directory)
        let file = store.addNode(parent: folder, name: "notes.txt", allocBytes: 4_000, logicalBytes: 4_000, kind: .documents, flags: [])
        store.recomputeAll()
        let remainder = TileFold.remainderID(parent: folder)
        XCTAssertEqual(store.path(of: file, displayRoot: "/"), "/Folder/notes.txt")
        XCTAssertNil(AggregateActions.path(store: store, id: remainder, displayRoot: "/"))
        XCTAssertEqual(AggregateActions.path(store: store, id: file, displayRoot: "/"), "/Folder/notes.txt")
        XCTAssertFalse(AggregateActions.canRevealOrTrash(id: remainder))
        XCTAssertTrue(AggregateActions.canRevealOrTrash(id: file))
        let copy = AggregateActions.statusCopy(store: store, id: remainder, count: 66, displayRoot: "/")
        XCTAssertEqual(copy?.title, "66 smaller items")
        XCTAssertEqual(copy?.kind, "Group of 66 items")
        XCTAssertEqual(copy?.parentPath, "/Folder")
        XCTAssertFalse(copy?.kind.contains("file") ?? true)
    }

    func testAggregateLabelsMatchAfterZoomInAndBackOut() {
        var store = NodeStore()
        let root = store.addRoot(name: "Disk", kind: .system)
        let folder = store.addNode(parent: root, name: "Folder", allocBytes: 0, logicalBytes: 0, kind: .documents, flags: .directory)
        for index in 0..<80 {
            let dir = store.addNode(parent: folder, name: String(format: "dir-%02d", index), allocBytes: 0, logicalBytes: 0, kind: .documents, flags: .directory)
            let bytes = UInt64(80 - index) * 1_000_000
            _ = store.addNode(parent: dir, name: "payload", allocBytes: bytes, logicalBytes: bytes, kind: .documents, flags: [])
        }
        store.recomputeAll()
        let options = TreemapOptions.browsing(metric: .allocated, zoomed: true)
        let before = TreemapLayout.build(store: store, rootID: folder, width: 240, height: 160, options: options)
        let beforeStamps = Self.labelStamps(before)
        XCTAssertFalse(beforeStamps.isEmpty)
        guard let remainder = before.nodes.first(where: { $0.width > 1 && TileFold.isRemainder($0.id) }) else {
            XCTFail("expected an aggregate")
            return
        }
        let cut = AggregateTreemap.representedChildren(
            store: store, parent: folder,
            visibleIDs: before.nodes.filter { $0.width > 1 }.map(\.id)
        )
        let inside = AggregateTreemap.build(
            store: store, parent: folder, generation: TileFold.aggregateGeneration(remainder.id),
            excluded: Set(cut), skipLooseFiles: false,
            width: 240, height: 160, metric: .allocated
        )
        if inside.options.maxHeaderDepth == 0 {
            XCTAssertFalse(inside.nodes.filter { $0.depth > 0 && $0.width > 1 && !$0.label.isEmpty }.isEmpty)
        } else {
            XCTAssertFalse(Self.labelStamps(inside).isEmpty)
        }
        if let nested = inside.nodes.first(where: { $0.depth > 0 && $0.isRemainder && $0.width > 1 }) {
            var next = Set(cut)
            for node in inside.nodes where node.depth > 0 && !node.isRemainder { next.insert(node.id) }
            let deeper = AggregateTreemap.build(
                store: store, parent: folder, generation: TileFold.aggregateGeneration(nested.id),
                excluded: next, skipLooseFiles: false,
                width: 240, height: 160, metric: .allocated
            )
            XCTAssertFalse(deeper.nodes.filter { $0.depth > 0 && $0.width > 1 }.isEmpty)
        }
        let after = TreemapLayout.build(store: store, rootID: folder, width: 240, height: 160, options: options)
        XCTAssertEqual(Self.labelStamps(after), beforeStamps)
    }

    private static func labelStamps(_ layout: TreemapLayout) -> [LabelStamp] {
        LabelStamp.collect(layout)
    }
}

final class LabelRoundTripTests: XCTestCase {
    func testLabelsSurviveZoomInTwoLevelsAndBackOut() {
        var store = NodeStore()
        let root = store.addRoot(name: "Disk", kind: .system)
        let users = store.addNode(parent: root, name: "Users", allocBytes: 0, logicalBytes: 0, kind: .documents, flags: .directory)
        let me = store.addNode(parent: users, name: "jxzheng", allocBytes: 0, logicalBytes: 0, kind: .documents, flags: .directory)
        let library = store.addNode(parent: me, name: "Library", allocBytes: 0, logicalBytes: 0, kind: .developer, flags: .directory)
        _ = store.addNode(parent: library, name: "Mail", allocBytes: 8_000_000_000, logicalBytes: 8_000_000_000, kind: .documents, flags: [])
        _ = store.addNode(parent: library, name: "Messages", allocBytes: 4_000_000_000, logicalBytes: 4_000_000_000, kind: .documents, flags: [])
        let docs = store.addNode(parent: me, name: "Documents", allocBytes: 0, logicalBytes: 0, kind: .documents, flags: .directory)
        _ = store.addNode(parent: docs, name: "Notes", allocBytes: 2_000_000_000, logicalBytes: 2_000_000_000, kind: .documents, flags: [])
        let apps = store.addNode(parent: root, name: "Applications", allocBytes: 0, logicalBytes: 0, kind: .apps, flags: .directory)
        _ = store.addNode(parent: apps, name: "Xcode", allocBytes: 12_000_000_000, logicalBytes: 12_000_000_000, kind: .apps, flags: [])
        _ = store.addNode(parent: apps, name: "Safari", allocBytes: 1_000_000_000, logicalBytes: 1_000_000_000, kind: .apps, flags: [])
        store.recomputeAll()
        let options = TreemapOptions.browsing(metric: .allocated, zoomed: false)
        let before = TreemapLayout.build(store: store, rootID: root, width: 1200, height: 800, options: options)
        let beforeStamps = labelStamps(before)
        XCTAssertFalse(beforeStamps.isEmpty)
        XCTAssertTrue(beforeStamps.contains { $0.label.contains("Users") || $0.label.contains("Applications") })
        let intoUsers = TreemapLayout.build(
            store: store, rootID: users, width: 1200, height: 800,
            options: .browsing(metric: .allocated, zoomed: true)
        )
        let intoMe = TreemapLayout.build(
            store: store, rootID: me, width: 1200, height: 800,
            options: .browsing(metric: .allocated, zoomed: true)
        )
        XCTAssertFalse(labelStamps(intoUsers).isEmpty)
        XCTAssertFalse(labelStamps(intoMe).isEmpty)
        let after = TreemapLayout.build(store: store, rootID: root, width: 1200, height: 800, options: options)
        XCTAssertEqual(labelStamps(after), beforeStamps)
    }

    private func labelStamps(_ layout: TreemapLayout) -> [LabelStamp] {
        LabelStamp.collect(layout)
    }
}

private struct LabelStamp: Equatable {
    var label: String
    var x: Int
    var y: Int
    var width: Int
    var height: Int

    static func collect(_ layout: TreemapLayout) -> [LabelStamp] {
        layout.nodes
            .filter { $0.depth > 0 && $0.width > 1 && $0.height > 1 && $0.showsLabel && !$0.label.isEmpty }
            .map {
                LabelStamp(
                    label: $0.label,
                    x: Int($0.x.rounded()), y: Int($0.y.rounded()),
                    width: Int($0.width.rounded()), height: Int($0.height.rounded())
                )
            }
            .sorted { lhs, rhs in
                if lhs.label != rhs.label { return lhs.label < rhs.label }
                if lhs.x != rhs.x { return lhs.x < rhs.x }
                return lhs.y < rhs.y
            }
    }
}

final class NavigationJumpTests: XCTestCase {
    private let names = ["Macintosh HD", "Users", "jxzheng", "Library", "Developer"]
    private let ids: [UInt32] = [1, 2, 3, 4, 5]

    func testOneLevelJump() {
        let segments = CrumbJump.segments(names: Array(names.prefix(2)), ids: Array(ids.prefix(2)))
        XCTAssertEqual(CrumbJump.jump(segments: segments, index: 0), [])
        XCTAssertNil(CrumbJump.jump(segments: segments, index: 1))
    }

    func testMultiLevelJump() {
        let segments = CrumbJump.segments(names: names, ids: ids)
        XCTAssertEqual(segments.count, 5)
        let current: [UInt32] = [2, 3, 4, 5]
        let move = CrumbJump.move(segments: segments, index: 1, currentStack: current)
        XCTAssertEqual(move?.zoomStack, [2])
        XCTAssertEqual(move?.forwardAppend, [5, 4, 3])
        XCTAssertNil(CrumbJump.move(segments: segments, index: 4, currentStack: current))
    }

    func testRemainderBreadcrumbFallsBackWhenNamesAndIDsDisagree() {
        let mismatched = CrumbJump.aligned(
            names: ["Disk", "Folder", "12 smaller items"],
            ids: [1, 2],
            fallbackNames: ["Disk", "Folder"],
            fallbackIDs: [1, 2]
        )
        XCTAssertEqual(mismatched.names, ["Disk", "Folder"])
        XCTAssertEqual(mismatched.ids, [1, 2])
        let aligned = CrumbJump.aligned(
            names: ["Disk", "Folder", "12 smaller items"],
            ids: [1, 2, 0x8000_0002],
            fallbackNames: ["Other"],
            fallbackIDs: [9]
        )
        XCTAssertEqual(aligned.names, ["Disk", "Folder", "12 smaller items"])
        XCTAssertEqual(aligned.ids, [1, 2, 0x8000_0002])
    }

    func testCrumbCollapse() {
        let separator = 4.0
        let mark = 10.0
        let short = CrumbLayout.collapse(widths: [20, 20], available: 100, separator: separator, ellipsis: mark)
        XCTAssertEqual(short, [.segment(0), .segment(1)])
        let exact = CrumbLayout.collapse(widths: [20, 20, 20], available: 68, separator: separator, ellipsis: mark)
        XCTAssertEqual(exact, [.segment(0), .segment(1), .segment(2)])
        let overflow = CrumbLayout.collapse(widths: [20, 20, 20, 20, 20], available: 90, separator: separator, ellipsis: mark)
        XCTAssertEqual(overflow, [.segment(0), .ellipsis(hidden: [1, 2]), .segment(3), .segment(4)])
        let huge = CrumbLayout.collapse(widths: [500], available: 10, separator: separator, ellipsis: mark)
        XCTAssertEqual(huge, [.segment(0)])
    }

    func testRootJumpAndCurrentSegmentIsANoOp() {
        let segments = CrumbJump.segments(names: names, ids: ids)
        XCTAssertEqual(CrumbJump.jump(segments: segments, index: 0), [])
        XCTAssertNil(CrumbJump.jump(segments: segments, index: names.count - 1))
        XCTAssertFalse(segments.last?.clickable ?? true)
        XCTAssertNil(CrumbJump.jump(segments: segments, index: 9))
    }

    func testTrailingCollapsedNamesAreNotButtons() {
        let segments = CrumbJump.segments(names: ["Macintosh HD"], ids: [1], trailing: ["Users", "jxzheng"])
        XCTAssertEqual(segments.map(\.name), ["Macintosh HD", "Users", "jxzheng"])
        XCTAssertFalse(segments.contains(where: \.clickable))
        XCTAssertNil(CrumbJump.jump(segments: segments, index: 1))
        let zoomed = CrumbJump.segments(
            names: ["Macintosh HD", "Users"], ids: [1, 2], trailing: ["Users", "jxzheng"]
        )
        XCTAssertEqual(zoomed.map(\.name), ["Macintosh HD", "Users", "jxzheng"])
        XCTAssertTrue(zoomed[0].clickable)
        XCTAssertFalse(zoomed[1].clickable)
        XCTAssertEqual(CrumbJump.jump(segments: zoomed, index: 0), [])
    }

    func testSidebarSameDiskResetsAndADifferentDiskSwitches() {
        XCTAssertEqual(DiskRow.action(currentID: "/", clickedID: "/"), .resetToTop)
        XCTAssertEqual(DiskRow.action(currentID: "/", clickedID: "/Volumes/Extra"), .switchDisk)
        XCTAssertEqual(DiskRow.action(currentID: nil, clickedID: "/"), .switchDisk)
    }
}

final class ExternalOpenRoutingTests: XCTestCase {
    func testExternalOpenReusesTheExistingWindow() {
        let one = ExternalOpenRouting.decide(MainWindowRegistry(existingMainWindows: 1))
        let two = ExternalOpenRouting.decide(MainWindowRegistry(existingMainWindows: 2))
        XCTAssertEqual(one.route, .reuseExisting)
        XCTAssertEqual(two.route, .reuseExisting)
        XCTAssertEqual(one.mainWindowsAfter, 1)
        XCTAssertEqual(two.mainWindowsAfter, 1)
        // A WindowGroup open would add a scene: two windows become three.
        XCTAssertNotEqual(two.mainWindowsAfter, 3)
    }

    func testExternalOpenCreatesExactlyOneWindowWhenNoneExist() {
        let none = ExternalOpenRouting.decide(MainWindowRegistry(existingMainWindows: 0))
        XCTAssertEqual(none.route, .createOne)
        XCTAssertEqual(none.mainWindowsAfter, 1)
        let negative = ExternalOpenRouting.decide(MainWindowRegistry(existingMainWindows: -1))
        XCTAssertEqual(negative.route, .createOne)
        XCTAssertEqual(negative.mainWindowsAfter, 1)
    }
}

final class KindTests: XCTestCase {
    func testClassifierPrefersSpecificNamesOverParent() {
        XCTAssertEqual(KindClassifier.classify(name: "node_modules", parent: .developer, isDirectory: true), .nodeModules)
        XCTAssertEqual(KindClassifier.classify(name: "Docker.raw", parent: .developer, isDirectory: false), .vms)
        XCTAssertEqual(KindClassifier.classify(name: "DerivedData", parent: .developer, isDirectory: true), .builds)
        XCTAssertEqual(KindClassifier.classify(name: "shot.JPG", parent: .other, isDirectory: false), .photos)
        XCTAssertEqual(KindClassifier.classify(name: "IMG_1.heic", parent: .documents, isDirectory: false), .photos)
        XCTAssertEqual(KindClassifier.classify(name: "notes.txt", parent: .documents, isDirectory: false), .documents)
    }
}

final class SoleFoldPreservationTests: XCTestCase {
    func testOpenLargeLeavesPreservesSoleFoldWhenMaxTilesReached() {
        var store = NodeStore()
        let root = store.addRoot(name: "Macintosh HD", kind: .system)
        let caches = store.addNode(parent: root, name: "Caches", allocBytes: 0, logicalBytes: 0, kind: .system, flags: .directory)
        let dyld = store.addNode(parent: caches, name: "dyld", allocBytes: 0, logicalBytes: 0, kind: .system, flags: .directory)
        let slab = store.addNode(parent: dyld, name: "24H241", allocBytes: 0, logicalBytes: 0, kind: .system, flags: .directory)
        for index in 0..<21 {
            _ = store.addNode(
                parent: slab,
                name: String(format: "shared-%02d.map", index),
                allocBytes: 1_500_000_000,
                logicalBytes: 1_500_000_000,
                kind: .system,
                flags: []
            )
        }
        for index in 0..<9 {
            _ = store.addNode(
                parent: root,
                name: String(format: "archive-%02d.dmg", index),
                allocBytes: 4_000_000_000,
                logicalBytes: 4_000_000_000,
                kind: .documents,
                flags: []
            )
        }
        store.recomputeAll()

        for maxCap in 10...14 {
            var options = TreemapOptions.browsing(metric: .allocated, zoomed: false)
            options.maxTiles = maxCap
            let layout = TreemapLayout.build(
                store: store, rootID: root, width: 1200, height: 760, options: options
            )
            let anyFoldForSlab = layout.nodes.contains { node in
                (TileFold.isFiles(node.id) && TileFold.filesParent(node.id) == slab)
                    || (TileFold.isRemainder(node.id) && TileFold.remainderParent(node.id) == slab)
            }
            if anyFoldForSlab, let slabNode = layout.nodes.first(where: { $0.id == slab }) {
                let visibleChildren = layout.children(of: slabNodeIndex(layout, id: slab)).filter {
                    layout.nodes[$0].width > 1 && layout.nodes[$0].height > 1
                }
                XCTAssertGreaterThan(slabNode.childCount, 0, "soleFold dropped at maxTiles=\(maxCap)")
                XCTAssertFalse(visibleChildren.isEmpty, "slab left with zero visible children at maxTiles=\(maxCap)")
            }
        }
    }

    private func slabNodeIndex(_ layout: TreemapLayout, id: UInt32) -> Int {
        layout.nodes.firstIndex(where: { $0.id == id }) ?? 0
    }
}

