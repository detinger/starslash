// Ed25519 keys and signatures for the app's updates (ADR 0012), with CryptoKit; built and run by
// Scripts/update-signing.sh, which keeps the private key in the login keychain. The private key
// only ever comes in on standard input, never as an argument.
//
//   UpdateSigning generate                 prints a new private key (base64)
//   UpdateSigning public                   private key on stdin → its public key (base64)
//   UpdateSigning sign FILE                private key on stdin → FILE's signature (base64)
//   UpdateSigning verify FILE SIG PUBLIC   exit 0 when SIG (base64) is PUBLIC's signature of FILE
import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("UpdateSigning: \(message)\n".utf8))
    exit(1)
}

func privateKeyFromStandardInput() -> Curve25519.Signing.PrivateKey {
    let text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard let raw = Data(base64Encoded: text), let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
        fail("no private key on standard input")
    }
    return key
}

func contents(_ path: String) -> Data {
    guard let data = FileManager.default.contents(atPath: path) else { fail("can't read \(path)") }
    return data
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "generate" where arguments.count == 1:
    print(Curve25519.Signing.PrivateKey().rawRepresentation.base64EncodedString())
case "public" where arguments.count == 1:
    print(privateKeyFromStandardInput().publicKey.rawRepresentation.base64EncodedString())
case "sign" where arguments.count == 2:
    let key = privateKeyFromStandardInput()
    let signature = try key.signature(for: contents(arguments[1]))
    print(signature.base64EncodedString())
case "verify" where arguments.count == 4:
    guard let signature = Data(base64Encoded: arguments[2].trimmingCharacters(in: .whitespacesAndNewlines)),
          let publicRaw = Data(base64Encoded: arguments[3]),
          let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: publicRaw) else { fail("unreadable signature or key") }
    exit(publicKey.isValidSignature(signature, for: contents(arguments[1])) ? 0 : 1)
default:
    fail("usage: generate | public | sign FILE | verify FILE SIGNATURE PUBLIC-KEY")
}
