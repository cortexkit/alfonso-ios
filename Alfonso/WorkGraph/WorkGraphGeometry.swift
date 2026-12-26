import CoreGraphics
import Foundation

/// Drawing coordinates without view or actor state, shared by the canvas and
/// its geometry checks. Header bands move cards and their dependency links together.
enum WorkGraphGeometry {
    static let cardWidth: CGFloat = 178
    static let cardHeight: CGFloat = 92
    static let columnGap: CGFloat = 18
    static let layerGap: CGFloat = 40
    static let groupHeaderHeight: CGFloat = 28
    static let tileSide: CGFloat = 1024

    static func headerLayers(_ layout: WorkGraphLayout) -> Set<Int> {
        Set(layout.groups.map(\.firstLayer))
    }

    static func origin(of position: WorkGraphLayout.Position, in layout: WorkGraphLayout) -> CGPoint {
        CGPoint(x: CGFloat(position.x) * (cardWidth + columnGap) + (layout.groups.isEmpty ? 0 : 10),
                y: CGFloat(position.layer) * (cardHeight + layerGap)
                    + CGFloat(headerLayers(layout).filter { $0 <= position.layer }.count) * groupHeaderHeight)
    }

    static func frame(of group: WorkGraphGroupRegion, in layout: WorkGraphLayout) -> CGRect {
        let first = origin(of: .init(layer: group.firstLayer, x: group.minX), in: layout)
        let last = origin(of: .init(layer: group.lastLayer, x: group.maxX), in: layout)
        let origin = CGPoint(x: first.x - 8, y: first.y - groupHeaderHeight)
        let width: CGFloat = last.x - first.x + cardWidth + 16
        let height: CGFloat = last.y - first.y + cardHeight + groupHeaderHeight + 8
        return CGRect(origin: origin, size: CGSize(width: width, height: height))
    }
}

/// Indexes curves by the tiles they cross, including tiles containing neither
/// endpoint. Empty tiles don't need a drawing surface.
struct WorkGraphDrawing: Sendable {
    struct Link: Sendable {
        let from: CGPoint
        let to: CGPoint
        let bend: CGFloat
        let dashed: Bool
    }

    struct Tile: Identifiable, Sendable {
        let id: Int
        let frame: CGRect
        let links: [Link]
    }

    let layout: WorkGraphLayout
    let origins: [String: CGPoint]
    let tiles: [Tile]
    let size: CGSize
    let stepByID: [String: WorkGraphNode]

    init(layout: WorkGraphLayout, steps: [WorkGraphNode] = []) {
        self.layout = layout
        stepByID = Dictionary(steps.map { ($0.id, $0) }, uniquingKeysWith: { _, later in later })
        let side = WorkGraphGeometry.tileSide
        let cardWidth = WorkGraphGeometry.cardWidth
        let cardHeight = WorkGraphGeometry.cardHeight
        let headers = WorkGraphGeometry.headerLayers(layout)
        var headerCount: CGFloat = 0
        let yByLayer = layout.layers.indices.map { layer in
            if headers.contains(layer) { headerCount += 1 }
            return CGFloat(layer) * (cardHeight + WorkGraphGeometry.layerGap)
                + headerCount * WorkGraphGeometry.groupHeaderHeight
        }
        let groupX: CGFloat = layout.groups.isEmpty ? 0 : 10
        let origins = layout.positions.mapValues { position in
            CGPoint(x: position.x * (cardWidth + WorkGraphGeometry.columnGap) + groupX,
                    y: yByLayer[position.layer])
        }
        self.origins = origins
        let size = CGSize(width: layout.width * (cardWidth + WorkGraphGeometry.columnGap) + cardWidth + groupX * 2,
                          height: (yByLayer.last ?? 0) + cardHeight + (layout.groups.isEmpty ? 0 : 8))
        self.size = size
        let columns = Int(ceil(size.width / side))
        let rows = Int(ceil(size.height / side))
        var links: [Int: [Link]] = [:]
        func index(_ edge: WorkGraphLayout.Edge, dashed: Bool) {
            guard let start = origins[edge.parent], let end = origins[edge.child] else { return }
            let from = CGPoint(x: start.x + cardWidth / 2, y: start.y + cardHeight)
            let to = CGPoint(x: end.x + cardWidth / 2, y: end.y)
            let bend = max(abs(to.y - from.y) / 2, 16)
            let link = Link(from: from, to: to, bend: bend, dashed: dashed)
            // A cubic curve stays inside the bounds of its control points.
            let left = max(0, Int(floor((min(from.x, to.x) - 1) / side)))
            let right = min(columns - 1, Int(floor((max(from.x, to.x) + 1) / side)))
            let top = max(0, Int(floor((min(from.y, to.y - bend) - 1) / side)))
            let bottom = min(rows - 1, Int(floor((max(from.y + bend, to.y) + 1) / side)))
            guard left <= right, top <= bottom else { return }
            for row in top...bottom {
                for column in left...right { links[row * columns + column, default: []].append(link) }
            }
        }
        for edge in layout.edges { index(edge, dashed: false) }
        for edge in layout.brokenEdges { index(edge, dashed: true) }
        tiles = links.keys.sorted().map { id in
            let x = CGFloat(id % columns) * side
            let y = CGFloat(id / columns) * side
            let origin = CGPoint(x: x, y: y)
            let tileSize = CGSize(width: min(side, size.width - x), height: min(side, size.height - y))
            return Tile(id: id, frame: CGRect(origin: origin, size: tileSize), links: links[id] ?? [])
        }
    }
}
