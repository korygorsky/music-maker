// Encodable values as LumoraCore's JSONValue, keys in the order the types encode them. JSONEncoder doesn't keep
// key order, and the message Claude gets should read the same way every time: the song first, the new sentence
// last, as the web app's JSON.stringify writes it.

import Foundation
import LumoraCore

enum OrderedJSON {
    static func encode<T: Encodable>(_ value: T) throws -> JSONValue {
        let root = Slot()
        try value.encode(to: Writer(slot: root, codingPath: []))
        return root.value
    }
}

/// A value being written: a leaf, or an object or array whose members are filled in as encoding goes.
private final class Slot {
    enum Content {
        case leaf(JSONValue)
        case object([(key: String, slot: Slot)])
        case array([Slot])
    }

    var content: Content = .leaf(.null)

    var value: JSONValue {
        switch content {
        case .leaf(let value): value
        case .object(let members): .object(members.map { JSONMember($0.key, $0.slot.value) })
        case .array(let items): .array(items.map(\.value))
        }
    }

    func member(_ key: String) -> Slot {
        var members: [(key: String, slot: Slot)] = []
        if case .object(let existing) = content { members = existing }
        if let found = members.first(where: { $0.key == key }) { return found.slot }
        let slot = Slot()
        members.append((key, slot))
        content = .object(members)
        return slot
    }

    func append() -> Slot {
        var items: [Slot] = []
        if case .array(let existing) = content { items = existing }
        let slot = Slot()
        items.append(slot)
        content = .array(items)
        return slot
    }

    func becomeObject() { if case .object = content {} else { content = .object([]) } }
    func becomeArray() { if case .array = content {} else { content = .array([]) } }

    func set<T: Encodable>(_ value: T, codingPath: [any CodingKey]) throws {
        switch value {
        case let v as String: content = .leaf(.string(v))
        case let v as Bool: content = .leaf(.bool(v))
        // Every number type: one left to encode itself would call back here and never return.
        case let v as any BinaryFloatingPoint: content = .leaf(.number(Double(v)))
        case let v as any BinaryInteger: content = .leaf(.number(Double(v)))
        default: try value.encode(to: Writer(slot: self, codingPath: codingPath))
        }
    }
}

private struct Key: CodingKey {
    var stringValue: String
    var intValue: Int?
    init(stringValue: String) { self.stringValue = stringValue }
    init(intValue: Int) {
        stringValue = String(intValue)
        self.intValue = intValue
    }
}

private struct Writer: Encoder {
    let slot: Slot
    let codingPath: [any CodingKey]
    var userInfo: [CodingUserInfoKey: Any] { [:] }

    func container<K: CodingKey>(keyedBy type: K.Type) -> KeyedEncodingContainer<K> {
        slot.becomeObject()
        return KeyedEncodingContainer(Keyed<K>(slot: slot, codingPath: codingPath))
    }

    func unkeyedContainer() -> any UnkeyedEncodingContainer {
        slot.becomeArray()
        return Unkeyed(slot: slot, codingPath: codingPath)
    }

    func singleValueContainer() -> any SingleValueEncodingContainer { Single(slot: slot, codingPath: codingPath) }
}

private struct Keyed<K: CodingKey>: KeyedEncodingContainerProtocol {
    let slot: Slot
    let codingPath: [any CodingKey]

    mutating func encodeNil(forKey key: K) throws { slot.member(key.stringValue).content = .leaf(.null) }
    mutating func encode<T: Encodable>(_ value: T, forKey key: K) throws {
        try slot.member(key.stringValue).set(value, codingPath: codingPath + [key])
    }
    mutating func nestedContainer<N: CodingKey>(keyedBy type: N.Type, forKey key: K) -> KeyedEncodingContainer<N> {
        let child = slot.member(key.stringValue)
        child.becomeObject()
        return KeyedEncodingContainer(Keyed<N>(slot: child, codingPath: codingPath + [key]))
    }
    mutating func nestedUnkeyedContainer(forKey key: K) -> any UnkeyedEncodingContainer {
        let child = slot.member(key.stringValue)
        child.becomeArray()
        return Unkeyed(slot: child, codingPath: codingPath + [key])
    }
    mutating func superEncoder() -> any Encoder { Writer(slot: slot.member("super"), codingPath: codingPath) }
    mutating func superEncoder(forKey key: K) -> any Encoder { Writer(slot: slot.member(key.stringValue), codingPath: codingPath + [key]) }
}

private struct Unkeyed: UnkeyedEncodingContainer {
    let slot: Slot
    let codingPath: [any CodingKey]
    var count: Int {
        if case .array(let items) = slot.content { return items.count }
        return 0
    }

    mutating func encodeNil() throws { slot.append().content = .leaf(.null) }
    mutating func encode<T: Encodable>(_ value: T) throws {
        try slot.append().set(value, codingPath: codingPath + [Key(intValue: count)])
    }
    mutating func nestedContainer<N: CodingKey>(keyedBy type: N.Type) -> KeyedEncodingContainer<N> {
        let child = slot.append()
        child.becomeObject()
        return KeyedEncodingContainer(Keyed<N>(slot: child, codingPath: codingPath))
    }
    mutating func nestedUnkeyedContainer() -> any UnkeyedEncodingContainer {
        let child = slot.append()
        child.becomeArray()
        return Unkeyed(slot: child, codingPath: codingPath)
    }
    mutating func superEncoder() -> any Encoder { Writer(slot: slot.append(), codingPath: codingPath) }
}

private struct Single: SingleValueEncodingContainer {
    let slot: Slot
    let codingPath: [any CodingKey]

    mutating func encodeNil() throws { slot.content = .leaf(.null) }
    mutating func encode<T: Encodable>(_ value: T) throws { try slot.set(value, codingPath: codingPath) }
}
