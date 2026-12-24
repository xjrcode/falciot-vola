import CryptoKit
import Foundation
import Security

/// A signed token (JWS in its compact form, `header.payload.signature`), read, checked and signed again here, on the Mac.
///
/// Reading one says nothing about who wrote it: anybody can write a token that says anything. So decoding never says
/// "valid"; only `check` does, and only with the key.
struct JWT: Equatable, Sendable {
    var header: String
    var payload: String
    var signature: Data
    /// What was signed: the first two parts as they came.
    var signingInput: String
    /// `alg` and `kid` of the header.
    var algorithm: String
    var keyID: String?

    /// The token in a text that is one, with or without `Bearer` before it.
    static func find(_ text: String) -> String? {
        let t = bare(text)
        // Three parts before anything is decoded: this is asked of every value a menu is opened on.
        guard t.utf8.count >= 16, t.utf8.filter({ $0 == 0x2E }).count == 2, (try? decode(t)) != nil else { return nil }
        return t
    }

    private static func bare(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let r = t.range(of: "Bearer ", options: [.caseInsensitive, .anchored]) else { return t }
        return t[r.upperBound...].trimmingCharacters(in: .whitespaces)
    }

    static func decode(_ text: String) throws(ConversionError) -> JWT {
        let token = bare(text)
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 5 { throw ConversionError(L("Es un token cifrado (JWE): sin su clave no se puede leer")) }
        guard parts.count == 3 else { throw ConversionError(L("Un JWT tiene tres partes separadas por puntos")) }
        func part(_ i: Int, _ name: String) throws(ConversionError) -> Data {
            do { return try Base64Text.decode(parts[i]) } catch { throw ConversionError("\(name): \(error.message)") }
        }
        let header = try part(0, L("Cabecera")), payload = try part(1, L("Contenido")), signature = try part(2, L("Firma"))
        guard let head = (try? JSONSerialization.jsonObject(with: header)) as? [String: Any], let alg = head["alg"] as? String else {
            throw ConversionError(L("La cabecera no es la de un JWT"))
        }
        guard let body = String(data: payload, encoding: .utf8) else { throw ConversionError(L("El contenido no es texto")) }
        return JWT(header: String(decoding: header, as: UTF8.self), payload: body, signature: signature,
                   signingInput: parts[0] + "." + parts[1], algorithm: alg, keyID: head["kid"] as? String)
    }

    // MARK: Dates

    /// The dates of the payload that the standard gives a meaning, in seconds since 1970.
    struct Dates: Equatable, Sendable {
        var expires: Int64?, notBefore: Int64?, issued: Int64?

        init(payload: String) {
            let body = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any]
            func seconds(_ name: String) -> Int64? {
                // A Boolean is an NSNumber too. Past the year 3 million there is no date to write.
                guard let n = body?[name] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), abs(n.doubleValue) < 1e14 else { return nil }
                return Int64(n.doubleValue.rounded(.down))
            }
            expires = seconds("exp"); notBefore = seconds("nbf"); issued = seconds("iat")
        }

        enum State: Equatable { case none, expired, notYet, current }
        /// What the dates say at `now`; the signature is another matter.
        func state(now: Date = Date()) -> State {
            let t = now.timeIntervalSince1970
            if let expires, Double(expires) <= t { return .expired }
            if let notBefore, Double(notBefore) > t { return .notYet }
            return expires == nil && notBefore == nil ? .none : .current
        }
    }

    // MARK: Signature

    static let secretAlgorithms = ["HS256", "HS384", "HS512"]
    var usesSecret: Bool { Self.secretAlgorithms.contains(algorithm) }

    /// What the check of the signature said. Until a key is given it is "not checked", never "valid".
    enum Check: Equatable, Sendable { case notChecked, valid, invalid, problem(String) }

    /// With the shared secret (HS256, HS384, HS512).
    func check(secret: Data) -> Check {
        guard !secret.isEmpty else { return .notChecked }
        guard let mac = Self.mac(algorithm, Data(signingInput.utf8), secret) else {
            return .problem(String(format: L("La firma %@ no se comprueba con un secreto"), algorithm))
        }
        return Self.same(mac, signature) ? .valid : .invalid
    }

    /// With the public key of who signed it (RS, PS, ES and EdDSA): PEM, a certificate, a JWK or a JWKS.
    func check(publicKey text: String) -> Check {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .notChecked }
        do {
            let ok = try PublicKey.read(text, keyID: keyID).verifies(signature, of: Data(signingInput.utf8), algorithm: algorithm)
            return ok ? .valid : .invalid
        } catch { return .problem(error.localizedDescription) }
    }

    private static func mac(_ algorithm: String, _ data: Data, _ secret: Data) -> Data? {
        let key = SymmetricKey(data: secret)
        switch algorithm {
        case "HS256": return Data(HMAC<SHA256>.authenticationCode(for: data, using: key))
        case "HS384": return Data(HMAC<SHA384>.authenticationCode(for: data, using: key))
        case "HS512": return Data(HMAC<SHA512>.authenticationCode(for: data, using: key))
        default: return nil
        }
    }

    /// Compared in full, whatever differs first.
    private static func same(_ a: Data, _ b: Data) -> Bool {
        a.count == b.count && zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    /// A new token with this header and payload (JSON, written with any spacing) and `algorithm`, which the header is
    /// made to say.
    static func sign(header: String, payload: String, algorithm: String, secret: Data) throws(ConversionError) -> String {
        guard !secret.isEmpty else { throw ConversionError(L("Escribe el secreto con el que firmar")) }
        guard case .object(var fields)? = try? OrderedJSON.parse(header) else { throw ConversionError(L("La cabecera no es un objeto JSON")) }
        var head = header
        if fields.first(where: { $0.key == "alg" })?.value != .string(algorithm) {
            if let i = fields.firstIndex(where: { $0.key == "alg" }) { fields[i].value = .string(algorithm) }
            else { fields.insert(KeyVal(key: "alg", value: .string(algorithm)), at: 0) }
            head = JSONValue.object(fields).prettyJSON()
        }
        func part(_ json: String, _ name: String) throws(ConversionError) -> String {
            do { return Base64Text.encode(Data(try JSONText.minify(json).utf8), urlSafe: true, padding: false) }
            catch { throw ConversionError("\(name): \(error.message)") }
        }
        let input = try part(head, L("Cabecera")) + "." + part(payload, L("Contenido"))
        guard let mac = mac(algorithm, Data(input.utf8), secret) else { throw ConversionError(L("Vola solo firma con HS256, HS384 o HS512")) }
        return input + "." + Base64Text.encode(mac, urlSafe: true, padding: false)
    }
}

// MARK: - Public keys

/// The public keys a signature is checked with. CryptoKit and Security do the arithmetic; here the key is only found in
/// what was pasted.
enum PublicKey {
    case rsa(SecKey)
    case p256(P256.Signing.PublicKey), p384(P384.Signing.PublicKey), p521(P521.Signing.PublicKey)
    case ed25519(Curve25519.Signing.PublicKey)

    private static var unreadable: ConversionError { ConversionError(L("No es una clave pública que Vola entienda (PEM, certificado, JWK o JWKS)")) }

    static func read(_ text: String, keyID: String? = nil) throws -> PublicKey {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("{") { return try jwk(t, keyID: keyID) }
        guard let begin = t.range(of: #"-----BEGIN [A-Z0-9 ]+-----"#, options: .regularExpression),
              let end = t.range(of: "-----END ", range: begin.upperBound..<t.endIndex),
              let der = try? Base64Text.decode(String(t[begin.upperBound..<end.lowerBound])) else { throw unreadable }
        let label = t[begin].dropFirst(11).dropLast(5)
        if label.contains("PRIVATE") { throw ConversionError(L("Esto es una clave privada: para comprobar la firma se usa la pública")) }
        switch label {
        case "RSA PUBLIC KEY": return try rsa(der)
        case "CERTIFICATE":
            guard let c = SecCertificateCreateWithData(nil, der as CFData), let key = SecCertificateCopyKey(c),
                  let bytes = SecKeyCopyExternalRepresentation(key, nil) as Data? else { throw unreadable }
            // An EC key comes out as its point, an RSA one as its PKCS #1 form.
            return bytes.first == 0x04 ? try point(bytes) : .rsa(key)
        case "PUBLIC KEY": return try subjectPublicKeyInfo(der)
        default: throw unreadable
        }
    }

    private static func rsa(_ pkcs1: Data) throws -> PublicKey {
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary
        guard let key = SecKeyCreateWithData(pkcs1 as CFData, attributes, nil) else { throw unreadable }
        return .rsa(key)
    }

    /// A point of P-256, P-384 or P-521 (04, x, y), told apart by its length.
    private static func point(_ x963: Data) throws -> PublicKey {
        switch x963.count {
        case 65: return .p256(try P256.Signing.PublicKey(x963Representation: x963))
        case 97: return .p384(try P384.Signing.PublicKey(x963Representation: x963))
        case 133: return .p521(try P521.Signing.PublicKey(x963Representation: x963))
        default: throw unreadable
        }
    }

    /// `SEQUENCE { SEQUENCE { algorithm, … }, BIT STRING }`: what `BEGIN PUBLIC KEY` holds.
    private static func subjectPublicKeyInfo(_ der: Data) throws -> PublicKey {
        var outer = DER(der)
        guard var info = outer.next(0x30).map(DER.init), var kind = info.next(0x30).map(DER.init), let id = kind.next(0x06),
              let bits = info.next(0x03), bits.first == 0 else { throw unreadable }
        let key = Data(bits.dropFirst())
        switch [UInt8](id) {
        case [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01]: return try rsa(key)
        case [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]: return try point(key)
        case [0x2B, 0x65, 0x70]: return .ed25519(try Curve25519.Signing.PublicKey(rawRepresentation: key))
        default: throw unreadable
        }
    }

    private static func jwk(_ text: String, keyID: String?) throws -> PublicKey {
        guard var key = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { throw unreadable }
        if let keys = key["keys"] as? [[String: Any]] {
            // A set: the key the token names, or the only one.
            guard let one = keys.first(where: { keyID != nil && $0["kid"] as? String == keyID }) ?? (keys.count == 1 ? keys[0] : nil) else {
                throw ConversionError(L("Ninguna clave del conjunto es la que dice el token (kid)"))
            }
            key = one
        }
        func bytes(_ name: String) throws -> Data {
            guard let s = key[name] as? String, let d = try? Base64Text.decode(s), !d.isEmpty else { throw unreadable }
            return d
        }
        switch key["kty"] as? String {
        case "RSA": return try rsa(DER.sequence([DER.integer(try bytes("n")), DER.integer(try bytes("e"))]))
        case "EC":
            // Each coordinate has the length of its curve, zeros first.
            guard let size = ["P-256": 32, "P-384": 48, "P-521": 66][key["crv"] as? String ?? ""] else { throw unreadable }
            func coordinate(_ name: String) throws -> Data {
                let d = try bytes(name)
                guard d.count <= size else { throw unreadable }
                return Data(count: size - d.count) + d
            }
            return try point(Data([0x04]) + coordinate("x") + coordinate("y"))
        case "OKP" where key["crv"] as? String == "Ed25519": return .ed25519(try Curve25519.Signing.PublicKey(rawRepresentation: try bytes("x")))
        default: throw unreadable
        }
    }

    func verifies(_ signature: Data, of data: Data, algorithm: String) throws -> Bool {
        switch (self, algorithm) {
        case (.rsa(let key), _):
            let kinds: [String: SecKeyAlgorithm] = [
                "RS256": .rsaSignatureMessagePKCS1v15SHA256, "RS384": .rsaSignatureMessagePKCS1v15SHA384, "RS512": .rsaSignatureMessagePKCS1v15SHA512,
                "PS256": .rsaSignatureMessagePSSSHA256, "PS384": .rsaSignatureMessagePSSSHA384, "PS512": .rsaSignatureMessagePSSSHA512,
            ]
            if let kind = kinds[algorithm] { return SecKeyVerifySignature(key, kind, data as CFData, signature as CFData, nil) }
        case (.p256(let key), "ES256"):
            return (try? P256.Signing.ECDSASignature(rawRepresentation: signature)).map { key.isValidSignature($0, for: data) } ?? false
        case (.p384(let key), "ES384"):
            return (try? P384.Signing.ECDSASignature(rawRepresentation: signature)).map { key.isValidSignature($0, for: data) } ?? false
        case (.p521(let key), "ES512"):
            return (try? P521.Signing.ECDSASignature(rawRepresentation: signature)).map { key.isValidSignature($0, for: data) } ?? false
        case (.ed25519(let key), "EdDSA"), (.ed25519(let key), "Ed25519"):
            return key.isValidSignature(signature, for: data)
        default: break
        }
        throw ConversionError(String(format: L("Esta clave no es del tipo que pide la firma %@"), algorithm))
    }
}

/// The little of DER that finding a key takes: reading one element after another, and writing the two numbers of an RSA key.
struct DER {
    private var bytes: [UInt8]
    private var at = 0
    init(_ d: Data) { bytes = [UInt8](d) }

    /// The content of the next element when it is a `tag`; nil when it is another, or the bytes end before it does.
    mutating func next(_ tag: UInt8) -> Data? {
        guard at + 1 < bytes.count, bytes[at] == tag else { return nil }
        var i = at + 2, length = Int(bytes[at + 1])
        if length >= 0x80 {
            let n = length - 0x80
            guard (1...3).contains(n), i + n <= bytes.count else { return nil }
            length = bytes[i..<i + n].reduce(0) { $0 << 8 | Int($1) }
            i += n
        }
        guard i + length <= bytes.count else { return nil }
        at = i + length
        return Data(bytes[i..<i + length])
    }

    private static func element(_ tag: UInt8, _ content: Data) -> Data {
        var head = [tag]
        let n = content.count
        if n < 0x80 { head.append(UInt8(n)) }
        else if n < 0x100 { head += [0x81, UInt8(n)] }
        else { head += [0x82, UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)] }
        return Data(head) + content
    }

    /// A positive number: without zeros before it but the one that says it is not negative.
    static func integer(_ d: Data) -> Data {
        var b = [UInt8](d.drop { $0 == 0 })
        if b.isEmpty || b[0] >= 0x80 { b.insert(0, at: 0) }
        return element(0x02, Data(b))
    }

    static func sequence(_ parts: [Data]) -> Data { element(0x30, parts.reduce(Data(), +)) }
}
