@testable import AlkuCore
@testable import AlkuLoom
import Foundation
import TDClient
import XCTest

/// The sign-in's two steps changing the number of a signed-in account.
final class PhoneChangeTests: XCTestCase {
    func testTheNumberThenTheCode() throws {
        var requests: [TDObject] = [], answers: [String: TDObject] = [:]
        let change = PhoneChange(strings: Strings(language: "en")) { requests.append($0); $1(answers[$0.type] ?? TDObject("error", ["code": 400, "message": "none"])) }
        let flow = change.flow!
        flow.phoneInfo = { _ in nil }
        var fields: [String: String] = [:], steps: [String] = [], errors: [String] = [], done: String?
        flow.host.secretText = { fields[$0] ?? "" }
        flow.host.setSecretText = { fields[$0] = $1 }
        change.onStep = { steps.append($0) }
        change.onError = { errors.append($0) }
        change.onDone = { done = $0 }
        change.start()
        guard case let .record(phone) = flow.record("authPhone.state") else { return XCTFail() }
        XCTAssertEqual(phone["qrEnabled"], .bool(false))
        fields["authPhone.code"] = "+7"; fields["authPhone.number"] = "9990000001"
        answers["sendPhoneNumberCode"] = TDObject("error", ["code": 400, "message": "PHONE_NUMBER_OCCUPIED"])
        flow.submitPhone()
        XCTAssertEqual(errors.count, 1)
        XCTAssertTrue(errors[0].contains("+79990000001"))
        answers["sendPhoneNumberCode"] = TDObject("authenticationCodeInfo", ["phone_number": "79990000001", "type": ["@type": "authenticationCodeTypeSms", "length": 5], "timeout": 0])
        flow.submitPhone()
        XCTAssertEqual(steps, ["phone", "code"])
        XCTAssertEqual(requests.last?.object("type")?.type, "phoneNumberCodeTypeChange")
        // A wrong code stays on the page; the right one ends it.
        answers["checkPhoneNumberCode"] = TDObject("error", ["code": 400, "message": "PHONE_CODE_INVALID"])
        fields["authCode.code"] = "11111"
        flow.codeEdited()
        guard case let .record(code) = flow.record("authCode.state") else { return XCTFail() }
        XCTAssertEqual(code["error"], .string("invalidCode"))
        XCTAssertNil(done)
        flow.resendCode()
        answers["checkPhoneNumberCode"] = TDObject("ok")
        fields["authCode.code"] = "12345"
        flow.submitCode()
        XCTAssertTrue(try XCTUnwrap(done).contains("+79990000001"))
        // Nothing of the sign-in itself reaches TDLib.
        XCTAssertFalse(requests.contains { $0.type.contains("Authentication") })
        let schema = try XCTUnwrap(TDSchema.shared)
        for request in requests { XCTAssertEqual(schema.problems(request), [], request.type) }
    }
}
