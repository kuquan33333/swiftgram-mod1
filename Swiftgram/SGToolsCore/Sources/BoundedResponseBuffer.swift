import Foundation

/// One response per instance, consumed on a serial delegate queue.
/// Once rejected, discard accumulated bytes and never return a partial body.
public struct BoundedResponseBuffer {
    private let maximumBytes: Int
    private var bytes = Data()
    public private(set) var rejected = false

    public init(maximumBytes: Int) {
        self.maximumBytes = max(0, maximumBytes)
    }

    public mutating func accept(statusCode: Int, expectedBytes: Int64) -> Bool {
        guard !rejected, (200...299).contains(statusCode), expectedBytes <= Int64(maximumBytes) else {
            reject()
            return false
        }
        return true
    }

    public mutating func append(_ chunk: Data) -> Bool {
        guard !rejected, chunk.count <= maximumBytes - bytes.count else {
            reject()
            return false
        }
        bytes.append(chunk)
        return true
    }

    public mutating func reject() {
        rejected = true
        bytes = Data()
    }

    public func completedBody() -> Data? { rejected ? nil : bytes }
}
