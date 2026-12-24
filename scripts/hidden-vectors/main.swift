import Foundation
import CryptoKit
func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }
// Invented keys: SHA-256 of a word.
func key(_ w: String) -> Curve25519.KeyAgreement.PrivateKey { try! .init(rawRepresentation: Data(SHA256.hash(data: Data(w.utf8)))) }
let alice = key("alkugram test alice"), bob = key("alkugram test bob"), eve = key("alkugram test eve")
let args = CommandLine.arguments
if args.count > 1 {   // open what Linux sealed: JSON [{text, cover, hidden, key}]
    let list = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[1]))) as! [[String: String]]
    for item in list {
        let r = AlkuGramHiddenCrypto.reveal(item["text"]!, privateKeys: [key("alkugram test " + item["key"]!)])
        print(item["key"]!, item["hidden"]!.count, r?.hidden == item["hidden"]! && r?.cover == item["cover"]! ? "OK" : "FAIL")
    }
    exit(0)
}
let long = String(repeating: "очень длинное сообщение, ", count: 40)
var out: [String: Any] = ["alicePublic": hex(alice.publicKey.rawRepresentation), "bobPublic": hex(bob.publicKey.rawRepresentation), "bobKeyId": hex(AlkuGramHiddenCrypto.keyId(bob.publicKey.rawRepresentation)),
  "fingerprint": AlkuGramHiddenCrypto.fingerprint([alice.publicKey.rawRepresentation], [bob.publicKey.rawRepresentation, eve.publicKey.rawRepresentation]).joined()]
var messages: [[String: String]] = []
for (cover, hidden, to) in [("ок 👍", "встречаемся в 7, никому не говори", [bob]), ("люблю ❤️", "x", [alice, bob]), ("ок", long, [bob, alice]), ("hi", "Line one\nline two 👩‍👩‍👧 — end", [alice, bob, eve])] {
    let payload = try! AlkuGramHiddenCrypto.seal(text: hidden, recipients: to.map { $0.publicKey.rawRepresentation })
    messages.append(["cover": cover, "hidden": hidden, "payload": hex(Data(payload)), "length": "\(AlkuGramHiddenCrypto.composedLength(cover: cover, hiddenText: hidden, recipientCount: to.count))"])
}
out["messages"] = messages
print(String(decoding: try! JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self))
