//===----------------------------------------------------------------------===//
//
// This source file is part of the swift-dogstatsd-client open source project
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//

import CoreMetrics
import NIO
import NIOConcurrencyHelpers
import StatsdClient

/// DogStatsD backend for SwiftMetrics, built on top of `StatsdUDPTransport`.
public final class DogStatsdClient: MetricsFactory, @unchecked Sendable {
    public typealias EventLoopGroupProvider = StatsdUDPTransport.EventLoopGroupProvider
    public typealias MetricNameSanitizer = StatsdClient.MetricNameSanitizer
    public typealias TagSanitizer = @Sendable (String) -> String

    /// Default implementation for sanitizing tag keys and values.
    public static let defaultTagSanitizer: TagSanitizer = { value in
        let illegalCharacters: Set<Character> = [",", "|", ":"]
        guard value.contains(where: { illegalCharacters.contains($0) }) else {
            return value
        }
        return String(value.map { illegalCharacters.contains($0) ? "_" : $0 })
    }

    public static let defaultMetricNameSanitizer: MetricNameSanitizer = StatsdClient.defaultMetricNameSanitizer

    private let transport: StatsdUDPTransport
    private let metricNameSanitizer: MetricNameSanitizer
    private let tagSanitizer: TagSanitizer
    private let defaultTags: [DogStatsdTag]
    private let containerID: String?

    private var counters = [String: CounterHandler]()  // protected by a lock
    private var meters = [String: MeterHandler]()  // protected by a lock
    private var recorders = [String: RecorderHandler]()  // protected by a lock
    private var timers = [String: TimerHandler]()  // protected by a lock
    private let lock = NIOLock()

    public init(
        eventLoopGroupProvider: EventLoopGroupProvider = .createNew,
        host: String,
        port: Int,
        metricNameSanitizer: @escaping MetricNameSanitizer = DogStatsdClient.defaultMetricNameSanitizer,
        tagSanitizer: @escaping TagSanitizer = DogStatsdClient.defaultTagSanitizer,
        defaultTags: [(String, String)] = [],
        containerID: String? = nil
    ) throws {
        self.metricNameSanitizer = metricNameSanitizer
        self.tagSanitizer = tagSanitizer
        self.defaultTags = defaultTags.map { DogStatsdTag(key: tagSanitizer($0.0), value: tagSanitizer($0.1)) }
        self.containerID = containerID.map(tagSanitizer)
        self.transport = try StatsdUDPTransport(
            eventLoopGroupProvider: eventLoopGroupProvider,
            host: host,
            port: port
        )
    }

    public init(
        transport: StatsdUDPTransport,
        metricNameSanitizer: @escaping MetricNameSanitizer = DogStatsdClient.defaultMetricNameSanitizer,
        tagSanitizer: @escaping TagSanitizer = DogStatsdClient.defaultTagSanitizer,
        defaultTags: [(String, String)] = [],
        containerID: String? = nil
    ) {
        self.metricNameSanitizer = metricNameSanitizer
        self.tagSanitizer = tagSanitizer
        self.defaultTags = defaultTags.map { DogStatsdTag(key: tagSanitizer($0.0), value: tagSanitizer($0.1)) }
        self.containerID = containerID.map(tagSanitizer)
        self.transport = transport
    }

    @preconcurrency
    public func shutdown(_ callback: @Sendable @escaping (Error?) -> Void) {
        self.transport.shutdown(callback)
    }

    // MARK: - SwiftMetric.MetricsFactory implementation

    public func makeCounter(label: String, dimensions: [(String, String)]) -> CounterHandler {
        let maker = { (label: String, dimensions: [(String, String)]) -> CounterHandler in
            DogStatsdCounter(
                label: label,
                dimensions: dimensions,
                metricNameSanitizer: self.metricNameSanitizer,
                tagSanitizer: self.tagSanitizer,
                defaultTags: self.defaultTags,
                containerID: self.containerID,
                transport: self.transport
            )
        }
        return self.lock.withLock {
            self.make(label: label, dimensions: dimensions, registry: &self.counters, maker: maker)
        }
    }

    public func makeMeter(label: String, dimensions: [(String, String)]) -> MeterHandler {
        let maker = { (label: String, dimensions: [(String, String)]) -> MeterHandler in
            DogStatsdMeter(
                label: label,
                dimensions: dimensions,
                metricNameSanitizer: self.metricNameSanitizer,
                tagSanitizer: self.tagSanitizer,
                defaultTags: self.defaultTags,
                containerID: self.containerID,
                transport: self.transport
            )
        }
        return self.lock.withLock {
            self.make(label: label, dimensions: dimensions, registry: &self.meters, maker: maker)
        }
    }

    public func makeRecorder(label: String, dimensions: [(String, String)], aggregate: Bool) -> RecorderHandler {
        let maker = { (label: String, dimensions: [(String, String)]) -> RecorderHandler in
            DogStatsdRecorder(
                label: label,
                dimensions: dimensions,
                aggregate: aggregate,
                metricNameSanitizer: self.metricNameSanitizer,
                tagSanitizer: self.tagSanitizer,
                defaultTags: self.defaultTags,
                containerID: self.containerID,
                transport: self.transport
            )
        }
        return self.lock.withLock {
            self.make(label: label, dimensions: dimensions, registry: &self.recorders, maker: maker)
        }
    }

    public func makeTimer(label: String, dimensions: [(String, String)]) -> TimerHandler {
        let maker = { (label: String, dimensions: [(String, String)]) -> TimerHandler in
            DogStatsdTimer(
                label: label,
                dimensions: dimensions,
                metricNameSanitizer: self.metricNameSanitizer,
                tagSanitizer: self.tagSanitizer,
                defaultTags: self.defaultTags,
                containerID: self.containerID,
                transport: self.transport
            )
        }
        return self.lock.withLock {
            self.make(label: label, dimensions: dimensions, registry: &self.timers, maker: maker)
        }
    }

    public func destroyCounter(_ handler: CounterHandler) {
        if let counter = handler as? DogStatsdCounter {
            self.lock.withLockVoid {
                self.counters.removeValue(forKey: counter.id)
            }
        }
    }

    public func destroyMeter(_ handler: MeterHandler) {
        if let meter = handler as? DogStatsdMeter {
            self.lock.withLockVoid {
                self.meters.removeValue(forKey: meter.id)
            }
        }
    }

    public func destroyRecorder(_ handler: RecorderHandler) {
        if let recorder = handler as? DogStatsdRecorder {
            self.lock.withLockVoid {
                self.recorders.removeValue(forKey: recorder.id)
            }
        }
    }

    public func destroyTimer(_ handler: TimerHandler) {
        if let timer = handler as? DogStatsdTimer {
            self.lock.withLockVoid {
                self.timers.removeValue(forKey: timer.id)
            }
        }
    }

    // MARK: - DogStatsD extensions

    @discardableResult
    public func emit(
        _ name: String,
        value: Int64,
        type: DogStatsdMetricType,
        tags: [(String, String)] = [],
        sampleRate: Double? = nil,
        timestamp: UInt64? = nil,
        containerID: String? = nil
    ) -> EventLoopFuture<Void> {
        let payload = self.payload(
            name: name,
            value: MetricValue.string(from: value),
            type: type,
            tags: tags,
            sampleRate: sampleRate,
            timestamp: timestamp,
            containerID: containerID
        )
        return self.transport.send(payload.encoded)
    }

    @discardableResult
    public func emit(
        _ name: String,
        value: Double,
        type: DogStatsdMetricType,
        tags: [(String, String)] = [],
        sampleRate: Double? = nil,
        timestamp: UInt64? = nil,
        containerID: String? = nil
    ) -> EventLoopFuture<Void> {
        let payload = self.payload(
            name: name,
            value: MetricValue.string(from: value),
            type: type,
            tags: tags,
            sampleRate: sampleRate,
            timestamp: timestamp,
            containerID: containerID
        )
        return self.transport.send(payload.encoded)
    }

    private func payload(
        name: String,
        value: String,
        type: DogStatsdMetricType,
        tags: [(String, String)],
        sampleRate: Double?,
        timestamp: UInt64?,
        containerID: String?
    ) -> DogStatsdPayload {
        let metricName = self.metricNameSanitizer(name)
        let metricTags = self.defaultTags + tags.map { DogStatsdTag(key: self.tagSanitizer($0.0), value: self.tagSanitizer($0.1)) }
        let containerID = (containerID ?? self.containerID).map(self.tagSanitizer)
        return DogStatsdPayload(
            name: metricName,
            value: value,
            type: type,
            tags: metricTags,
            sampleRate: sampleRate,
            containerID: containerID,
            timestamp: timestamp
        )
    }

    private func make<Item>(
        label: String,
        dimensions: [(String, String)],
        registry: inout [String: Item],
        maker: (String, [(String, String)]) -> Item
    ) -> Item {
        let id = DogStatsdUtils.id(label: label, dimensions: dimensions, sanitizer: self.metricNameSanitizer)
        if let item = registry[id] {
            return item
        }
        let item = maker(label, dimensions)
        registry[id] = item
        return item
    }
}

public enum DogStatsdMetricType: String {
    case gauge = "g"
    case counter = "c"
    case timer = "ms"
    case histogram = "h"
    case meter = "m"
    case distribution = "d"
    case set = "s"
}

internal struct DogStatsdTag: Equatable {
    let key: String?
    let value: String
}

internal struct DogStatsdPayload: Equatable {
    let name: String
    let value: String
    let type: DogStatsdMetricType
    let tags: [DogStatsdTag]
    let sampleRate: Double?
    let containerID: String?
    let timestamp: UInt64?

    var encoded: String {
        var output = "\(self.name):\(self.value)|\(self.type.rawValue)"

        if let sampleRate = self.sampleRate {
            output += "|@" + String(sampleRate)
        }

        if !self.tags.isEmpty {
            output += "|#"
            for (index, tag) in self.tags.enumerated() {
                if index > 0 {
                    output += ","
                }
                if let key = tag.key {
                    output += key
                    output += ":"
                }
                output += tag.value
            }
        }

        if let containerID = self.containerID {
            output += "|c:" + containerID
        }

        if let timestamp = self.timestamp {
            output += "|T" + String(timestamp)
        }

        return output
    }
}

private enum MetricValue {
    static func string(from value: Int64) -> String {
        String(value)
    }

    static func string(from value: Double) -> String {
        if value.rounded(.towardZero) != value {
            return String(value)
        } else if value >= Double(Int64.max) {
            return String(Int64.max)
        } else if value <= Double(Int64.min) {
            return String(Int64.min)
        } else {
            return String(Int64(value))
        }
    }
}

private enum DogStatsdUtils {
    static func id(
        label: String,
        dimensions: [(String, String)],
        sanitizer sanitize: DogStatsdClient.MetricNameSanitizer
    ) -> String {
        if dimensions.isEmpty {
            return sanitize(label)
        } else {
            let labelWithDimensions = dimensions.reduce(label) { a, b in "\(a).\(b.0).\(b.1)" }
            return sanitize(labelWithDimensions)
        }
    }
}

private struct DogStatsdMetricSender {
    let name: String
    let tags: [DogStatsdTag]
    let containerID: String?
    let transport: StatsdUDPTransport

    func send(value: Int64, type: DogStatsdMetricType) {
        let payload = DogStatsdPayload(
            name: self.name,
            value: MetricValue.string(from: value),
            type: type,
            tags: self.tags,
            sampleRate: nil,
            containerID: self.containerID,
            timestamp: nil
        )
        _ = self.transport.send(payload.encoded)
    }

    func send(value: Double, type: DogStatsdMetricType) {
        let payload = DogStatsdPayload(
            name: self.name,
            value: MetricValue.string(from: value),
            type: type,
            tags: self.tags,
            sampleRate: nil,
            containerID: self.containerID,
            timestamp: nil
        )
        _ = self.transport.send(payload.encoded)
    }
}

private final class DogStatsdCounter: CounterHandler, Equatable, @unchecked Sendable {
    let id: String
    let sender: DogStatsdMetricSender
    private let lock = NIOLock()
    private var value: Int64 = 0

    init(
        label: String,
        dimensions: [(String, String)],
        metricNameSanitizer: DogStatsdClient.MetricNameSanitizer,
        tagSanitizer: DogStatsdClient.TagSanitizer,
        defaultTags: [DogStatsdTag],
        containerID: String?,
        transport: StatsdUDPTransport
    ) {
        self.id = DogStatsdUtils.id(label: label, dimensions: dimensions, sanitizer: metricNameSanitizer)
        let name = metricNameSanitizer(label)
        let tags = dogStatsdTags(dimensions: dimensions, tagSanitizer: tagSanitizer, defaultTags: defaultTags)
        self.sender = DogStatsdMetricSender(name: name, tags: tags, containerID: containerID, transport: transport)
    }

    public func increment(by amount: Int64) {
        self.lock.withLockVoid {
            guard self.value != Int64.max else {
                return  // already at max
            }
            let newValue = self.value.addingReportingOverflow(amount)
            self.value = newValue.overflow ? Int64.max : newValue.partialValue
        }
        self.sender.send(value: amount, type: .counter)
    }

    public func reset() {
        let delta = self.lock.withLock {
            let current = self.value
            self.value = 0
            return current
        }
        self.sender.send(value: -delta, type: .counter)
    }

    public static func == (lhs: DogStatsdCounter, rhs: DogStatsdCounter) -> Bool {
        lhs.id == rhs.id
    }
}

private final class DogStatsdMeter: MeterHandler, Equatable, @unchecked Sendable {
    private static let minValue = Double(0)
    private static let maxValue = Double(Int64.max)

    let id: String
    let sender: DogStatsdMetricSender
    private let lock = NIOLock()
    private var value: Double = 0

    init(
        label: String,
        dimensions: [(String, String)],
        metricNameSanitizer: DogStatsdClient.MetricNameSanitizer,
        tagSanitizer: DogStatsdClient.TagSanitizer,
        defaultTags: [DogStatsdTag],
        containerID: String?,
        transport: StatsdUDPTransport
    ) {
        self.id = DogStatsdUtils.id(label: label, dimensions: dimensions, sanitizer: metricNameSanitizer)
        let name = metricNameSanitizer(label)
        let tags = dogStatsdTags(dimensions: dimensions, tagSanitizer: tagSanitizer, defaultTags: defaultTags)
        self.sender = DogStatsdMetricSender(name: name, tags: tags, containerID: containerID, transport: transport)
    }

    func set(_ value: Int64) {
        self.set(Double(value))
    }

    func set(_ value: Double) {
        let clamped = Swift.min(DogStatsdMeter.maxValue, Swift.max(DogStatsdMeter.minValue, value))
        self.lock.withLockVoid {
            self.value = clamped
        }
        self.sender.send(value: clamped, type: .gauge)
    }

    func increment(by amount: Double) {
        let updated = self.lock.withLock {
            let newValue = Swift.min(self.value + amount, DogStatsdMeter.maxValue)
            self.value = newValue
            return newValue
        }
        self.sender.send(value: updated, type: .gauge)
    }

    func decrement(by amount: Double) {
        let updated = self.lock.withLock {
            let newValue = Swift.max(self.value - amount, DogStatsdMeter.minValue)
            self.value = newValue
            return newValue
        }
        self.sender.send(value: updated, type: .gauge)
    }

    public static func == (lhs: DogStatsdMeter, rhs: DogStatsdMeter) -> Bool {
        lhs.id == rhs.id
    }
}

private final class DogStatsdRecorder: RecorderHandler, Equatable {
    let id: String
    let aggregate: Bool
    let sender: DogStatsdMetricSender

    init(
        label: String,
        dimensions: [(String, String)],
        aggregate: Bool,
        metricNameSanitizer: DogStatsdClient.MetricNameSanitizer,
        tagSanitizer: DogStatsdClient.TagSanitizer,
        defaultTags: [DogStatsdTag],
        containerID: String?,
        transport: StatsdUDPTransport
    ) {
        self.id = DogStatsdUtils.id(label: label, dimensions: dimensions, sanitizer: metricNameSanitizer)
        self.aggregate = aggregate
        let name = metricNameSanitizer(label)
        let tags = dogStatsdTags(dimensions: dimensions, tagSanitizer: tagSanitizer, defaultTags: defaultTags)
        self.sender = DogStatsdMetricSender(name: name, tags: tags, containerID: containerID, transport: transport)
    }

    func record(_ value: Int64) {
        let type: DogStatsdMetricType = self.aggregate ? .histogram : .gauge
        self.sender.send(value: Swift.max(0, value), type: type)
    }

    func record(_ value: Double) {
        let type: DogStatsdMetricType = self.aggregate ? .histogram : .gauge
        self.sender.send(value: Swift.max(0, value), type: type)
    }

    public static func == (lhs: DogStatsdRecorder, rhs: DogStatsdRecorder) -> Bool {
        lhs.id == rhs.id
    }
}

private final class DogStatsdTimer: TimerHandler, Equatable {
    let id: String
    let sender: DogStatsdMetricSender

    init(
        label: String,
        dimensions: [(String, String)],
        metricNameSanitizer: DogStatsdClient.MetricNameSanitizer,
        tagSanitizer: DogStatsdClient.TagSanitizer,
        defaultTags: [DogStatsdTag],
        containerID: String?,
        transport: StatsdUDPTransport
    ) {
        self.id = DogStatsdUtils.id(label: label, dimensions: dimensions, sanitizer: metricNameSanitizer)
        let name = metricNameSanitizer(label)
        let tags = dogStatsdTags(dimensions: dimensions, tagSanitizer: tagSanitizer, defaultTags: defaultTags)
        self.sender = DogStatsdMetricSender(name: name, tags: tags, containerID: containerID, transport: transport)
    }

    public func recordNanoseconds(_ duration: Int64) {
        let value = Swift.max(0.0, Double(duration) / 1_000_000.0)
        self.sender.send(value: value, type: .timer)
    }

    public static func == (lhs: DogStatsdTimer, rhs: DogStatsdTimer) -> Bool {
        lhs.id == rhs.id
    }
}

private func dogStatsdTags(
    dimensions: [(String, String)],
    tagSanitizer: DogStatsdClient.TagSanitizer,
    defaultTags: [DogStatsdTag]
) -> [DogStatsdTag] {
    var tags = defaultTags
    tags.reserveCapacity(defaultTags.count + dimensions.count)
    for (key, value) in dimensions {
        tags.append(DogStatsdTag(key: tagSanitizer(key), value: tagSanitizer(value)))
    }
    return tags
}
