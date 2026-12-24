import Foundation
import XCTest
@testable import TDClient

final class TDParserTests: XCTestCase {
    private func parse(_ text: String, _ parser: TDParser = TDParser()) -> [String: Any]? {
        var text = text
        return text.withUTF8 { parser.parse($0) }
    }

    private let samples = [
        #"{}"#, #" { "a" : [ ] , "b" : { } } "#,
        #"{"@type":"updateNewChat","chat":{"@type":"chat","id":-1001234567890,"title":"Клуб 🎉","permissions":{"@type":"chatPermissions","can_send_basic_messages":true,"can_pin_messages":false},"unread_count":0,"order":"9221294784512000005"}}"#,
        #"{"n":[0,-1,1,1023,1024,-2,9007199254740991,-9223372036854775808,1.5,-0.25,1e3,2.5E-3,100.0],"x":null,"t":true,"f":false}"#,
        #"{"s":"a\"b\\c\/d\n\t\r\b\f\u0041\u0436\ud83d\ude00 end","empty":"","long_name_of_a_field_here":"long_name_of_a_field_here"}"#,
        #"{"a":[[1,[2,{"b":[{"c":"d"}]}]],"e"],"same":1,"same":2}"#,
    ]

    func testGivesWhatFoundationGives() throws {
        let parser = TDParser()
        for _ in 0..<3 {
            for text in samples {
                let ours = try XCTUnwrap(parse(text, parser), text)
                let theirs = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
                XCTAssertEqual(TDObject(ours).json(), TDObject(theirs).json())
                compare(ours, theirs, text)
            }
        }
    }

    /// Every way the client reads a value works on both alike.
    private func compare(_ a: Any, _ b: Any, _ text: String) {
        if let a = a as? [String: Any], let b = b as? [String: Any] {
            XCTAssertEqual(Set(a.keys), Set(b.keys), text)
            for (key, value) in a { if let other = b[key] { compare(value, other, text) } }
        } else if let a = a as? [Any], let b = b as? [Any] {
            XCTAssertEqual(a.count, b.count, text)
            for (x, y) in zip(a, b) { compare(x, y, text) }
        } else {
            XCTAssertEqual(a as? String, b as? String, text)
            XCTAssertEqual(a as? Bool, b as? Bool, text)
            XCTAssertEqual(a as? Int, b as? Int, text)
            XCTAssertEqual(a as? Int64, b as? Int64, text)
            XCTAssertEqual(a as? Double, b as? Double, text)
            XCTAssertEqual((a as? NSNumber)?.int64Value, (b as? NSNumber)?.int64Value, text)
            XCTAssertEqual(a is NSNull, b is NSNull, text)
        }
    }

    func testRefusesWhatIsNotAnObject() {
        for text in ["", "[]", "{", #"{"a"}"#, #"{"a":}"#, #"{"a":1,}"#, #"{"a":1} x"#, #"{"a":"b}"#, #"{"a":tru}"#, #"{"a":"\ud83d"}"#, #"{"a":"\q"}"#,
                     "{\"a\":" + String(repeating: "[", count: 100_000)] {
            XCTAssertNil(parse(text), String(text.prefix(20)))
        }
    }

    func testChangingOneSharedObjectLeavesTheOthers() throws {
        let parser = TDParser(), text = #"{"permissions":{"@type":"chatPermissions","can_pin_messages":true}}"#
        var all = try (0..<4).map { _ in TDObject(try XCTUnwrap(parse(text, parser))) }
        var permissions = try XCTUnwrap(all[3].object("permissions"))
        permissions["can_pin_messages"] = false
        all[3]["permissions"] = permissions.fields
        XCTAssertEqual(all.map { $0.object("permissions")?.bool("can_pin_messages") }, [true, true, true, false])
        XCTAssertEqual(try TDObject(XCTUnwrap(parse(text, parser))).object("permissions")?.bool("can_pin_messages"), true)
    }

    func testManyDifferentObjectsStayRight() throws {
        let parser = TDParser()
        for round in 0..<3 {
            for id in 0..<9000 {
                let object = TDObject(try XCTUnwrap(parse(#"{"sender":{"@type":"messageSenderUser","user_id":\#(id)},"round":\#(round)}"#, parser)))
                XCTAssertEqual(object.object("sender")?.int("user_id"), Int64(id))
            }
        }
    }
}
