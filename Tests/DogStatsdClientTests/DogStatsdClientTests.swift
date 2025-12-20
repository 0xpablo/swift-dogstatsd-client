//===----------------------------------------------------------------------===//
//
// This source file is part of the swift-dogstatsd-client open source project
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//

import CoreMetrics
import Dispatch
import Testing

@testable import DogStatsdClient

@Suite
struct DogStatsdClientTests {
    @Test
    func payloadEncodingWithTags() {
        let payload = DogStatsdPayload(
            name: "requests",
            value: "3",
            type: .counter,
            tags: [
                DogStatsdTag(key: "env", value: "prod"),
                DogStatsdTag(key: "service", value: "api"),
            ],
            sampleRate: nil,
            containerID: "container-123",
            timestamp: nil
        )

        #expect(
            payload.encoded == "requests:3|c|#env:prod,service:api|c:container-123"
        )
    }

    @Test
    func payloadEncodingWithSampleRateAndTimestamp() {
        let payload = DogStatsdPayload(
            name: "latency",
            value: "42",
            type: .histogram,
            tags: [DogStatsdTag(key: "unit", value: "ms")],
            sampleRate: 0.5,
            containerID: nil,
            timestamp: 12345
        )

        #expect(
            payload.encoded == "latency:42|h|@0.5|#unit:ms|T12345"
        )
    }

    @Test
    func tagSanitizer() {
        let sanitized = DogStatsdClient.defaultTagSanitizer("role,team:api|core")
        #expect(sanitized == "role_team_api_core")
    }

    @Test
    func counterSendsDogStatsdPayload() {
        let server = TestServer(host: "127.0.0.1", port: 9996)
        #expect(throws: Never.self) {
            try server.connect().wait()
        }
        defer { #expect(throws: Never.self) { try server.shutdown() } }

        let client = try! DogStatsdClient(
            host: "127.0.0.1",
            port: 9996,
            defaultTags: [("env", "prod")],
            containerID: "container-123"
        )
        defer { shutdown(client) }

        let semaphore = DispatchSemaphore(value: 0)
        var received: String?
        server.onData { _, data in
            received = data
            semaphore.signal()
        }

        let counter = Counter(
            label: "requests",
            dimensions: [("service", "api"), ("region", "us-east-1")],
            factory: client
        )
        counter.increment(by: 3)

        #expect(semaphore.wait(timeout: .now() + .seconds(1)) == .success)
        #expect(received == "requests:3|c|#env:prod,service:api,region:us-east-1|c:container-123")
    }

    @Test
    func emitSendsDogStatsdPayload() {
        let server = TestServer(host: "127.0.0.1", port: 9995)
        #expect(throws: Never.self) {
            try server.connect().wait()
        }
        defer { #expect(throws: Never.self) { try server.shutdown() } }

        let client = try! DogStatsdClient(host: "127.0.0.1", port: 9995)
        defer { shutdown(client) }

        let semaphore = DispatchSemaphore(value: 0)
        var received: String?
        server.onData { _, data in
            received = data
            semaphore.signal()
        }

        _ = client.emit(
            "latency",
            value: Int64(42),
            type: .histogram,
            tags: [("unit", "ms")],
            sampleRate: 0.5,
            timestamp: 12345
        )

        #expect(semaphore.wait(timeout: .now() + .seconds(1)) == .success)
        #expect(received == "latency:42|h|@0.5|#unit:ms|T12345")
    }
}

private func shutdown(_ client: DogStatsdClient) {
    let semaphore = DispatchSemaphore(value: 0)
    client.shutdown { _ in
        semaphore.signal()
    }
    _ = semaphore.wait(timeout: .now() + .seconds(1))
}
