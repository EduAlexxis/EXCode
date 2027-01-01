import CommonCrypto
import Foundation
import Security

/// Rewrites a .p12 in the newer format (PBES2 with AES, as OpenSSL 3 writes it) in the older one (triple DES with a
/// SHA-1 check), which every iOS version and the `security` tool inside macOS can read.
nonisolated enum ModernPKCS12 {
    /// Nil when `data` isn't in the newer format, can't be followed, or `password` is wrong.
    static func legacy(_ data: Data, password: String) -> Data? {
        try? convert(data, password: password)
    }

    private struct Unreadable: Error {}

    private static func convert(_ data: Data, password: String) throws -> Data {
        let pfx = try DER.read(data).children()
        guard pfx.count >= 2 else { throw Unreadable() }
        let safe = try pfx[1].children()
        guard safe.count == 2, safe[0].content == OID.data else { throw Unreadable() }
        let authenticated = try safe[1].only().content
        if pfx.count == 3 { try check(pfx[2], of: authenticated, password: password) }

        var bags: [Data] = []
        var wasModern = false
        for info in try DER.read(authenticated).children() {
            let parts = try info.children()
            guard parts.count == 2 else { throw Unreadable() }
            var contents: Data
            if parts[0].content == OID.data {
                contents = try parts[1].only().content
            } else if parts[0].content == OID.encryptedData {
                let encrypted = try parts[1].only().children()
                guard encrypted.count >= 2 else { throw Unreadable() }
                let fields = try encrypted[1].children()
                guard fields.count == 3 else { throw Unreadable() }
                contents = try decrypt(fields[2].content, with: fields[1], password: password)
                wasModern = true
            } else {
                throw Unreadable()
            }
            for bag in try DER.read(contents).children() {
                let fields = try bag.children()
                guard fields.count >= 2 else { throw Unreadable() }
                let key: Data
                if fields[0].content == OID.shroudedKeyBag {
                    let shrouded = try fields[1].only().children()
                    guard shrouded.count == 2 else { throw Unreadable() }
                    key = try decrypt(shrouded[1].content, with: shrouded[0], password: password)
                    wasModern = true
                } else if fields[0].content == OID.keyBag {
                    key = try fields[1].only().raw
                } else {
                    // Certificates stay as they are, with the attributes that tie them to their key.
                    bags.append(bag.raw)
                    continue
                }
                let attributes = fields.count > 2 ? fields[2].raw : Data()
                bags.append(try DER.sequence(
                    DER.oid(OID.shroudedKeyBag), DER.node(0xA0, shroud(key, password: password)), attributes
                ))
            }
        }
        guard wasModern else { throw Unreadable() }

        let contents = DER.sequence(bags.reduce(Data(), +))
        let info = DER.sequence(DER.oid(OID.data), DER.node(0xA0, DER.node(0x04, contents)))
        let rewritten = DER.sequence(info)
        let salt = random(8)
        let rounds = 2048
        let key = derive(.sha1, id: 3, password: password, salt: salt, rounds: rounds, count: 20)
        let mac = DER.sequence(
            DER.sequence(DER.sequence(DER.oid(OID.sha1), DER.node(0x05, Data())), DER.node(0x04, Hash.sha1.mac(rewritten, key: key))),
            DER.node(0x04, salt),
            DER.integer(rounds)
        )
        return DER.sequence(
            DER.integer(3), DER.sequence(DER.oid(OID.data), DER.node(0xA0, DER.node(0x04, rewritten))), mac
        )
    }

    /// Throws unless the file's integrity check agrees with the password.
    private static func check(_ node: DER, of content: Data, password: String) throws {
        let fields = try node.children()
        guard fields.count >= 2 else { throw Unreadable() }
        let digest = try fields[0].children()
        guard digest.count == 2, let algorithm = try digest[0].children().first?.content,
              let hash = algorithm == OID.sha1 ? Hash.sha1 : algorithm == OID.sha256 ? .sha256
              : algorithm == OID.sha384 ? .sha384 : algorithm == OID.sha512 ? .sha512 : nil
        else { throw Unreadable() }
        let rounds = fields.count > 2 ? try fields[2].number() : 1
        let key = derive(hash, id: 3, password: password, salt: fields[1].content, rounds: rounds, count: hash.length)
        guard hash.mac(content, key: key) == digest[1].content else { throw Unreadable() }
    }

    /// PBES2: a key from PBKDF2, then AES in CBC mode.
    private static func decrypt(_ data: Data, with algorithm: DER, password: String) throws -> Data {
        let fields = try algorithm.children()
        guard fields.count == 2, fields[0].content == OID.pbes2 else { throw Unreadable() }
        let schemes = try fields[1].children()
        guard schemes.count == 2 else { throw Unreadable() }
        let derivation = try schemes[0].children()
        let cipher = try schemes[1].children()
        guard derivation.count == 2, derivation[0].content == OID.pbkdf2, cipher.count == 2 else { throw Unreadable() }
        let parameters = try derivation[1].children()
        guard parameters.count >= 2 else { throw Unreadable() }

        var prf = kCCPRFHmacAlgSHA1
        if let named = parameters.dropFirst(2).first(where: { $0.tag == 0x30 }) {
            switch try named.children().first?.content {
            case OID.hmacSHA1: prf = kCCPRFHmacAlgSHA1
            case OID.hmacSHA256: prf = kCCPRFHmacAlgSHA256
            case OID.hmacSHA384: prf = kCCPRFHmacAlgSHA384
            case OID.hmacSHA512: prf = kCCPRFHmacAlgSHA512
            default: throw Unreadable()
            }
        }
        let length: Int
        switch cipher[0].content {
        case OID.aes128: length = kCCKeySizeAES128
        case OID.aes192: length = kCCKeySizeAES192
        case OID.aes256: length = kCCKeySizeAES256
        default: throw Unreadable()
        }
        let salt = [UInt8](parameters[0].content)
        var key = [UInt8](repeating: 0, count: length)
        let rounds = try parameters[1].number()
        guard CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2), password, password.utf8.count, salt, salt.count,
            CCPseudoRandomAlgorithm(prf), UInt32(rounds), &key, length
        ) == kCCSuccess else { throw Unreadable() }
        return try crypt(kCCDecrypt, kCCAlgorithmAES, block: kCCBlockSizeAES128, data, key: Data(key), iv: cipher[1].content)
    }

    /// A private key, locked the older way.
    private static func shroud(_ key: Data, password: String) throws -> Data {
        let salt = random(8)
        let rounds = 2048
        let secret = derive(.sha1, id: 1, password: password, salt: salt, rounds: rounds, count: 24)
        let iv = derive(.sha1, id: 2, password: password, salt: salt, rounds: rounds, count: 8)
        let locked = try crypt(kCCEncrypt, kCCAlgorithm3DES, block: kCCBlockSize3DES, key, key: secret, iv: iv)
        return DER.sequence(
            DER.sequence(DER.oid(OID.tripleDES), DER.sequence(DER.node(0x04, salt), DER.integer(rounds))),
            DER.node(0x04, locked)
        )
    }

    private static func crypt(
        _ operation: Int, _ algorithm: Int, block: Int, _ data: Data, key: Data, iv: Data
    ) throws -> Data {
        guard iv.count == block else { throw Unreadable() }
        var output = [UInt8](repeating: 0, count: data.count + block)
        var count = 0
        let status = CCCrypt(
            CCOperation(operation), CCAlgorithm(algorithm), CCOptions(kCCOptionPKCS7Padding),
            [UInt8](key), key.count, [UInt8](iv), [UInt8](data), data.count, &output, output.count, &count
        )
        guard status == kCCSuccess else { throw Unreadable() }
        return Data(output.prefix(count))
    }

    /// The key derivation of PKCS #12 itself (RFC 7292, appendix B).
    private static func derive(
        _ hash: Hash, id: UInt8, password: String, salt: Data, rounds: Int, count: Int
    ) -> Data {
        let block = hash.block
        func filled(_ bytes: [UInt8]) -> [UInt8] {
            guard !bytes.isEmpty else { return [] }
            return (0 ..< block * ((bytes.count + block - 1) / block)).map { bytes[$0 % bytes.count] }
        }
        // The password as UTF-16, high byte first, with its closing zero.
        let unicode = (Array(password.utf16) + [0]).flatMap { [UInt8($0 >> 8), UInt8($0 & 0xff)] }
        var input = filled([UInt8](salt)) + filled(unicode)
        var result: [UInt8] = []
        while result.count < count {
            var digest = hash.digest([UInt8](repeating: id, count: block) + input)
            for _ in 1 ..< max(rounds, 1) { digest = hash.digest(digest) }
            result += digest
            let addend = (0 ..< block).map { digest[$0 % digest.count] }
            for start in stride(from: 0, to: input.count, by: block) {
                var carry = 1
                for offset in stride(from: block - 1, through: 0, by: -1) {
                    let sum = Int(input[start + offset]) + Int(addend[offset]) + carry
                    input[start + offset] = UInt8(sum & 0xff)
                    carry = sum >> 8
                }
            }
        }
        return Data(result.prefix(count))
    }

    private static func random(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }

    private enum Hash {
        case sha1, sha256, sha384, sha512

        var length: Int {
            switch self {
            case .sha1: 20
            case .sha256: 32
            case .sha384: 48
            case .sha512: 64
            }
        }

        var block: Int { self == .sha384 || self == .sha512 ? 128 : 64 }

        func digest(_ input: [UInt8]) -> [UInt8] {
            var output = [UInt8](repeating: 0, count: length)
            let count = CC_LONG(input.count)
            switch self {
            case .sha1: _ = CC_SHA1(input, count, &output)
            case .sha256: _ = CC_SHA256(input, count, &output)
            case .sha384: _ = CC_SHA384(input, count, &output)
            case .sha512: _ = CC_SHA512(input, count, &output)
            }
            return output
        }

        func mac(_ data: Data, key: Data) -> Data {
            let algorithm = switch self {
            case .sha1: kCCHmacAlgSHA1
            case .sha256: kCCHmacAlgSHA256
            case .sha384: kCCHmacAlgSHA384
            case .sha512: kCCHmacAlgSHA512
            }
            var output = [UInt8](repeating: 0, count: length)
            CCHmac(CCHmacAlgorithm(algorithm), [UInt8](key), key.count, [UInt8](data), data.count, &output)
            return Data(output)
        }
    }

    private enum OID {
        static let data = Data([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 7, 1])
        static let encryptedData = Data([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 7, 6])
        static let keyBag = Data([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 12, 10, 1, 1])
        static let shroudedKeyBag = Data([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 12, 10, 1, 2])
        static let tripleDES = Data([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 12, 1, 3])
        static let pbes2 = Data([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 5, 13])
        static let pbkdf2 = Data([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 5, 12])
        static let hmacSHA1 = Data([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 2, 7])
        static let hmacSHA256 = Data([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 2, 9])
        static let hmacSHA384 = Data([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 2, 10])
        static let hmacSHA512 = Data([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 2, 11])
        static let sha1 = Data([0x2b, 0x0e, 3, 2, 26])
        static let sha256 = Data([0x60, 0x86, 0x48, 1, 0x65, 3, 4, 2, 1])
        static let sha384 = Data([0x60, 0x86, 0x48, 1, 0x65, 3, 4, 2, 2])
        static let sha512 = Data([0x60, 0x86, 0x48, 1, 0x65, 3, 4, 2, 3])
        static let aes128 = Data([0x60, 0x86, 0x48, 1, 0x65, 3, 4, 1, 2])
        static let aes192 = Data([0x60, 0x86, 0x48, 1, 0x65, 3, 4, 1, 22])
        static let aes256 = Data([0x60, 0x86, 0x48, 1, 0x65, 3, 4, 1, 42])
    }

    /// One element of a DER file. Anything cut short or of unknown length is refused.
    private struct DER {
        let tag: UInt8
        let content: Data
        let raw: Data

        static func read(_ data: Data) throws -> DER {
            var rest = [UInt8](data)[...]
            return try next(&rest)
        }

        private static func next(_ bytes: inout ArraySlice<UInt8>) throws -> DER {
            let start = bytes
            guard let tag = bytes.popFirst(), let first = bytes.popFirst() else { throw Unreadable() }
            var length = Int(first)
            if first & 0x80 != 0 {
                let size = Int(first & 0x7f)
                guard (1 ... 4).contains(size), bytes.count >= size else { throw Unreadable() }
                length = bytes.prefix(size).reduce(0) { $0 << 8 | Int($1) }
                bytes = bytes.dropFirst(size)
            }
            guard bytes.count >= length else { throw Unreadable() }
            let content = Data(bytes.prefix(length))
            bytes = bytes.dropFirst(length)
            return DER(tag: tag, content: content, raw: Data(start.prefix(start.count - bytes.count)))
        }

        func children() throws -> [DER] {
            var rest = [UInt8](content)[...]
            var result: [DER] = []
            while !rest.isEmpty { result.append(try Self.next(&rest)) }
            return result
        }

        func only() throws -> DER {
            guard let child = try children().first else { throw Unreadable() }
            return child
        }

        /// A count of rounds, kept within reason so that a damaged file can't stall the app.
        func number() throws -> Int {
            guard tag == 0x02, content.count <= 4 else { throw Unreadable() }
            let value = content.reduce(0) { $0 << 8 | Int($1) }
            guard (1 ... 5_000_000).contains(value) else { throw Unreadable() }
            return value
        }

        static func node(_ tag: UInt8, _ content: Data) -> Data {
            var result = Data([tag])
            if content.count < 128 {
                result.append(UInt8(content.count))
            } else {
                var length = content.count
                var bytes: [UInt8] = []
                while length > 0 {
                    bytes.insert(UInt8(length & 0xff), at: 0)
                    length >>= 8
                }
                result.append(0x80 | UInt8(bytes.count))
                result.append(contentsOf: bytes)
            }
            return result + content
        }

        static func sequence(_ parts: Data...) -> Data { node(0x30, parts.reduce(Data(), +)) }
        static func oid(_ value: Data) -> Data { node(0x06, value) }

        static func integer(_ value: Int) -> Data {
            var bytes: [UInt8] = []
            var rest = value
            repeat {
                bytes.insert(UInt8(rest & 0xff), at: 0)
                rest >>= 8
            } while rest > 0
            if bytes[0] & 0x80 != 0 { bytes.insert(0, at: 0) }
            return node(0x02, Data(bytes))
        }
    }
}
