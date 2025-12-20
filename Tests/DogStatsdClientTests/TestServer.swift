//===----------------------------------------------------------------------===//
//
// This source file is part of the swift-dogstatsd-client open source project
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//

import NIO
import NIOConcurrencyHelpers

final class TestServer: @unchecked Sendable {
    let host: String
    let port: Int
    let eventLoopGroup: EventLoopGroup

    private let lock = NIOLock()
    private var delegate: ((SocketAddress, String) -> Void)?

    init(host: String, port: Int) {
        self.host = host
        self.port = port
        self.eventLoopGroup = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    }

    func connect() -> EventLoopFuture<Void> {
        let bootstrap = DatagramBootstrap(group: self.eventLoopGroup)
            .channelOption(ChannelOptions.socket(SocketOptionLevel(SOL_SOCKET), SO_REUSEADDR), value: 1)
            .channelInitializer { channel in
                channel.pipeline.addHandler(Aggregator(delegate: { self.store(address: $0, value: $1) }))
            }

        return bootstrap.bind(host: self.host, port: self.port).map { _ in () }
    }

    func shutdown() throws {
        try self.eventLoopGroup.syncShutdownGracefully()
    }

    func onData(_ delegate: @escaping (SocketAddress, String) -> Void) {
        self.lock.withLock {
            self.delegate = delegate
        }
    }

    private func store(address: SocketAddress, value: String) {
        if let delegate = self.lock.withLock({ self.delegate }) {
            delegate(address, value)
        }
    }

    final class Aggregator: ChannelInboundHandler, Sendable {
        typealias InboundIn = AddressedEnvelope<ByteBuffer>

        let delegate: @Sendable (SocketAddress, String) -> Void

        init(delegate: @escaping @Sendable (SocketAddress, String) -> Void) {
            self.delegate = delegate
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let envelope = self.unwrapInboundIn(data)
            let string = String(
                bytes: envelope.data.getBytes(at: envelope.data.readerIndex, length: envelope.data.readableBytes)!,
                encoding: .utf8
            ) ?? ""
            self.delegate(envelope.remoteAddress, string)
        }
    }
}
