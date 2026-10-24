import Foundation

enum MCPFrame: Sendable, Equatable {
    case line(Data)
    case oversized
}

struct MCPLineFramer: Sendable {
    private let maxLineBytes: Int
    private var buffer = Data()
    private var discarding = false

    init(maxLineBytes: Int = 1_048_576) {
        self.maxLineBytes = max(0, maxLineBytes)
    }

    mutating func append(_ chunk: Data) -> [MCPFrame] {
        var frames: [MCPFrame] = []
        var segmentStart = chunk.startIndex
        while let newline = chunk[segmentStart...].firstIndex(of: 0x0A) {
            self.appendSegment(chunk[segmentStart..<newline], frames: &frames)
            if self.discarding {
                self.discarding = false
            } else {
                self.deliverLine(frames: &frames)
            }
            segmentStart = chunk.index(after: newline)
        }
        self.appendSegment(chunk[segmentStart...], frames: &frames)
        return frames
    }

    mutating func finish() -> [MCPFrame] {
        var frames: [MCPFrame] = []
        if self.discarding {
            self.discarding = false
        } else {
            self.deliverLine(frames: &frames)
        }
        return frames
    }

    private mutating func appendSegment(_ segment: Data, frames: inout [MCPFrame]) {
        guard !self.discarding, !segment.isEmpty else { return }
        // Keep at most one extra CR until LF or EOF confirms it is the terminator, not payload.
        // Reject oversized segments before copying, including any byte after that provisional CR.
        let remaining = self.maxLineBytes - self.buffer.count
        guard segment.count <= remaining || (segment.last == 0x0D && segment.count - 1 == remaining) else {
            self.buffer.removeAll(keepingCapacity: true)
            self.discarding = true
            frames.append(.oversized)
            return
        }
        self.buffer.append(segment)
    }

    private mutating func deliverLine(frames: inout [MCPFrame]) {
        if self.buffer.last == 0x0D { self.buffer.removeLast() }
        if !self.buffer.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }) {
            frames.append(.line(self.buffer))
        }
        self.buffer.removeAll(keepingCapacity: true)
    }
}
