import XCTest
@testable import AmwalECR

/// `receiptTimeout`: how long the terminal keeps the result screen up, sent as
/// a JSON number on sale, void, refund and settlement.
final class EcrReceiptTimeoutTests: XCTestCase {

    private let resultScreenTypes: [EcrTransactionType] = [.sale, .void, .refund, .settlement]

    private func message(
        _ type: EcrTransactionType,
        _ timeout: Int?,
        config: EcrConfig = EcrConfig()
    ) throws -> [String: Any] {
        try EcrMessage.build(
            type: type,
            config: config,
            terminalSerial: "P653200085189",
            amount: type.requiresAmount ? Decimal(string: "1.5") : nil,
            originalStan: type.requiresOriginalStan ? "208" : "",
            originalTerminalId: "",
            originalDate: type.requiresOriginalDate ? "20260101" : "",
            merchantReference: "ORD-1001",
            receiptTimeout: timeout
        ).json
    }

    private func webService(_ type: EcrTransactionType, _ timeout: Int?, key: String = "") throws -> [String: Any] {
        try EcrWebServiceMessage.build(
            type: type,
            merchantId: 13593,
            terminalId: 742001,
            terminalSerial: "P653200085189",
            secureHashKey: key,
            amountMinorUnits: 1500,
            stan: "208",
            originalTransactionDate: "20260101",
            merchantReference: "ORD-1001",
            transactionDateTime: "20260101120000",
            receiptTimeout: timeout
        ).1
    }

    func testLeftOutTheKeyIsNotSent() throws {
        for type in resultScreenTypes {
            XCTAssertNil(try message(type, nil)["receiptTimeout"], "\(type)")
            XCTAssertNil(try webService(type, nil)["receiptTimeout"], "\(type)")
        }
    }

    func testSentAsAnIntegerOnEveryResultScreenOperation() throws {
        for type in resultScreenTypes {
            XCTAssertEqual(try message(type, 30)["receiptTimeout"] as? Int, 30, "\(type)")
            // Text on Web Service: the Hub's DTO takes a string.
            XCTAssertEqual(try webService(type, 30)["receiptTimeout"] as? String, "30", "\(type)")
        }
        let text = EcrMessageCodec.text(try message(.sale, 30))
        XCTAssertTrue(text.contains(#""receiptTimeout":30"#), text)
    }

    func testOneAndSixtyAreAccepted() throws {
        XCTAssertEqual(try message(.sale, 1)["receiptTimeout"] as? Int, 1)
        XCTAssertEqual(try message(.sale, 60)["receiptTimeout"] as? Int, 60)
    }

    func testOutsideTheRangeThrowsBeforeAnythingIsSent() {
        for bad in [0, -1, 61, Int.max, Int.min] {
            for type in resultScreenTypes {
                XCTAssertThrowsError(try message(type, bad), "\(bad) on \(type)") { error in
                    let text = (error as? EcrInvalidArgument)?.message ?? "\(error)"
                    XCTAssertTrue(text.hasPrefix("receiptTimeout: must be from 1 to 60 seconds"), text)
                }
                XCTAssertThrowsError(try webService(type, bad), "\(bad) on \(type) over Web Service")
            }
        }
    }

    func testTypesWithNoResultScreenNeitherSendNorCheckIt() throws {
        XCTAssertNil(try message(.inquiry, 999)["receiptTimeout"])
        XCTAssertNil(try message(.signOn, 999)["receiptTimeout"])
    }

    func testTheSignatureCoversIt() throws {
        let config = EcrTestConfigs.lan
        var json = try message(.sale, 30, config: config)
        XCTAssertTrue(SecureHash.compose(json).contains("receiptTimeout=30"))
        XCTAssertTrue(SecureHash.verify(json, key: config.secureHashKey))
        json["receiptTimeout"] = 60
        XCTAssertFalse(SecureHash.verify(json, key: config.secureHashKey))
    }

    func testTheWebServiceSignatureCoversIt() throws {
        let key = EcrTestConfigs.SECURE_HASH_KEY_WEBSERVICE
        let body = try webService(.settlement, 45, key: key)
        XCTAssertTrue(WebServiceSecureHash.payloadString(body).contains("receiptTimeout=45"))
        XCTAssertEqual(
            body[WebServiceSecureHash.field] as? String,
            WebServiceSecureHash.sign(body, secretKey: key)
        )
    }

    func testThePublicLimitsAreTheTerminals() {
        XCTAssertEqual(EcrReceiptTimeout.minSeconds, 1)
        XCTAssertEqual(EcrReceiptTimeout.maxSeconds, 60)
        XCTAssertEqual(EcrReceiptTimeout.defaultSeconds, 15)
    }
}
