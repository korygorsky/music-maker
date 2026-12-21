// A Swift value as JSON with its keys in the order it encodes them. JSONEncoder doesn't keep key order, so a test
// can't see it through json(_:). Key order matters to the app all the same: LumoraIntent sends songs to Claude
// as JSON in this order, and it must read as the web app's JSON.stringify writes it, which is zod's schema order.

import Foundation
@testable import LumoraCore

func orderedJSON<T: Encodable>(_ value: T) -> JSONValue {
    let root = Node()
    do {
        try root.set(value)
    } catch {
        fatalError("can't encode \(value): \(error)")
    }
    return root.value
}

/// A value being written: a leaf, or an object or array whose members fill in as encoding goes.
private final class Node {
    enum Content {
        case leaf(JSONValue)
        case object([(key: String, node: Node)])
        case array([Node])
    }

    var content = Content.leaf(.null)

    var value: JSONValue {
        switch content {
        case .leaf(let value): value
        case .object(let members): .object(members.map { JSONMember($0.key, $0.node.value) })
        case .array(let items): .array(items.map(\.value))
        }
    }

    func member(_ key: String) -> Node {
        var members: [(key: String, node: Node)] = []
        if case .object(let existing) = content { members = existing }
        if let found = members.first(where: { $0.key == key }) { return found.node }
        let node = Node()
        members.append((key, node))
        content = .object(members)
        return node
    }

    func append() -> Node {
        var items: [Node] = []
        if case .array(let existing) = content { items = existing }
        let node = Node()
        items.append(node)
        content = .array(items)
        return node
    }

    func set<T: Encodable>(_ value: T) throws {
        switch value {
        case let v as String: content = .leaf(.string(v))
        case let v as Bool: content = .leaf(.bool(v))
        // Numbers become leaves here: left to encode themselves, they'd call back and never return.
        case let v as any BinaryFloatingPoint: content = .leaf(.number(Double(v)))
        case let v as any BinaryInteger: content = .leaf(.number(Double(v)))
        default: try value.encode(to: NodeEncoder(node: self))
        }
    }
}

private struct NodeEncoder: Encoder {
    let node: Node
    var codingPath: [any CodingKey] = []
    var userInfo: [CodingUserInfoKey: Any] = [:]

    func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> {
        if case .object = node.content {} else { node.content = .object([]) }
        return KeyedEncodingContainer(Keyed(node: node))
    }

    func unkeyedContainer() -> any UnkeyedEncodingContainer {
        if case .array = node.content {} else { node.content = .array([]) }
        return Unkeyed(node: node)
    }

    func singleValueContainer() -> any SingleValueEncodingContainer { Single(node: node) }
}

private struct Keyed<Key: CodingKey>: KeyedEncodingContainerProtocol {
    let node: Node
    var codingPath: [any CodingKey] = []

    mutating func encodeNil(forKey key: Key) throws { node.member(key.stringValue).content = .leaf(.null) }
    mutating func encode<T: Encodable>(_ value: T, forKey key: Key) throws { try node.member(key.stringValue).set(value) }

    mutating func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type, forKey key: Key) -> KeyedEncodingContainer<NestedKey> {
        NodeEncoder(node: node.member(key.stringValue)).container(keyedBy: type)
    }

    mutating func nestedUnkeyedContainer(forKey key: Key) -> any UnkeyedEncodingContainer {
        NodeEncoder(node: node.member(key.stringValue)).unkeyedContainer()
    }

    mutating func superEncoder() -> any Encoder { NodeEncoder(node: node.member("super")) }
    mutating func superEncoder(forKey key: Key) -> any Encoder { NodeEncoder(node: node.member(key.stringValue)) }
}

private struct Unkeyed: UnkeyedEncodingContainer {
    let node: Node
    var codingPath: [any CodingKey] = []

    var count: Int {
        if case .array(let items) = node.content { items.count } else { 0 }
    }

    mutating func encodeNil() throws { node.append().content = .leaf(.null) }
    mutating func encode<T: Encodable>(_ value: T) throws { try node.append().set(value) }

    mutating func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type) -> KeyedEncodingContainer<NestedKey> {
        NodeEncoder(node: node.append()).container(keyedBy: type)
    }

    mutating func nestedUnkeyedContainer() -> any UnkeyedEncodingContainer { NodeEncoder(node: node.append()).unkeyedContainer() }
    mutating func superEncoder() -> any Encoder { NodeEncoder(node: node.append()) }
}

private struct Single: SingleValueEncodingContainer {
    let node: Node
    var codingPath: [any CodingKey] = []

    mutating func encodeNil() throws { node.content = .leaf(.null) }
    mutating func encode<T: Encodable>(_ value: T) throws { try node.set(value) }
}
