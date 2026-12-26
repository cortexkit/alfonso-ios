import Foundation

/// AVFoundation may ask across a transport boundary or ask again from the
/// middle of a previous response. Keep wire ranges aligned and describe only
/// the intersection to deliver, without assuming how the player buffers.
struct ArtifactResourcePlan: Sendable {
    struct Read: Equatable, Sendable {
        let range: ArtifactByteRange
        let slice: Range<Int>

        func bytes(from data: Data) throws -> Data {
            guard data.count == range.length else {
                throw ArtifactReadError.shortRange(
                    offset: range.offset, expected: range.length, actual: data.count)
            }
            return data.subdata(in: slice)
        }
    }

    let stat: ArtifactStat

    init(stat: ArtifactStat) throws {
        // A growing video can change underneath the player's seeks. Only a
        // sealed file has a stable length and stable byte positions.
        try stat.requireSealed()
        self.stat = stat
    }

    func reads(offset: Int, length: Int, toEnd: Bool = false) throws -> [Read] {
        guard offset >= 0, length >= 0 else { throw ArtifactReadError.invalidRange }
        guard offset < stat.size, toEnd || length > 0 else { return [] }
        let end = toEnd ? stat.size : offset + min(length, stat.size - offset)
        let step = ArtifactRangeReader.maximumRangeLength
        var start = offset / step * step
        var reads: [Read] = []
        while start < end {
            let count = min(step, stat.size - start)
            reads.append(Read(
                range: ArtifactByteRange(offset: start, length: count),
                slice: max(offset - start, 0)..<min(end - start, count)))
            start += count
        }
        return reads
    }

    func reads(requestedOffset: Int64, currentOffset: Int64, requestedLength: Int, toEnd: Bool) throws -> [Read] {
        guard requestedOffset >= 0, requestedLength >= 0,
              let start = Int(exactly: max(requestedOffset, currentOffset)),
              let original = Int(exactly: requestedOffset)
        else { throw ArtifactReadError.invalidRange }
        let consumed = start - original
        guard toEnd || consumed <= requestedLength else { throw ArtifactReadError.invalidRange }
        return try reads(offset: start, length: max(0, requestedLength - consumed), toEnd: toEnd)
    }
}
