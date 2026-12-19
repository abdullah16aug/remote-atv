import Foundation
import Security
import Network

struct RSAPublicKeyComponents {
    let modulus: Data
    let exponent: Data
}

final class CertificateManager {
    static let shared = CertificateManager()

    private let identityLabel = "com.westinghouse.remote.client.identity"
    private let keyTag = "com.westinghouse.remote.client.rsakey"

    private init() {}

    func getOrCreateIdentity() throws -> SecIdentity {
        if let existing = loadIdentity() {
            return existing
        }
        return try createAndStoreIdentity()
    }

    func clientRSAComponents() throws -> RSAPublicKeyComponents {
        let identity = try getOrCreateIdentity()
        var certRef: SecCertificate?
        let status = SecIdentityCopyCertificate(identity, &certRef)
        guard status == errSecSuccess, let cert = certRef else {
            throw CertificateError.identityUnavailable
        }
        return try extractRSAComponents(from: cert)
    }

    func extractRSAComponents(from certificate: SecCertificate) throws -> RSAPublicKeyComponents {
        guard let publicKey = SecCertificateCopyKey(certificate) else {
            throw CertificateError.publicKeyExtractionFailed
        }
        var error: Unmanaged<CFError>?
        guard let rawKey = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            throw error?.takeRetainedValue() ?? CertificateError.publicKeyExtractionFailed
        }
        return try parsePKCS1RSAPublicKey(rawKey)
    }

    func makeTLSParameters(
        onServerCertificate: ((SecCertificate) -> Void)? = nil
    ) throws -> NWParameters {
        let identity = try getOrCreateIdentity()
        let tlsOptions = NWProtocolTLS.Options()

        guard let secIdentity = sec_identity_create(identity) else {
            throw CertificateError.identityUnavailable
        }
        sec_protocol_options_set_local_identity(tlsOptions.securityProtocolOptions, secIdentity)

        let verifyQueue = DispatchQueue(label: "com.westinghouse.remote.tls.verify")
        sec_protocol_options_set_verify_block(tlsOptions.securityProtocolOptions, { _, trustRef, complete in
            let trust = sec_trust_copy_ref(trustRef).takeRetainedValue()
            if let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
               let serverCert = chain.first {
                onServerCertificate?(serverCert)
            }
            // Android TV devices use self-signed certificates on the local network.
            complete(true)
        }, verifyQueue)

        return NWParameters(tls: tlsOptions, tcp: .init())
    }

    // MARK: - Keychain

    private func loadIdentity() -> SecIdentity? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecAttrLabel as String: identityLabel,
            kSecReturnRef as String: true
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let identity = item else {
            return nil
        }
        return (identity as! SecIdentity)
    }

    private func createAndStoreIdentity() throws -> SecIdentity {
        let tagData = Data(keyTag.utf8)

        // Remove any stale key/cert first
        SecItemDelete([
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: tagData
        ] as CFDictionary)
        SecItemDelete([
            kSecClass as String: kSecClassCertificate,
            kSecAttrLabel as String: identityLabel
        ] as CFDictionary)

        let keyAttributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: tagData,
                kSecAttrLabel as String: identityLabel
            ]
        ]

        var keyError: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(keyAttributes as CFDictionary, &keyError),
              let publicKey = SecKeyCopyPublicKey(privateKey) else {
            throw keyError?.takeRetainedValue() ?? CertificateError.keyGenerationFailed
        }

        var pubError: Unmanaged<CFError>?
        guard let publicKeyPKCS1 = SecKeyCopyExternalRepresentation(publicKey, &pubError) as Data? else {
            throw pubError?.takeRetainedValue() ?? CertificateError.publicKeyExtractionFailed
        }

        let certDER = try buildSelfSignedX509Certificate(
            privateKey: privateKey,
            publicKeyPKCS1: publicKeyPKCS1,
            commonName: "WestinghouseTVRemote"
        )

        guard let certificate = SecCertificateCreateWithData(nil, certDER as CFData) else {
            throw CertificateError.certificateCreationFailed
        }

        let certQuery: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: certificate,
            kSecAttrLabel as String: identityLabel
        ]
        let certStatus = SecItemAdd(certQuery as CFDictionary, nil)
        guard certStatus == errSecSuccess else {
            throw CertificateError.keychainSaveFailed(certStatus)
        }

        guard let identity = loadIdentity() else {
            throw CertificateError.identityUnavailable
        }
        return identity
    }

    // MARK: - PKCS#1 RSA Public Key Parser

    private func parsePKCS1RSAPublicKey(_ data: Data) throws -> RSAPublicKeyComponents {
        var offset = 0
        guard try readTag(data, offset: &offset) == 0x30 else {
            throw CertificateError.invalidASN1
        }
        _ = try readLength(data, offset: &offset)

        guard try readTag(data, offset: &offset) == 0x02 else {
            throw CertificateError.invalidASN1
        }
        let modLen = try readLength(data, offset: &offset)
        guard offset + modLen <= data.count else { throw CertificateError.invalidASN1 }
        let rawModulus = data.subdata(in: offset..<(offset + modLen))
        offset += modLen

        guard try readTag(data, offset: &offset) == 0x02 else {
            throw CertificateError.invalidASN1
        }
        let expLen = try readLength(data, offset: &offset)
        guard offset + expLen <= data.count else { throw CertificateError.invalidASN1 }
        let rawExponent = data.subdata(in: offset..<(offset + expLen))

        return RSAPublicKeyComponents(
            modulus: stripLeadingZeros(rawModulus),
            exponent: stripLeadingZeros(rawExponent)
        )
    }

    private func stripLeadingZeros(_ data: Data) -> Data {
        var idx = data.startIndex
        while idx < data.endIndex - 1 && data[idx] == 0x00 {
            idx = data.index(after: idx)
        }
        return data[idx..<data.endIndex]
    }

    private func readTag(_ data: Data, offset: inout Int) throws -> UInt8 {
        guard offset < data.count else { throw CertificateError.invalidASN1 }
        let tag = data[offset]
        offset += 1
        return tag
    }

    private func readLength(_ data: Data, offset: inout Int) throws -> Int {
        guard offset < data.count else { throw CertificateError.invalidASN1 }
        let first = data[offset]
        offset += 1
        if first < 0x80 {
            return Int(first)
        }
        let numBytes = Int(first & 0x7F)
        guard numBytes > 0, numBytes <= 4, offset + numBytes <= data.count else {
            throw CertificateError.invalidASN1
        }
        var length = 0
        for _ in 0..<numBytes {
            length = (length << 8) | Int(data[offset])
            offset += 1
        }
        return length
    }

    // MARK: - Self-Signed X.509 v3 Certificate Builder (ASN.1 DER)

    private func buildSelfSignedX509Certificate(
        privateKey: SecKey,
        publicKeyPKCS1: Data,
        commonName: String
    ) throws -> Data {
        // sha256WithRSAEncryption OID: 1.2.840.113549.1.1.11 + NULL
        let sha256WithRSAAlgId = derSequence(
            derOID([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B]) +
            Data([0x05, 0x00])
        )

        // rsaEncryption OID: 1.2.840.113549.1.1.1 + NULL
        let rsaEncryptionAlgId = derSequence(
            derOID([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01]) +
            Data([0x05, 0x00])
        )

        // Version: [0] EXPLICIT INTEGER 2 (v3)
        let version = derExplicit(tag: 0, content: derInteger(Data([0x02])))

        // Serial Number (canonical positive DER integer)
        var serialBytes = [UInt8](repeating: 0, count: 8)
        _ = SecRandomCopyBytes(kSecRandomDefault, serialBytes.count, &serialBytes)
        serialBytes[0] = (serialBytes[0] & 0x7F) | 0x01
        let serial = derInteger(Data(serialBytes))

        // Name: CN=<commonName> (OID 2.5.4.3 = 55 04 03)
        let cnAttr = derSequence(
            derOID([0x55, 0x04, 0x03]) +
            derUTF8String(commonName)
        )
        let name = derSequence(derSet(cnAttr))

        // Validity: 2024-01-01 to 2049-12-31 (UTCTime)
        let validity = derSequence(
            derUTCTime("240101000000Z") +
            derUTCTime("491231235959Z")
        )

        // SubjectPublicKeyInfo: SEQUENCE { AlgorithmIdentifier, BIT STRING (0x00 + PKCS#1) }
        let spki = derSequence(
            rsaEncryptionAlgId +
            derBitString(publicKeyPKCS1)
        )

        let tbsCertificate = derSequence(
            version +
            serial +
            sha256WithRSAAlgId +
            name +
            validity +
            name +
            spki
        )

        var signError: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(
            privateKey,
            .rsaSignatureMessagePKCS1v15SHA256,
            tbsCertificate as CFData,
            &signError
        ) as Data? else {
            throw signError?.takeRetainedValue() ?? CertificateError.certificateCreationFailed
        }

        return derSequence(
            tbsCertificate +
            sha256WithRSAAlgId +
            derBitString(signature)
        )
    }

    private func derLength(_ count: Int) -> Data {
        if count < 128 {
            return Data([UInt8(count)])
        }
        var bytes: [UInt8] = []
        var value = count
        while value > 0 {
            bytes.insert(UInt8(value & 0xFF), at: 0)
            value >>= 8
        }
        return Data([UInt8(0x80 | bytes.count)] + bytes)
    }

    private func derTLV(tag: UInt8, content: Data) -> Data {
        var out = Data([tag])
        out.append(derLength(content.count))
        out.append(content)
        return out
    }

    private func derSequence(_ content: Data) -> Data { derTLV(tag: 0x30, content: content) }
    private func derSet(_ content: Data) -> Data { derTLV(tag: 0x31, content: content) }
    private func derInteger(_ content: Data) -> Data { derTLV(tag: 0x02, content: content) }
    private func derOID(_ bytes: [UInt8]) -> Data { derTLV(tag: 0x06, content: Data(bytes)) }
    private func derUTF8String(_ text: String) -> Data { derTLV(tag: 0x0C, content: Data(text.utf8)) }
    private func derUTCTime(_ text: String) -> Data { derTLV(tag: 0x17, content: Data(text.utf8)) }
    private func derExplicit(tag: UInt8, content: Data) -> Data { derTLV(tag: 0xA0 | tag, content: content) }

    private func derBitString(_ content: Data) -> Data {
        var payload = Data([0x00]) // 0 unused bits
        payload.append(content)
        return derTLV(tag: 0x03, content: payload)
    }
}

enum CertificateError: LocalizedError {
    case keyGenerationFailed
    case publicKeyExtractionFailed
    case certificateCreationFailed
    case keychainSaveFailed(OSStatus)
    case identityUnavailable
    case invalidASN1

    var errorDescription: String? {
        switch self {
        case .keyGenerationFailed: return "Failed to generate RSA keypair."
        case .publicKeyExtractionFailed: return "Failed to extract RSA public key."
        case .certificateCreationFailed: return "Failed to create self-signed certificate."
        case .keychainSaveFailed(let status): return "Keychain save failed (OSStatus \(status))."
        case .identityUnavailable: return "Client TLS identity is unavailable."
        case .invalidASN1: return "Invalid ASN.1 public key structure."
        }
    }
}
