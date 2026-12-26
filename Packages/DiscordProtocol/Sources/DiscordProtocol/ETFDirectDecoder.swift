import Foundation

/// A raw ETF dispatch payload referencing the `d` term inside a complete
/// decompressed ETF frame. Decoding directly from `data` avoids building a
/// multi-megabyte intermediate `JSONValue` AST for `READY`, `READY_SUPPLEMENTAL`,
/// and `GUILD_CREATE`.
struct ETFDispatchSlice: Sendable, Equatable {
    let data: Data
    let termOffset: Int
}

/// Either a decoded `JSONValue` tree (used for JSON transports, small frames,
/// and tests) or a direct slice into a decompressed ETF frame.
enum GatewayDispatchPayload: Sendable, Equatable {
    case json(JSONValue)
    case etf(ETFDispatchSlice)

    func decode<Value: Decodable>(_ type: Value.Type) throws -> Value {
        switch self {
        case let .json(value):
            try JSONValueDecoder().decode(type, from: value)
        case let .etf(slice):
            try ETFDirectDecoder.decode(type, from: slice)
        }
    }

    func materializedJSONValue() -> JSONValue {
        switch self {
        case let .json(value):
            value
        case let .etf(slice):
            (try? ETFDirectDecoder.materializeJSONValue(from: slice)) ?? .null
        }
    }
}

/// Top-level fields scanned from an ETF Gateway envelope without materializing
/// the `d` term into a `JSONValue` tree.
struct ETFScannedEnvelope: Sendable {
    let op: Int
    let sequence: Int?
    let eventName: String?
    let dataOffset: Int?
    let readySessionID: String?
    let readyResumeGatewayURL: String?
}

/// Direct `Swift.Decoder` over Erlang External Term Format (ETF) bytes.
/// Skips unused map entries in O(bytes) with zero heap allocations and only
/// decodes the fields requested by the target `Decodable` type.
enum ETFDirectDecoder {
    /// Scans and validates an ETF Gateway envelope frame. Returns `nil` only
    /// if the top-level term is not a map; throws `GatewaySessionError.malformedPayload`
    /// on malformed ETF structure or invalid bounds.
    static func scanEnvelope(_ data: Data) throws -> ETFScannedEnvelope {
        try data.withUnsafeBytes { rawBytes in
            let bytes = rawBytes.bindMemory(to: UInt8.self)
            var reader = ETFByteReader(bytes: bytes)
            guard try reader.readByte() == 131 else {
                throw GatewaySessionError.malformedPayload
            }
            guard try reader.readByte() == 116 else { // MAP_EXT
                throw GatewaySessionError.malformedPayload
            }
            let count = try reader.checkedCollectionCount(
                reader.checkedCount(reader.readUInt32()),
                minimumBytesPerElement: 2
            )
            var op: Int?
            var sequence: Int?
            var eventName: String?
            var dataOffset: Int?

            for _ in 0 ..< count {
                let key = try reader.readMapKey(depth: 1)
                let valueOffset = reader.index
                switch key {
                case "op":
                    op = try reader.readExactInt()
                case "s":
                    if try reader.peekIsNil() {
                        try reader.skipTerm(depth: 1)
                        sequence = nil
                    } else {
                        sequence = try reader.readExactInt()
                    }
                case "t":
                    if try reader.peekIsNil() {
                        try reader.skipTerm(depth: 1)
                        eventName = nil
                    } else {
                        eventName = try reader.readStringTerm()
                    }
                case "d":
                    if try reader.peekIsNil() {
                        try reader.skipTerm(depth: 1)
                        dataOffset = nil
                    } else {
                        dataOffset = valueOffset
                        try reader.skipTerm(depth: 1)
                    }
                default:
                    try reader.skipTerm(depth: 1)
                }
            }
            guard reader.isAtEnd, let op else {
                throw GatewaySessionError.malformedPayload
            }

            var readySessionID: String?
            var readyResumeGatewayURL: String?
            if op == 0, eventName == "READY", let dataOffset {
                var readyReader = ETFByteReader(bytes: bytes, index: dataOffset)
                if try readyReader.readByte() == 116 {
                    let readyCount = try readyReader.checkedCollectionCount(
                        readyReader.checkedCount(readyReader.readUInt32()),
                        minimumBytesPerElement: 2
                    )
                    for _ in 0 ..< readyCount {
                        let key = try readyReader.readMapKey(depth: 1)
                        switch key {
                        case "session_id":
                            readySessionID = try? readyReader.readStringTerm()
                        case "resume_gateway_url":
                            readyResumeGatewayURL = try? readyReader.readStringTerm()
                        default:
                            try readyReader.skipTerm(depth: 1)
                        }
                        if readySessionID != nil, readyResumeGatewayURL != nil {
                            break
                        }
                    }
                }
            }

            return ETFScannedEnvelope(
                op: op,
                sequence: sequence,
                eventName: eventName,
                dataOffset: dataOffset,
                readySessionID: readySessionID,
                readyResumeGatewayURL: readyResumeGatewayURL
            )
        }
    }

    static func decode<Value: Decodable>(
        _ type: Value.Type,
        from slice: ETFDispatchSlice
    ) throws -> Value {
        let storage = ETFBackingData(data: slice.data)
        let decoder = ETFDecoderImplementation(
            storage: storage,
            offset: slice.termOffset,
            codingPath: []
        )
        return try Value(from: decoder)
    }

    static func materializeJSONValue(from slice: ETFDispatchSlice) throws -> JSONValue {
        try slice.data.withUnsafeBytes { rawBytes in
            var reader = ETFByteReader(
                bytes: rawBytes.bindMemory(to: UInt8.self),
                index: slice.termOffset
            )
            return try reader.parseJSONValue(depth: 0)
        }
    }
}

/// Reference-counted wrapper holding the ETF `Data` backing buffer so nested
/// decoding containers pass a pointer instead of copying `Data` structs.
private final class ETFBackingData {
    let data: Data

    init(data: Data) {
        self.data = data
    }

    func withReader<Result>(
        at offset: Int,
        _ body: (inout ETFByteReader) throws -> Result
    ) rethrows -> Result {
        try data.withUnsafeBytes { rawBytes in
            var reader = ETFByteReader(
                bytes: rawBytes.bindMemory(to: UInt8.self),
                index: offset
            )
            return try body(&reader)
        }
    }
}

private struct ETFDecoderImplementation: Decoder {
    let storage: ETFBackingData
    let offset: Int
    let codingPath: [any CodingKey]
    let userInfo: [CodingUserInfoKey: Any] = [:]

    func container<Key: CodingKey>(
        keyedBy type: Key.Type
    ) throws -> KeyedDecodingContainer<Key> {
        let entries: [String: Int] = try storage.withReader(at: offset) { reader in
            guard try reader.readByte() == 116 else { // MAP_EXT
                throw etfTypeMismatch([String: Any].self, codingPath: codingPath)
            }
            let count = try reader.checkedCollectionCount(
                reader.checkedCount(reader.readUInt32()),
                minimumBytesPerElement: 2
            )
            var offsets: [String: Int] = [:]
            offsets.reserveCapacity(count)
            for _ in 0 ..< count {
                let key = try reader.readMapKey(depth: 1)
                let valueOffset = reader.index
                offsets[key] = valueOffset
                try reader.skipTerm(depth: 1)
            }
            return offsets
        }
        return KeyedDecodingContainer(
            ETFKeyedDecodingContainer<Key>(
                storage: storage,
                entries: entries,
                mapOffset: offset,
                codingPath: codingPath
            )
        )
    }

    func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
        let descriptor = try storage.withReader(at: offset) { reader -> ETFUnkeyedDescriptor in
            let tag = try reader.readByte()
            switch tag {
            case 106: // NIL_EXT
                return .terms(count: 0, firstOffset: reader.index)
            case 108: // LIST_EXT
                let count = try reader.checkedCollectionCount(
                    reader.checkedCount(reader.readUInt32()),
                    minimumBytesPerElement: 1,
                    trailingBytes: 1
                )
                return .terms(count: count, firstOffset: reader.index)
            case 104: // SMALL_TUPLE_EXT
                let count = try reader.checkedCollectionCount(
                    Int(reader.readByte()),
                    minimumBytesPerElement: 1
                )
                return .terms(count: count, firstOffset: reader.index)
            case 105: // LARGE_TUPLE_EXT
                let count = try reader.checkedCollectionCount(
                    reader.checkedCount(reader.readUInt32()),
                    minimumBytesPerElement: 1
                )
                return .terms(count: count, firstOffset: reader.index)
            case 107: // STRING_EXT (optimized Erlang byte list)
                let count = Int(try reader.readUInt16())
                guard count <= reader.remainingBytes else {
                    throw GatewaySessionError.malformedPayload
                }
                return .byteString(count: count, firstOffset: reader.index)
            default:
                throw etfTypeMismatch([Any].self, codingPath: codingPath)
            }
        }
        return ETFUnkeyedDecodingContainer(
            storage: storage,
            descriptor: descriptor,
            codingPath: codingPath
        )
    }

    func singleValueContainer() throws -> any SingleValueDecodingContainer {
        ETFSingleValueDecodingContainer(
            storage: storage,
            offset: offset,
            codingPath: codingPath
        )
    }
}

private enum ETFUnkeyedDescriptor {
    case terms(count: Int, firstOffset: Int)
    case byteString(count: Int, firstOffset: Int)

    var count: Int {
        switch self {
        case let .terms(count, _), let .byteString(count, _): count
        }
    }

    var firstOffset: Int {
        switch self {
        case let .terms(_, offset), let .byteString(_, offset): offset
        }
    }
}

private struct ETFKeyedDecodingContainer<Key: CodingKey>: KeyedDecodingContainerProtocol {
    let storage: ETFBackingData
    let entries: [String: Int]
    let mapOffset: Int
    let codingPath: [any CodingKey]

    var allKeys: [Key] {
        entries.keys.compactMap(Key.init(stringValue:))
    }

    func contains(_ key: Key) -> Bool {
        entries[key.stringValue] != nil
    }

    func decodeNil(forKey key: Key) throws -> Bool {
        let valueOffset = try requiredOffset(forKey: key)
        return try storage.withReader(at: valueOffset) { reader in
            try reader.peekIsNil()
        }
    }

    func decode(_ type: Bool.Type, forKey key: Key) throws -> Bool {
        try singleValue(forKey: key).decode(type)
    }

    func decode(_ type: String.Type, forKey key: Key) throws -> String {
        try singleValue(forKey: key).decode(type)
    }

    func decode(_ type: Double.Type, forKey key: Key) throws -> Double {
        try singleValue(forKey: key).decode(type)
    }

    func decode(_ type: Float.Type, forKey key: Key) throws -> Float {
        try singleValue(forKey: key).decode(type)
    }

    func decode(_ type: Int.Type, forKey key: Key) throws -> Int {
        try singleValue(forKey: key).decode(type)
    }

    func decode(_ type: Int8.Type, forKey key: Key) throws -> Int8 {
        try singleValue(forKey: key).decode(type)
    }

    func decode(_ type: Int16.Type, forKey key: Key) throws -> Int16 {
        try singleValue(forKey: key).decode(type)
    }

    func decode(_ type: Int32.Type, forKey key: Key) throws -> Int32 {
        try singleValue(forKey: key).decode(type)
    }

    func decode(_ type: Int64.Type, forKey key: Key) throws -> Int64 {
        try singleValue(forKey: key).decode(type)
    }

    func decode(_ type: UInt.Type, forKey key: Key) throws -> UInt {
        try singleValue(forKey: key).decode(type)
    }

    func decode(_ type: UInt8.Type, forKey key: Key) throws -> UInt8 {
        try singleValue(forKey: key).decode(type)
    }

    func decode(_ type: UInt16.Type, forKey key: Key) throws -> UInt16 {
        try singleValue(forKey: key).decode(type)
    }

    func decode(_ type: UInt32.Type, forKey key: Key) throws -> UInt32 {
        try singleValue(forKey: key).decode(type)
    }

    func decode(_ type: UInt64.Type, forKey key: Key) throws -> UInt64 {
        try singleValue(forKey: key).decode(type)
    }

    func decode<Value: Decodable>(
        _ type: Value.Type,
        forKey key: Key
    ) throws -> Value {
        let valueOffset = try requiredOffset(forKey: key)
        if type == JSONValue.self {
            let value = try storage.withReader(at: valueOffset) { reader in
                try reader.parseJSONValue(depth: 0)
            }
            if let result = value as? Value { return result }
        }
        return try Value(
            from: ETFDecoderImplementation(
                storage: storage,
                offset: valueOffset,
                codingPath: codingPath
            )
        )
    }

    func nestedContainer<NestedKey: CodingKey>(
        keyedBy type: NestedKey.Type,
        forKey key: Key
    ) throws -> KeyedDecodingContainer<NestedKey> {
        try decoder(forKey: key).container(keyedBy: type)
    }

    func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer {
        try decoder(forKey: key).unkeyedContainer()
    }

    func superDecoder() throws -> any Decoder {
        ETFDecoderImplementation(storage: storage, offset: mapOffset, codingPath: codingPath)
    }

    func superDecoder(forKey key: Key) throws -> any Decoder {
        try decoder(forKey: key)
    }

    private func requiredOffset(forKey key: Key) throws -> Int {
        guard let offset = entries[key.stringValue] else {
            throw DecodingError.keyNotFound(
                key,
                .init(
                    codingPath: codingPath,
                    debugDescription: "No value associated with key \(key.stringValue)."
                )
            )
        }
        return offset
    }

    private func decoder(forKey key: Key) throws -> ETFDecoderImplementation {
        ETFDecoderImplementation(
            storage: storage,
            offset: try requiredOffset(forKey: key),
            codingPath: codingPath
        )
    }

    private func singleValue(forKey key: Key) throws -> ETFSingleValueDecodingContainer {
        ETFSingleValueDecodingContainer(
            storage: storage,
            offset: try requiredOffset(forKey: key),
            codingPath: codingPath
        )
    }
}

private struct ETFUnkeyedDecodingContainer: UnkeyedDecodingContainer {
    let storage: ETFBackingData
    let descriptor: ETFUnkeyedDescriptor
    let codingPath: [any CodingKey]
    var currentIndex = 0
    var currentOffset: Int

    init(
        storage: ETFBackingData,
        descriptor: ETFUnkeyedDescriptor,
        codingPath: [any CodingKey]
    ) {
        self.storage = storage
        self.descriptor = descriptor
        self.codingPath = codingPath
        currentOffset = descriptor.firstOffset
    }

    var count: Int? { descriptor.count }
    var isAtEnd: Bool { currentIndex >= descriptor.count }

    mutating func decodeNil() throws -> Bool {
        try ensureNotAtEnd()
        switch descriptor {
        case .byteString:
            return false
        case .terms:
            let (isNil, nextOffset) = try storage.withReader(at: currentOffset) { reader -> (Bool, Int) in
                guard try reader.peekIsNil() else { return (false, reader.index) }
                try reader.skipTerm(depth: 0)
                return (true, reader.index)
            }
            if isNil {
                currentOffset = nextOffset
                currentIndex += 1
            }
            return isNil
        }
    }

    mutating func decode(_ type: Bool.Type) throws -> Bool { try decodePrimitive(type) }
    mutating func decode(_ type: String.Type) throws -> String { try decodePrimitive(type) }
    mutating func decode(_ type: Double.Type) throws -> Double { try decodePrimitive(type) }
    mutating func decode(_ type: Float.Type) throws -> Float { try decodePrimitive(type) }
    mutating func decode(_ type: Int.Type) throws -> Int { try decodePrimitive(type) }
    mutating func decode(_ type: Int8.Type) throws -> Int8 { try decodePrimitive(type) }
    mutating func decode(_ type: Int16.Type) throws -> Int16 { try decodePrimitive(type) }
    mutating func decode(_ type: Int32.Type) throws -> Int32 { try decodePrimitive(type) }
    mutating func decode(_ type: Int64.Type) throws -> Int64 { try decodePrimitive(type) }
    mutating func decode(_ type: UInt.Type) throws -> UInt { try decodePrimitive(type) }
    mutating func decode(_ type: UInt8.Type) throws -> UInt8 { try decodePrimitive(type) }
    mutating func decode(_ type: UInt16.Type) throws -> UInt16 { try decodePrimitive(type) }
    mutating func decode(_ type: UInt32.Type) throws -> UInt32 { try decodePrimitive(type) }
    mutating func decode(_ type: UInt64.Type) throws -> UInt64 { try decodePrimitive(type) }

    mutating func decode<Value: Decodable>(_ type: Value.Type) throws -> Value {
        try ensureNotAtEnd()
        switch descriptor {
        case .byteString:
            let byte = try storage.withReader(at: currentOffset) { try $0.readByte() }
            let result = try Value(
                from: ETFByteElementDecoder(byte: byte, codingPath: codingPath)
            )
            currentOffset += 1
            currentIndex += 1
            return result
        case .terms:
            if type == JSONValue.self {
                let (value, nextOffset) = try storage.withReader(at: currentOffset) { reader in
                    let parsed = try reader.parseJSONValue(depth: 0)
                    return (parsed, reader.index)
                }
                if let result = value as? Value {
                    currentOffset = nextOffset
                    currentIndex += 1
                    return result
                }
            }
            let decoder = ETFDecoderImplementation(
                storage: storage,
                offset: currentOffset,
                codingPath: codingPath
            )
            let result = try Value(from: decoder)
            currentOffset = try storage.withReader(at: currentOffset) { reader in
                try reader.skipTerm(depth: 0)
                return reader.index
            }
            currentIndex += 1
            return result
        }
    }

    mutating func nestedContainer<NestedKey: CodingKey>(
        keyedBy type: NestedKey.Type
    ) throws -> KeyedDecodingContainer<NestedKey> {
        try ensureNotAtEnd()
        guard case .terms = descriptor else {
            throw etfTypeMismatch([String: Any].self, codingPath: codingPath)
        }
        let decoder = ETFDecoderImplementation(
            storage: storage,
            offset: currentOffset,
            codingPath: codingPath
        )
        let result = try decoder.container(keyedBy: type)
        currentOffset = try storage.withReader(at: currentOffset) { reader in
            try reader.skipTerm(depth: 0)
            return reader.index
        }
        currentIndex += 1
        return result
    }

    mutating func nestedUnkeyedContainer() throws -> any UnkeyedDecodingContainer {
        try ensureNotAtEnd()
        guard case .terms = descriptor else {
            throw etfTypeMismatch([Any].self, codingPath: codingPath)
        }
        let decoder = ETFDecoderImplementation(
            storage: storage,
            offset: currentOffset,
            codingPath: codingPath
        )
        let result = try decoder.unkeyedContainer()
        currentOffset = try storage.withReader(at: currentOffset) { reader in
            try reader.skipTerm(depth: 0)
            return reader.index
        }
        currentIndex += 1
        return result
    }

    mutating func superDecoder() throws -> any Decoder {
        try ensureNotAtEnd()
        switch descriptor {
        case .byteString:
            let byte = try storage.withReader(at: currentOffset) { try $0.readByte() }
            currentOffset += 1
            currentIndex += 1
            return ETFByteElementDecoder(byte: byte, codingPath: codingPath)
        case .terms:
            let decoder = ETFDecoderImplementation(
                storage: storage,
                offset: currentOffset,
                codingPath: codingPath
            )
            currentOffset = try storage.withReader(at: currentOffset) { reader in
                try reader.skipTerm(depth: 0)
                return reader.index
            }
            currentIndex += 1
            return decoder
        }
    }

    private mutating func decodePrimitive<Value: Decodable>(
        _ type: Value.Type
    ) throws -> Value {
        try decode(type)
    }

    private func ensureNotAtEnd() throws {
        guard !isAtEnd else {
            throw DecodingError.valueNotFound(
                JSONValue.self,
                .init(codingPath: codingPath, debugDescription: "Unkeyed container is at end.")
            )
        }
    }
}

private struct ETFSingleValueDecodingContainer: SingleValueDecodingContainer {
    let storage: ETFBackingData
    let offset: Int
    let codingPath: [any CodingKey]

    func decodeNil() -> Bool {
        (try? storage.withReader(at: offset) { try $0.peekIsNil() }) ?? false
    }

    func decode(_ type: Bool.Type) throws -> Bool {
        try storage.withReader(at: offset) { reader in
            guard let result = try reader.tryReadBoolTerm() else {
                throw etfTypeMismatch(type, codingPath: codingPath)
            }
            return result
        }
    }

    func decode(_ type: String.Type) throws -> String {
        try storage.withReader(at: offset) { reader in
            guard let result = try reader.tryReadStringOrBigIntTerm() else {
                throw etfTypeMismatch(type, codingPath: codingPath)
            }
            return result
        }
    }

    func decode(_ type: Double.Type) throws -> Double {
        try storage.withReader(at: offset) { reader in
            guard let result = try reader.tryReadNumberTerm() else {
                throw etfTypeMismatch(type, codingPath: codingPath)
            }
            return result
        }
    }

    func decode(_ type: Float.Type) throws -> Float {
        let number = try decode(Double.self)
        guard number >= -Double(Float.greatestFiniteMagnitude),
              number <= Double(Float.greatestFiniteMagnitude)
        else { throw etfTypeMismatch(type, codingPath: codingPath) }
        return Float(number)
    }

    func decode(_ type: Int.Type) throws -> Int { try integer(type) }
    func decode(_ type: Int8.Type) throws -> Int8 { try integer(type) }
    func decode(_ type: Int16.Type) throws -> Int16 { try integer(type) }
    func decode(_ type: Int32.Type) throws -> Int32 { try integer(type) }
    func decode(_ type: Int64.Type) throws -> Int64 { try integer(type) }
    func decode(_ type: UInt.Type) throws -> UInt { try integer(type) }
    func decode(_ type: UInt8.Type) throws -> UInt8 { try integer(type) }
    func decode(_ type: UInt16.Type) throws -> UInt16 { try integer(type) }
    func decode(_ type: UInt32.Type) throws -> UInt32 { try integer(type) }
    func decode(_ type: UInt64.Type) throws -> UInt64 { try integer(type) }

    func decode<Value: Decodable>(_ type: Value.Type) throws -> Value {
        if type == JSONValue.self {
            let value = try storage.withReader(at: offset) { reader in
                try reader.parseJSONValue(depth: 0)
            }
            if let result = value as? Value { return result }
        }
        return try Value(
            from: ETFDecoderImplementation(
                storage: storage,
                offset: offset,
                codingPath: codingPath
            )
        )
    }

    private func integer<Value: FixedWidthInteger>(_ type: Value.Type) throws -> Value {
        let number = try decode(Double.self)
        guard number.isFinite,
              number.rounded(.towardZero) == number,
              let result = Value(exactly: number)
        else { throw etfTypeMismatch(type, codingPath: codingPath) }
        return result
    }
}

/// Decoder for individual byte elements inside an ETF `STRING_EXT` (tag 107) list.
private struct ETFByteElementDecoder: Decoder, SingleValueDecodingContainer {
    let byte: UInt8
    let codingPath: [any CodingKey]
    let userInfo: [CodingUserInfoKey: Any] = [:]

    func container<Key: CodingKey>(keyedBy _: Key.Type) throws -> KeyedDecodingContainer<Key> {
        throw etfTypeMismatch([String: Any].self, codingPath: codingPath)
    }

    func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
        throw etfTypeMismatch([Any].self, codingPath: codingPath)
    }

    func singleValueContainer() throws -> any SingleValueDecodingContainer { self }

    func decodeNil() -> Bool { false }
    func decode(_ type: Bool.Type) throws -> Bool { throw etfTypeMismatch(type, codingPath: codingPath) }
    func decode(_ type: String.Type) throws -> String { throw etfTypeMismatch(type, codingPath: codingPath) }
    func decode(_: Double.Type) throws -> Double { Double(byte) }
    func decode(_: Float.Type) throws -> Float { Float(byte) }
    func decode(_: Int.Type) throws -> Int { Int(byte) }
    func decode(_ type: Int8.Type) throws -> Int8 {
        guard let v = Int8(exactly: byte) else { throw etfTypeMismatch(type, codingPath: codingPath) }
        return v
    }
    func decode(_: Int16.Type) throws -> Int16 { Int16(byte) }
    func decode(_: Int32.Type) throws -> Int32 { Int32(byte) }
    func decode(_: Int64.Type) throws -> Int64 { Int64(byte) }
    func decode(_: UInt.Type) throws -> UInt { UInt(byte) }
    func decode(_: UInt8.Type) throws -> UInt8 { byte }
    func decode(_: UInt16.Type) throws -> UInt16 { UInt16(byte) }
    func decode(_: UInt32.Type) throws -> UInt32 { UInt32(byte) }
    func decode(_: UInt64.Type) throws -> UInt64 { UInt64(byte) }
    func decode<Value: Decodable>(_ type: Value.Type) throws -> Value {
        if type == JSONValue.self, let result = JSONValue.number(Double(byte)) as? Value {
            return result
        }
        return try Value(from: self)
    }
}

/// Low-level bounded ETF reader supporting zero-allocation skipping and direct
/// primitive decoding. Semantics match `ETFParser` in `GatewayCodec.swift`.
private struct ETFByteReader {
    private let bytes: UnsafeBufferPointer<UInt8>
    var index: Int

    init(bytes: UnsafeBufferPointer<UInt8>, index: Int = 0) {
        self.bytes = bytes
        self.index = index
    }

    var isAtEnd: Bool { index == bytes.count }
    var remainingBytes: Int { bytes.count - index }

    mutating func skipTerm(depth: Int) throws {
        guard depth <= 96 else { throw GatewaySessionError.malformedPayload }
        let tag = try readByte()
        switch tag {
        case 70: // NEW_FLOAT_EXT
            try advance(by: 8)
        case 97: // SMALL_INTEGER_EXT
            try advance(by: 1)
        case 98: // INTEGER_EXT
            try advance(by: 4)
        case 99: // FLOAT_EXT
            try advance(by: 31)
        case 100, 118: // ATOM_EXT / ATOM_UTF8_EXT
            let count = Int(try readUInt16())
            try advance(by: count)
        case 107: // STRING_EXT
            let count = Int(try readUInt16())
            try advance(by: count)
        case 109: // BINARY_EXT
            let count = try checkedCount(readUInt32())
            try advance(by: count)
        case 110: // SMALL_BIG_EXT
            let count = Int(try readByte())
            let sign = try readByte()
            guard sign <= 1, count <= 8 else { throw GatewaySessionError.malformedPayload }
            try advance(by: count)
        case 111: // LARGE_BIG_EXT
            let count = try checkedCount(readUInt32())
            let sign = try readByte()
            guard sign <= 1, count <= 8 else { throw GatewaySessionError.malformedPayload }
            try advance(by: count)
        case 115, 119: // SMALL_ATOM_EXT / SMALL_ATOM_UTF8_EXT
            let count = Int(try readByte())
            try advance(by: count)
        case 106: // NIL_EXT
            break
        case 104: // SMALL_TUPLE_EXT
            let count = try checkedCollectionCount(Int(readByte()), minimumBytesPerElement: 1)
            for _ in 0 ..< count {
                try skipTerm(depth: depth + 1)
            }
        case 105: // LARGE_TUPLE_EXT
            let count = try checkedCollectionCount(checkedCount(readUInt32()), minimumBytesPerElement: 1)
            for _ in 0 ..< count {
                try skipTerm(depth: depth + 1)
            }
        case 108: // LIST_EXT
            let count = try checkedCollectionCount(
                checkedCount(readUInt32()),
                minimumBytesPerElement: 1,
                trailingBytes: 1
            )
            for _ in 0 ..< count {
                try skipTerm(depth: depth + 1)
            }
            guard try readByte() == 106 else { // NIL_EXT tail
                throw GatewaySessionError.malformedPayload
            }
        case 116: // MAP_EXT
            let count = try checkedCollectionCount(
                checkedCount(readUInt32()),
                minimumBytesPerElement: 2
            )
            for _ in 0 ..< count {
                try skipTerm(depth: depth + 1)
                try skipTerm(depth: depth + 1)
            }
        default:
            throw GatewaySessionError.malformedPayload
        }
    }

    mutating func peekIsNil() throws -> Bool {
        let saved = index
        defer { index = saved }
        let tag = try readByte()
        switch tag {
        case 100, 118:
            let atom = try readString(count: Int(readUInt16()))
            return atom == "nil" || atom == "null" || atom == "undefined"
        case 115, 119:
            let atom = try readString(count: Int(readByte()))
            return atom == "nil" || atom == "null" || atom == "undefined"
        default:
            return false
        }
    }

    mutating func tryReadBoolTerm() throws -> Bool? {
        let tag = try readByte()
        let atom: String
        switch tag {
        case 100, 118:
            atom = try readString(count: Int(readUInt16()))
        case 115, 119:
            atom = try readString(count: Int(readByte()))
        default:
            return nil
        }
        switch atom {
        case "true": return true
        case "false": return false
        default: return nil
        }
    }

    mutating func readStringTerm() throws -> String {
        guard let value = try tryReadStringOrBigIntTerm() else {
            throw GatewaySessionError.malformedPayload
        }
        return value
    }

    mutating func tryReadStringOrBigIntTerm() throws -> String? {
        let tag = try readByte()
        switch tag {
        case 109: // BINARY_EXT
            return try readString(count: checkedCount(readUInt32()))
        case 100, 118: // ATOM_EXT / ATOM_UTF8_EXT
            let atom = try readString(count: Int(readUInt16()))
            return Self.nonKeywordAtomString(atom)
        case 115, 119: // SMALL_ATOM_EXT / SMALL_ATOM_UTF8_EXT
            let atom = try readString(count: Int(readByte()))
            return Self.nonKeywordAtomString(atom)
        case 110: // SMALL_BIG_EXT
            let (sign, magnitude) = try readBigIntComponents(count: Int(readByte()))
            let maxExact: UInt64 = (1 << 53) - 1
            guard magnitude > maxExact else { return nil }
            return sign == 1 && magnitude != 0 ? "-\(magnitude)" : String(magnitude)
        case 111: // LARGE_BIG_EXT
            let (sign, magnitude) = try readBigIntComponents(count: checkedCount(readUInt32()))
            let maxExact: UInt64 = (1 << 53) - 1
            guard magnitude > maxExact else { return nil }
            return sign == 1 && magnitude != 0 ? "-\(magnitude)" : String(magnitude)
        default:
            return nil
        }
    }

    mutating func tryReadNumberTerm() throws -> Double? {
        let tag = try readByte()
        switch tag {
        case 70: // NEW_FLOAT_EXT
            return Double(bitPattern: try readUInt64())
        case 97: // SMALL_INTEGER_EXT
            return Double(try readByte())
        case 98: // INTEGER_EXT
            return Double(Int32(bitPattern: try readUInt32()))
        case 99: // FLOAT_EXT
            let string = try readString(count: 31).prefix { $0 != "\0" }
            guard let value = Double(String(string)) else {
                throw GatewaySessionError.malformedPayload
            }
            return value
        case 110: // SMALL_BIG_EXT
            let (sign, magnitude) = try readBigIntComponents(count: Int(readByte()))
            let maxExact: UInt64 = (1 << 53) - 1
            guard magnitude <= maxExact else { return nil }
            let value = Double(magnitude) * (sign == 0 ? 1 : -1)
            return value.isFinite ? value : nil
        case 111: // LARGE_BIG_EXT
            let (sign, magnitude) = try readBigIntComponents(count: checkedCount(readUInt32()))
            let maxExact: UInt64 = (1 << 53) - 1
            guard magnitude <= maxExact else { return nil }
            let value = Double(magnitude) * (sign == 0 ? 1 : -1)
            return value.isFinite ? value : nil
        default:
            return nil
        }
    }

    mutating func readExactInt() throws -> Int {
        guard let number = try tryReadNumberTerm(),
              number.isFinite,
              number.rounded(.towardZero) == number,
              number >= Double(Int.min),
              number <= Double(Int.max)
        else { throw GatewaySessionError.malformedPayload }
        return Int(number)
    }

    mutating func readMapKey(depth: Int) throws -> String {
        guard depth <= 96 else { throw GatewaySessionError.malformedPayload }
        let tag = try readByte()
        switch tag {
        case 109:
            return try readString(count: checkedCount(readUInt32()))
        case 100, 118:
            let atom = try readString(count: Int(readUInt16()))
            return Self.mapKeyAtomString(atom)
        case 115, 119:
            let atom = try readString(count: Int(readByte()))
            return Self.mapKeyAtomString(atom)
        case 107:
            return try readString(count: Int(readUInt16()))
        case 70:
            let value = Double(bitPattern: try readUInt64())
            guard value.isFinite else { throw GatewaySessionError.malformedPayload }
            return String(value)
        case 97:
            return String(try readByte())
        case 98:
            return String(Int32(bitPattern: try readUInt32()))
        case 99:
            let string = try readString(count: 31).prefix { $0 != "\0" }
            guard Double(String(string))?.isFinite == true else {
                throw GatewaySessionError.malformedPayload
            }
            return String(string)
        case 110:
            let (sign, magnitude) = try readBigIntComponents(count: Int(readByte()))
            return sign == 1 && magnitude != 0 ? "-\(magnitude)" : String(magnitude)
        case 111:
            let (sign, magnitude) = try readBigIntComponents(count: checkedCount(readUInt32()))
            return sign == 1 && magnitude != 0 ? "-\(magnitude)" : String(magnitude)
        default:
            throw GatewaySessionError.malformedPayload
        }
    }

    mutating func parseJSONValue(depth: Int) throws -> JSONValue {
        guard depth <= 96 else { throw GatewaySessionError.malformedPayload }
        let tag = try readByte()
        switch tag {
        case 70:
            return .number(Double(bitPattern: try readUInt64()))
        case 97:
            return .number(Double(try readByte()))
        case 98:
            return .number(Double(Int32(bitPattern: try readUInt32())))
        case 99:
            let string = try readString(count: 31).prefix { $0 != "\0" }
            guard let value = Double(String(string)) else {
                throw GatewaySessionError.malformedPayload
            }
            return .number(value)
        case 110:
            return try parseBigIntJSONValue(count: Int(readByte()))
        case 111:
            return try parseBigIntJSONValue(count: checkedCount(readUInt32()))
        case 100, 118:
            return Self.atomJSONValue(try readString(count: Int(readUInt16())))
        case 109:
            return .string(try readString(count: checkedCount(readUInt32())))
        case 115, 119:
            return Self.atomJSONValue(try readString(count: Int(readByte())))
        case 107:
            let count = Int(try readUInt16())
            var values: [JSONValue] = []
            values.reserveCapacity(count)
            for _ in 0 ..< count {
                values.append(.number(Double(try readByte())))
            }
            return .array(values)
        case 104:
            let count = try checkedCollectionCount(Int(readByte()), minimumBytesPerElement: 1)
            var values: [JSONValue] = []
            values.reserveCapacity(count)
            for _ in 0 ..< count { values.append(try parseJSONValue(depth: depth + 1)) }
            return .array(values)
        case 105:
            let count = try checkedCollectionCount(checkedCount(readUInt32()), minimumBytesPerElement: 1)
            var values: [JSONValue] = []
            values.reserveCapacity(count)
            for _ in 0 ..< count { values.append(try parseJSONValue(depth: depth + 1)) }
            return .array(values)
        case 106:
            return .array([])
        case 108:
            let count = try checkedCollectionCount(
                checkedCount(readUInt32()),
                minimumBytesPerElement: 1,
                trailingBytes: 1
            )
            var values: [JSONValue] = []
            values.reserveCapacity(count)
            for _ in 0 ..< count { values.append(try parseJSONValue(depth: depth + 1)) }
            guard try readByte() == 106 else { throw GatewaySessionError.malformedPayload }
            return .array(values)
        case 116:
            let count = try checkedCollectionCount(
                checkedCount(readUInt32()),
                minimumBytesPerElement: 2
            )
            var object: [String: JSONValue] = [:]
            object.reserveCapacity(count)
            for _ in 0 ..< count {
                let key = try readMapKey(depth: depth + 1)
                object[key] = try parseJSONValue(depth: depth + 1)
            }
            return .object(object)
        default:
            throw GatewaySessionError.malformedPayload
        }
    }

    private mutating func parseBigIntJSONValue(count: Int) throws -> JSONValue {
        let (sign, magnitude) = try readBigIntComponents(count: count)
        let maxExact: UInt64 = (1 << 53) - 1
        if magnitude > maxExact {
            return .string(sign == 1 && magnitude != 0 ? "-\(magnitude)" : String(magnitude))
        }
        let value = Double(magnitude) * (sign == 0 ? 1 : -1)
        guard value.isFinite else { throw GatewaySessionError.malformedPayload }
        return .number(value)
    }

    private mutating func readBigIntComponents(count: Int) throws -> (sign: UInt8, magnitude: UInt64) {
        let sign = try readByte()
        guard sign <= 1, count <= 8 else { throw GatewaySessionError.malformedPayload }
        var magnitude: UInt64 = 0
        for offset in 0 ..< count {
            magnitude |= UInt64(try readByte()) << UInt64(offset * 8)
        }
        return (sign, magnitude)
    }

    private static func nonKeywordAtomString(_ atom: String) -> String? {
        switch atom {
        case "true", "false", "nil", "null", "undefined": nil
        default: atom
        }
    }

    private static func mapKeyAtomString(_ atom: String) -> String {
        switch atom {
        case "nil", "null", "undefined": "null"
        default: atom
        }
    }

    private static func atomJSONValue(_ atom: String) -> JSONValue {
        switch atom {
        case "true": .bool(true)
        case "false": .bool(false)
        case "nil", "null", "undefined": .null
        default: .string(atom)
        }
    }

    mutating func readByte() throws -> UInt8 {
        guard index < bytes.count, let baseAddress = bytes.baseAddress else {
            throw GatewaySessionError.malformedPayload
        }
        let value = baseAddress.advanced(by: index).pointee
        index += 1
        return value
    }

    mutating func readUInt16() throws -> UInt16 {
        guard bytes.count >= 2, index <= bytes.count - 2, let baseAddress = bytes.baseAddress else {
            throw GatewaySessionError.malformedPayload
        }
        let pointer = baseAddress.advanced(by: index)
        index += 2
        return (UInt16(pointer.pointee) << 8) | UInt16(pointer.advanced(by: 1).pointee)
    }

    mutating func readUInt32() throws -> UInt32 {
        guard bytes.count >= 4, index <= bytes.count - 4, let baseAddress = bytes.baseAddress else {
            throw GatewaySessionError.malformedPayload
        }
        let pointer = baseAddress.advanced(by: index)
        index += 4
        return (UInt32(pointer.pointee) << 24)
            | (UInt32(pointer.advanced(by: 1).pointee) << 16)
            | (UInt32(pointer.advanced(by: 2).pointee) << 8)
            | UInt32(pointer.advanced(by: 3).pointee)
    }

    mutating func readUInt64() throws -> UInt64 {
        guard bytes.count >= 8, index <= bytes.count - 8, let baseAddress = bytes.baseAddress else {
            throw GatewaySessionError.malformedPayload
        }
        let pointer = baseAddress.advanced(by: index)
        index += 8
        var result: UInt64 = 0
        for offset in 0 ..< 8 {
            result = (result << 8) | UInt64(pointer.advanced(by: offset).pointee)
        }
        return result
    }

    mutating func advance(by count: Int) throws {
        guard count >= 0, count <= bytes.count - index else {
            throw GatewaySessionError.malformedPayload
        }
        index += count
    }

    mutating func readString(count: Int) throws -> String {
        guard count >= 0, count <= bytes.count - index else {
            throw GatewaySessionError.malformedPayload
        }
        defer { index += count }
        let source = UnsafeBufferPointer(
            start: bytes.baseAddress?.advanced(by: index),
            count: count
        )
        guard let string = String(bytes: source, encoding: .utf8) else {
            throw GatewaySessionError.malformedPayload
        }
        return string
    }

    func checkedCount(_ value: UInt32) throws -> Int {
        guard value <= 16 * 1024 * 1024 else { throw GatewaySessionError.malformedPayload }
        return Int(value)
    }

    func checkedCollectionCount(
        _ count: Int,
        minimumBytesPerElement: Int,
        trailingBytes: Int = 0
    ) throws -> Int {
        let remaining = bytes.count - index
        guard remaining >= trailingBytes,
              count <= (remaining - trailingBytes) / minimumBytesPerElement
        else {
            throw GatewaySessionError.malformedPayload
        }
        return count
    }
}

private func etfTypeMismatch(_ type: Any.Type, codingPath: [any CodingKey]) -> DecodingError {
    .typeMismatch(
        type,
        .init(codingPath: codingPath, debugDescription: "ETF value did not match expected \(type).")
    )
}
