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
/// Skips unused map entries without allocating `String` keys or `Dictionary`
/// tables for normal DTO objects, and propagates element end offsets so nested
/// arrays do not rescan elements they just decoded.
enum ETFDirectDecoder {
    /// Scans and validates an ETF Gateway envelope frame. Throws
    /// `GatewaySessionError.malformedPayload` on malformed ETF structure or
    /// invalid bounds.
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
                let keySpan = try reader.readMapKeySpan(depth: 1)
                let valueOffset = reader.index
                if keySpan.length == 2, reader.matchesASCII("op", at: keySpan.start, length: 2) {
                    op = try reader.readExactInt()
                } else if keySpan.length == 1, reader.matchesASCII("s", at: keySpan.start, length: 1) {
                    if try reader.peekIsNil() {
                        try reader.skipTerm(depth: 1)
                        sequence = nil
                    } else {
                        sequence = try reader.readExactInt()
                    }
                } else if keySpan.length == 1, reader.matchesASCII("t", at: keySpan.start, length: 1) {
                    if try reader.peekIsNil() {
                        try reader.skipTerm(depth: 1)
                        eventName = nil
                    } else {
                        eventName = try reader.readStringTerm()
                    }
                } else if keySpan.length == 1, reader.matchesASCII("d", at: keySpan.start, length: 1) {
                    if try reader.peekIsNil() {
                        try reader.skipTerm(depth: 1)
                        dataOffset = nil
                    } else {
                        dataOffset = valueOffset
                        try reader.skipTerm(depth: 1)
                    }
                } else {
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
                        let keySpan = try readyReader.readMapKeySpan(depth: 1)
                        if keySpan.length == 10, readyReader.matchesASCII("session_id", at: keySpan.start, length: 10) {
                            readySessionID = try? readyReader.readStringTerm()
                        } else if keySpan.length == 18, readyReader.matchesASCII("resume_gateway_url", at: keySpan.start, length: 18) {
                            readyResumeGatewayURL = try? readyReader.readStringTerm()
                        } else {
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
        try slice.data.withUnsafeBytes { rawBytes in
            let storage = ETFBackingData(bytes: rawBytes.bindMemory(to: UInt8.self))
            let decoder = ETFDecoderImplementation(
                storage: storage,
                offset: slice.termOffset,
                codingPath: [],
                endOffsetBox: nil
            )
            return try Value(from: decoder)
        }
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

/// Holds the pinned `UnsafeBufferPointer<UInt8>` for the duration of a single
/// synchronous `ETFDirectDecoder.decode(_:from:)` call.
private final class ETFBackingData {
    let bytes: UnsafeBufferPointer<UInt8>

    init(bytes: UnsafeBufferPointer<UInt8>) {
        self.bytes = bytes
    }

    @inline(__always)
    func makeReader(at offset: Int) -> ETFByteReader {
        ETFByteReader(bytes: bytes, index: offset)
    }
}

/// Records the byte offset immediately after a decoded term so parent unkeyed
/// containers can advance in O(1) without calling `skipTerm` a second time.
private final class ETFEndOffsetBox {
    var endOffset: Int = -1
}

private struct ETFMapEntry {
    /// Start offset of the raw UTF-8 key bytes when `keyLength >= 0`, or the
    /// ETF tag offset of the key term when `keyLength == -1` (fallback keys
    /// such as integers, floats, bigints, or `"nil"`/`"undefined"` atoms).
    let keyStart: Int
    let keyLength: Int
    let valueOffset: Int
}

private struct ETFDecoderImplementation: Decoder {
    let storage: ETFBackingData
    let offset: Int
    let codingPath: [any CodingKey]
    let endOffsetBox: ETFEndOffsetBox?
    let userInfo: [CodingUserInfoKey: Any] = [:]

    func container<Key: CodingKey>(
        keyedBy type: Key.Type
    ) throws -> KeyedDecodingContainer<Key> {
        var reader = storage.makeReader(at: offset)
        guard try reader.readByte() == 116 else { // MAP_EXT
            throw etfTypeMismatch([String: Any].self, codingPath: codingPath)
        }
        let count = try reader.checkedCollectionCount(
            reader.checkedCount(reader.readUInt32()),
            minimumBytesPerElement: 2
        )
        var entries: [ETFMapEntry] = []
        entries.reserveCapacity(count)
        for _ in 0 ..< count {
            let span = try reader.readMapKeySpan(depth: 1)
            let valueOffset = reader.index
            entries.append(
                ETFMapEntry(keyStart: span.start, keyLength: span.length, valueOffset: valueOffset)
            )
            try reader.skipTerm(depth: 1)
        }
        endOffsetBox?.endOffset = reader.index

        // Build a hash index only for large dictionary-style maps; normal DTO
        // structs (<= 48 fields) scan the compact entry array with zero heap
        // allocations for String keys or Dictionary buckets.
        var lookupIndex: [String: Int]?
        if count > 48 {
            var dict: [String: Int] = [:]
            dict.reserveCapacity(count)
            for entry in entries {
                let keyString = try reader.decodeKeyString(entry: entry)
                dict[keyString] = entry.valueOffset
            }
            lookupIndex = dict
        }

        return KeyedDecodingContainer(
            ETFKeyedDecodingContainer<Key>(
                storage: storage,
                entries: entries,
                lookupIndex: lookupIndex,
                mapOffset: offset,
                codingPath: codingPath
            )
        )
    }

    func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
        var reader = storage.makeReader(at: offset)
        let tag = try reader.readByte()
        let descriptor: ETFUnkeyedDescriptor
        switch tag {
        case 106: // NIL_EXT
            descriptor = .terms(count: 0, firstOffset: reader.index, hasListTail: false)
            endOffsetBox?.endOffset = reader.index
        case 108: // LIST_EXT
            let count = try reader.checkedCollectionCount(
                reader.checkedCount(reader.readUInt32()),
                minimumBytesPerElement: 1,
                trailingBytes: 1
            )
            descriptor = .terms(count: count, firstOffset: reader.index, hasListTail: true)
            if count == 0 {
                guard try reader.readByte() == 106 else {
                    throw GatewaySessionError.malformedPayload
                }
                endOffsetBox?.endOffset = reader.index
            }
        case 104: // SMALL_TUPLE_EXT
            let count = try reader.checkedCollectionCount(
                Int(reader.readByte()),
                minimumBytesPerElement: 1
            )
            descriptor = .terms(count: count, firstOffset: reader.index, hasListTail: false)
            if count == 0 {
                endOffsetBox?.endOffset = reader.index
            }
        case 105: // LARGE_TUPLE_EXT
            let count = try reader.checkedCollectionCount(
                reader.checkedCount(reader.readUInt32()),
                minimumBytesPerElement: 1
            )
            descriptor = .terms(count: count, firstOffset: reader.index, hasListTail: false)
            if count == 0 {
                endOffsetBox?.endOffset = reader.index
            }
        case 107: // STRING_EXT (optimized Erlang byte list)
            let count = Int(try reader.readUInt16())
            guard count <= reader.remainingBytes else {
                throw GatewaySessionError.malformedPayload
            }
            descriptor = .byteString(count: count, firstOffset: reader.index)
            endOffsetBox?.endOffset = reader.index + count
        default:
            throw etfTypeMismatch([Any].self, codingPath: codingPath)
        }
        return ETFUnkeyedDecodingContainer(
            storage: storage,
            descriptor: descriptor,
            codingPath: codingPath,
            endOffsetBox: endOffsetBox
        )
    }

    func singleValueContainer() throws -> any SingleValueDecodingContainer {
        ETFSingleValueDecodingContainer(
            storage: storage,
            offset: offset,
            codingPath: codingPath,
            endOffsetBox: endOffsetBox
        )
    }
}

private enum ETFUnkeyedDescriptor {
    case terms(count: Int, firstOffset: Int, hasListTail: Bool)
    case byteString(count: Int, firstOffset: Int)

    var count: Int {
        switch self {
        case let .terms(count, _, _), let .byteString(count, _): count
        }
    }

    var firstOffset: Int {
        switch self {
        case let .terms(_, offset, _), let .byteString(_, offset): offset
        }
    }

    var hasListTail: Bool {
        switch self {
        case let .terms(_, _, hasListTail): hasListTail
        case .byteString: false
        }
    }
}

private struct ETFKeyedDecodingContainer<Key: CodingKey>: KeyedDecodingContainerProtocol {
    let storage: ETFBackingData
    let entries: [ETFMapEntry]
    let lookupIndex: [String: Int]?
    let mapOffset: Int
    let codingPath: [any CodingKey]

    var allKeys: [Key] {
        if let lookupIndex {
            return lookupIndex.keys.compactMap(Key.init(stringValue:))
        }
        var seen: Set<String> = []
        seen.reserveCapacity(entries.count)
        var keys: [Key] = []
        keys.reserveCapacity(entries.count)
        let reader = storage.makeReader(at: 0)
        for entry in entries {
            guard let string = try? reader.decodeKeyString(entry: entry) else { continue }
            if seen.insert(string).inserted, let key = Key(stringValue: string) {
                keys.append(key)
            }
        }
        return keys
    }

    func contains(_ key: Key) -> Bool {
        valueOffset(forKey: key) != nil
    }

    func decodeNil(forKey key: Key) throws -> Bool {
        let offset = try requiredOffset(forKey: key)
        var reader = storage.makeReader(at: offset)
        return try reader.peekIsNil()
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
        return try decodeValue(type, at: valueOffset)
    }

    func decodeIfPresent(_ type: Bool.Type, forKey key: Key) throws -> Bool? {
        guard let offset = try nonNilOffset(forKey: key) else { return nil }
        return try singleValue(at: offset).decode(type)
    }

    func decodeIfPresent(_ type: String.Type, forKey key: Key) throws -> String? {
        guard let offset = try nonNilOffset(forKey: key) else { return nil }
        return try singleValue(at: offset).decode(type)
    }

    func decodeIfPresent(_ type: Double.Type, forKey key: Key) throws -> Double? {
        guard let offset = try nonNilOffset(forKey: key) else { return nil }
        return try singleValue(at: offset).decode(type)
    }

    func decodeIfPresent(_ type: Float.Type, forKey key: Key) throws -> Float? {
        guard let offset = try nonNilOffset(forKey: key) else { return nil }
        return try singleValue(at: offset).decode(type)
    }

    func decodeIfPresent(_ type: Int.Type, forKey key: Key) throws -> Int? {
        guard let offset = try nonNilOffset(forKey: key) else { return nil }
        return try singleValue(at: offset).decode(type)
    }

    func decodeIfPresent(_ type: Int8.Type, forKey key: Key) throws -> Int8? {
        guard let offset = try nonNilOffset(forKey: key) else { return nil }
        return try singleValue(at: offset).decode(type)
    }

    func decodeIfPresent(_ type: Int16.Type, forKey key: Key) throws -> Int16? {
        guard let offset = try nonNilOffset(forKey: key) else { return nil }
        return try singleValue(at: offset).decode(type)
    }

    func decodeIfPresent(_ type: Int32.Type, forKey key: Key) throws -> Int32? {
        guard let offset = try nonNilOffset(forKey: key) else { return nil }
        return try singleValue(at: offset).decode(type)
    }

    func decodeIfPresent(_ type: Int64.Type, forKey key: Key) throws -> Int64? {
        guard let offset = try nonNilOffset(forKey: key) else { return nil }
        return try singleValue(at: offset).decode(type)
    }

    func decodeIfPresent(_ type: UInt.Type, forKey key: Key) throws -> UInt? {
        guard let offset = try nonNilOffset(forKey: key) else { return nil }
        return try singleValue(at: offset).decode(type)
    }

    func decodeIfPresent(_ type: UInt8.Type, forKey key: Key) throws -> UInt8? {
        guard let offset = try nonNilOffset(forKey: key) else { return nil }
        return try singleValue(at: offset).decode(type)
    }

    func decodeIfPresent(_ type: UInt16.Type, forKey key: Key) throws -> UInt16? {
        guard let offset = try nonNilOffset(forKey: key) else { return nil }
        return try singleValue(at: offset).decode(type)
    }

    func decodeIfPresent(_ type: UInt32.Type, forKey key: Key) throws -> UInt32? {
        guard let offset = try nonNilOffset(forKey: key) else { return nil }
        return try singleValue(at: offset).decode(type)
    }

    func decodeIfPresent(_ type: UInt64.Type, forKey key: Key) throws -> UInt64? {
        guard let offset = try nonNilOffset(forKey: key) else { return nil }
        return try singleValue(at: offset).decode(type)
    }

    func decodeIfPresent<Value: Decodable>(
        _ type: Value.Type,
        forKey key: Key
    ) throws -> Value? {
        guard let offset = try nonNilOffset(forKey: key) else { return nil }
        return try decodeValue(type, at: offset)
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
        ETFDecoderImplementation(
            storage: storage,
            offset: mapOffset,
            codingPath: codingPath,
            endOffsetBox: nil
        )
    }

    func superDecoder(forKey key: Key) throws -> any Decoder {
        try decoder(forKey: key)
    }

    @inline(__always)
    private func decodeValue<Value: Decodable>(_ type: Value.Type, at valueOffset: Int) throws -> Value {
        if type == JSONValue.self {
            var reader = storage.makeReader(at: valueOffset)
            let value = try reader.parseJSONValue(depth: 0)
            if let result = value as? Value { return result }
        }
        return try Value(
            from: ETFDecoderImplementation(
                storage: storage,
                offset: valueOffset,
                codingPath: codingPath,
                endOffsetBox: nil
            )
        )
    }

    @inline(__always)
    private func nonNilOffset(forKey key: Key) throws -> Int? {
        guard let offset = valueOffset(forKey: key) else { return nil }
        var reader = storage.makeReader(at: offset)
        if try reader.peekIsNil() { return nil }
        return offset
    }

    @inline(__always)
    private func valueOffset(forKey key: Key) -> Int? {
        let keyString = key.stringValue
        if let lookupIndex {
            return lookupIndex[keyString]
        }
        guard !entries.isEmpty else { return nil }
        var mutableKey = keyString
        return mutableKey.withUTF8 { utf8 in
            let targetLength = utf8.count
            let targetBase = utf8.baseAddress
            let bytesBase = storage.bytes.baseAddress
            var index = entries.count - 1
            while index >= 0 {
                let entry = entries[index]
                if entry.keyLength >= 0 {
                    if entry.keyLength == targetLength {
                        if targetLength == 0 {
                            return entry.valueOffset
                        }
                        if let bytesBase, let targetBase,
                           memcmp(bytesBase.advanced(by: entry.keyStart), targetBase, targetLength) == 0
                        {
                            return entry.valueOffset
                        }
                    }
                } else {
                    let reader = storage.makeReader(at: 0)
                    if let decoded = try? reader.decodeKeyString(entry: entry), decoded == keyString {
                        return entry.valueOffset
                    }
                }
                index -= 1
            }
            return nil
        }
    }

    private func requiredOffset(forKey key: Key) throws -> Int {
        guard let offset = valueOffset(forKey: key) else {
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
            codingPath: codingPath,
            endOffsetBox: nil
        )
    }

    private func singleValue(forKey key: Key) throws -> ETFSingleValueDecodingContainer {
        singleValue(at: try requiredOffset(forKey: key))
    }

    @inline(__always)
    private func singleValue(at valueOffset: Int) -> ETFSingleValueDecodingContainer {
        ETFSingleValueDecodingContainer(
            storage: storage,
            offset: valueOffset,
            codingPath: codingPath,
            endOffsetBox: nil
        )
    }
}

private struct ETFUnkeyedDecodingContainer: UnkeyedDecodingContainer {
    let storage: ETFBackingData
    let descriptor: ETFUnkeyedDescriptor
    let codingPath: [any CodingKey]
    let endOffsetBox: ETFEndOffsetBox?
    var currentIndex = 0
    var currentOffset: Int

    init(
        storage: ETFBackingData,
        descriptor: ETFUnkeyedDescriptor,
        codingPath: [any CodingKey],
        endOffsetBox: ETFEndOffsetBox?
    ) {
        self.storage = storage
        self.descriptor = descriptor
        self.codingPath = codingPath
        self.endOffsetBox = endOffsetBox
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
            var reader = storage.makeReader(at: currentOffset)
            guard try reader.peekIsNil() else { return false }
            try reader.skipTerm(depth: 0)
            currentOffset = reader.index
            currentIndex += 1
            try finishIfAtEnd()
            return true
        }
    }

    mutating func decode(_ type: Bool.Type) throws -> Bool {
        try ensureNotAtEnd()
        guard case .terms = descriptor else {
            throw etfTypeMismatch(type, codingPath: codingPath)
        }
        var reader = storage.makeReader(at: currentOffset)
        guard let result = try reader.tryReadBoolTerm() else {
            throw etfTypeMismatch(type, codingPath: codingPath)
        }
        currentOffset = reader.index
        currentIndex += 1
        try finishIfAtEnd()
        return result
    }

    mutating func decode(_ type: String.Type) throws -> String {
        try ensureNotAtEnd()
        guard case .terms = descriptor else {
            throw etfTypeMismatch(type, codingPath: codingPath)
        }
        var reader = storage.makeReader(at: currentOffset)
        guard let result = try reader.tryReadStringOrBigIntTerm() else {
            throw etfTypeMismatch(type, codingPath: codingPath)
        }
        currentOffset = reader.index
        currentIndex += 1
        try finishIfAtEnd()
        return result
    }

    mutating func decode(_ type: Double.Type) throws -> Double {
        try ensureNotAtEnd()
        switch descriptor {
        case .byteString:
            var reader = storage.makeReader(at: currentOffset)
            let byte = try reader.readByte()
            currentOffset = reader.index
            currentIndex += 1
            return Double(byte)
        case .terms:
            var reader = storage.makeReader(at: currentOffset)
            guard let result = try reader.tryReadNumberTerm() else {
                throw etfTypeMismatch(type, codingPath: codingPath)
            }
            currentOffset = reader.index
            currentIndex += 1
            try finishIfAtEnd()
            return result
        }
    }

    mutating func decode(_ type: Float.Type) throws -> Float {
        let number = try decode(Double.self)
        guard number >= -Double(Float.greatestFiniteMagnitude),
              number <= Double(Float.greatestFiniteMagnitude)
        else { throw etfTypeMismatch(type, codingPath: codingPath) }
        return Float(number)
    }

    mutating func decode(_ type: Int.Type) throws -> Int { try decodeInteger(type) }
    mutating func decode(_ type: Int8.Type) throws -> Int8 { try decodeInteger(type) }
    mutating func decode(_ type: Int16.Type) throws -> Int16 { try decodeInteger(type) }
    mutating func decode(_ type: Int32.Type) throws -> Int32 { try decodeInteger(type) }
    mutating func decode(_ type: Int64.Type) throws -> Int64 { try decodeInteger(type) }
    mutating func decode(_ type: UInt.Type) throws -> UInt { try decodeInteger(type) }
    mutating func decode(_ type: UInt8.Type) throws -> UInt8 { try decodeInteger(type) }
    mutating func decode(_ type: UInt16.Type) throws -> UInt16 { try decodeInteger(type) }
    mutating func decode(_ type: UInt32.Type) throws -> UInt32 { try decodeInteger(type) }
    mutating func decode(_ type: UInt64.Type) throws -> UInt64 { try decodeInteger(type) }

    mutating func decode<Value: Decodable>(_ type: Value.Type) throws -> Value {
        try ensureNotAtEnd()
        switch descriptor {
        case .byteString:
            var reader = storage.makeReader(at: currentOffset)
            let byte = try reader.readByte()
            let result = try Value(
                from: ETFByteElementDecoder(byte: byte, codingPath: codingPath)
            )
            currentOffset = reader.index
            currentIndex += 1
            return result
        case .terms:
            if type == JSONValue.self {
                var reader = storage.makeReader(at: currentOffset)
                let parsed = try reader.parseJSONValue(depth: 0)
                if let result = parsed as? Value {
                    currentOffset = reader.index
                    currentIndex += 1
                    try finishIfAtEnd()
                    return result
                }
            }
            let childEnd = ETFEndOffsetBox()
            let decoder = ETFDecoderImplementation(
                storage: storage,
                offset: currentOffset,
                codingPath: codingPath,
                endOffsetBox: childEnd
            )
            let result = try Value(from: decoder)
            if childEnd.endOffset >= 0 {
                currentOffset = childEnd.endOffset
            } else {
                var reader = storage.makeReader(at: currentOffset)
                try reader.skipTerm(depth: 0)
                currentOffset = reader.index
            }
            currentIndex += 1
            try finishIfAtEnd()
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
        let childEnd = ETFEndOffsetBox()
        let decoder = ETFDecoderImplementation(
            storage: storage,
            offset: currentOffset,
            codingPath: codingPath,
            endOffsetBox: childEnd
        )
        let result = try decoder.container(keyedBy: type)
        if childEnd.endOffset >= 0 {
            currentOffset = childEnd.endOffset
        } else {
            var reader = storage.makeReader(at: currentOffset)
            try reader.skipTerm(depth: 0)
            currentOffset = reader.index
        }
        currentIndex += 1
        try finishIfAtEnd()
        return result
    }

    mutating func nestedUnkeyedContainer() throws -> any UnkeyedDecodingContainer {
        try ensureNotAtEnd()
        guard case .terms = descriptor else {
            throw etfTypeMismatch([Any].self, codingPath: codingPath)
        }
        let childEnd = ETFEndOffsetBox()
        let decoder = ETFDecoderImplementation(
            storage: storage,
            offset: currentOffset,
            codingPath: codingPath,
            endOffsetBox: childEnd
        )
        let result = try decoder.unkeyedContainer()
        if childEnd.endOffset >= 0 {
            currentOffset = childEnd.endOffset
        } else {
            var reader = storage.makeReader(at: currentOffset)
            try reader.skipTerm(depth: 0)
            currentOffset = reader.index
        }
        currentIndex += 1
        try finishIfAtEnd()
        return result
    }

    mutating func superDecoder() throws -> any Decoder {
        try ensureNotAtEnd()
        switch descriptor {
        case .byteString:
            var reader = storage.makeReader(at: currentOffset)
            let byte = try reader.readByte()
            currentOffset = reader.index
            currentIndex += 1
            return ETFByteElementDecoder(byte: byte, codingPath: codingPath)
        case .terms:
            let decoder = ETFDecoderImplementation(
                storage: storage,
                offset: currentOffset,
                codingPath: codingPath,
                endOffsetBox: nil
            )
            var reader = storage.makeReader(at: currentOffset)
            try reader.skipTerm(depth: 0)
            currentOffset = reader.index
            currentIndex += 1
            try finishIfAtEnd()
            return decoder
        }
    }

    private mutating func decodeInteger<Value: FixedWidthInteger>(_ type: Value.Type) throws -> Value {
        let number = try decode(Double.self)
        guard number.isFinite,
              number.rounded(.towardZero) == number,
              let result = Value(exactly: number)
        else { throw etfTypeMismatch(type, codingPath: codingPath) }
        return result
    }

    @inline(__always)
    private mutating func finishIfAtEnd() throws {
        guard currentIndex == descriptor.count else { return }
        if descriptor.hasListTail {
            var reader = storage.makeReader(at: currentOffset)
            guard try reader.readByte() == 106 else { // NIL_EXT tail
                throw GatewaySessionError.malformedPayload
            }
            endOffsetBox?.endOffset = reader.index
        } else {
            endOffsetBox?.endOffset = currentOffset
        }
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
    let endOffsetBox: ETFEndOffsetBox?

    func decodeNil() -> Bool {
        var reader = storage.makeReader(at: offset)
        guard (try? reader.peekIsNil()) == true else { return false }
        if endOffsetBox != nil, (try? reader.skipTerm(depth: 0)) != nil {
            endOffsetBox?.endOffset = reader.index
        }
        return true
    }

    func decode(_ type: Bool.Type) throws -> Bool {
        var reader = storage.makeReader(at: offset)
        guard let result = try reader.tryReadBoolTerm() else {
            throw etfTypeMismatch(type, codingPath: codingPath)
        }
        endOffsetBox?.endOffset = reader.index
        return result
    }

    func decode(_ type: String.Type) throws -> String {
        var reader = storage.makeReader(at: offset)
        guard let result = try reader.tryReadStringOrBigIntTerm() else {
            throw etfTypeMismatch(type, codingPath: codingPath)
        }
        endOffsetBox?.endOffset = reader.index
        return result
    }

    func decode(_ type: Double.Type) throws -> Double {
        var reader = storage.makeReader(at: offset)
        guard let result = try reader.tryReadNumberTerm() else {
            throw etfTypeMismatch(type, codingPath: codingPath)
        }
        endOffsetBox?.endOffset = reader.index
        return result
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
            var reader = storage.makeReader(at: offset)
            let value = try reader.parseJSONValue(depth: 0)
            if let result = value as? Value {
                endOffsetBox?.endOffset = reader.index
                return result
            }
        }
        return try Value(
            from: ETFDecoderImplementation(
                storage: storage,
                offset: offset,
                codingPath: codingPath,
                endOffsetBox: endOffsetBox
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

    @inline(__always)
    func matchesASCII(_ literal: StaticString, at offset: Int, length: Int) -> Bool {
        guard length == literal.utf8CodeUnitCount,
              offset >= 0,
              offset + length <= bytes.count,
              let base = bytes.baseAddress
        else { return false }
        return memcmp(base.advanced(by: offset), literal.utf8Start, length) == 0
    }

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

    /// Reads an ETF map key without allocating a `String` for common binary/atom
    /// keys. Returns `length == -1` (with `start` pointing to the key's ETF tag)
    /// when `decodeKeyString(entry:)` fallback is required.
    mutating func readMapKeySpan(depth: Int) throws -> (start: Int, length: Int) {
        guard depth <= 96 else { throw GatewaySessionError.malformedPayload }
        let tagOffset = index
        let tag = try readByte()
        switch tag {
        case 109: // BINARY_EXT
            let count = try checkedCount(readUInt32())
            let start = index
            try advance(by: count)
            return (start, count)
        case 100, 118: // ATOM_EXT / ATOM_UTF8_EXT
            let count = Int(try readUInt16())
            let start = index
            try advance(by: count)
            if matchesASCII("nil", at: start, length: count)
                || matchesASCII("undefined", at: start, length: count)
            {
                return (tagOffset, -1)
            }
            return (start, count)
        case 115, 119: // SMALL_ATOM_EXT / SMALL_ATOM_UTF8_EXT
            let count = Int(try readByte())
            let start = index
            try advance(by: count)
            if matchesASCII("nil", at: start, length: count)
                || matchesASCII("undefined", at: start, length: count)
            {
                return (tagOffset, -1)
            }
            return (start, count)
        case 107: // STRING_EXT
            let count = Int(try readUInt16())
            let start = index
            try advance(by: count)
            return (start, count)
        case 70:
            let value = Double(bitPattern: try readUInt64())
            guard value.isFinite else { throw GatewaySessionError.malformedPayload }
            return (tagOffset, -1)
        case 97:
            try advance(by: 1)
            return (tagOffset, -1)
        case 98:
            try advance(by: 4)
            return (tagOffset, -1)
        case 99:
            let string = try readString(count: 31).prefix { $0 != "\0" }
            guard Double(String(string))?.isFinite == true else {
                throw GatewaySessionError.malformedPayload
            }
            return (tagOffset, -1)
        case 110:
            _ = try readBigIntComponents(count: Int(readByte()))
            return (tagOffset, -1)
        case 111:
            _ = try readBigIntComponents(count: checkedCount(readUInt32()))
            return (tagOffset, -1)
        default:
            throw GatewaySessionError.malformedPayload
        }
    }

    func decodeKeyString(entry: ETFMapEntry) throws -> String {
        if entry.keyLength >= 0 {
            var copy = ETFByteReader(bytes: bytes, index: entry.keyStart)
            return try copy.readString(count: entry.keyLength)
        }
        var copy = ETFByteReader(bytes: bytes, index: entry.keyStart)
        return try copy.readMapKey(depth: 1)
    }

    mutating func peekIsNil() throws -> Bool {
        let saved = index
        defer { index = saved }
        let tag = try readByte()
        let count: Int
        switch tag {
        case 100, 118:
            count = Int(try readUInt16())
        case 115, 119:
            count = Int(try readByte())
        default:
            return false
        }
        let start = index
        try advance(by: count)
        return matchesASCII("nil", at: start, length: count)
            || matchesASCII("null", at: start, length: count)
            || matchesASCII("undefined", at: start, length: count)
    }

    mutating func tryReadBoolTerm() throws -> Bool? {
        let tag = try readByte()
        let count: Int
        switch tag {
        case 100, 118:
            count = Int(try readUInt16())
        case 115, 119:
            count = Int(try readByte())
        default:
            return nil
        }
        let start = index
        try advance(by: count)
        if matchesASCII("true", at: start, length: count) { return true }
        if matchesASCII("false", at: start, length: count) { return false }
        return nil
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
            let count = Int(try readUInt16())
            let start = index
            guard !isKeywordAtom(at: start, length: count) else {
                try advance(by: count)
                return nil
            }
            return try readString(count: count)
        case 115, 119: // SMALL_ATOM_EXT / SMALL_ATOM_UTF8_EXT
            let count = Int(try readByte())
            let start = index
            guard !isKeywordAtom(at: start, length: count) else {
                try advance(by: count)
                return nil
            }
            return try readString(count: count)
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

    @inline(__always)
    private func isKeywordAtom(at start: Int, length: Int) -> Bool {
        switch length {
        case 3:
            matchesASCII("nil", at: start, length: 3)
        case 4:
            matchesASCII("true", at: start, length: 4)
                || matchesASCII("null", at: start, length: 4)
        case 5:
            matchesASCII("false", at: start, length: 5)
        case 9:
            matchesASCII("undefined", at: start, length: 9)
        default:
            false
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

    @inline(__always)
    mutating func readByte() throws -> UInt8 {
        guard index < bytes.count, let baseAddress = bytes.baseAddress else {
            throw GatewaySessionError.malformedPayload
        }
        let value = baseAddress.advanced(by: index).pointee
        index += 1
        return value
    }

    @inline(__always)
    mutating func readUInt16() throws -> UInt16 {
        guard bytes.count >= 2, index <= bytes.count - 2, let baseAddress = bytes.baseAddress else {
            throw GatewaySessionError.malformedPayload
        }
        let pointer = baseAddress.advanced(by: index)
        index += 2
        return (UInt16(pointer.pointee) << 8) | UInt16(pointer.advanced(by: 1).pointee)
    }

    @inline(__always)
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

    @inline(__always)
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

    @inline(__always)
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
