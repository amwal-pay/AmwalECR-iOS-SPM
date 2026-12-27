import XCTest
@testable import AmwalECR

/// `customField`: one `printAt` for the sale and an ordered list of
/// label/value pairs, sent on a sale as one top-level string holding a JSON
/// object, so the existing signature covers it.
final class EcrCustomFieldTests: XCTestCase {

    private func field(_ label: String, _ value: String) -> EcrCustomField {
        EcrCustomField(label: label, value: value)
    }

    private func message(
        _ type: EcrTransactionType,
        _ fields: [EcrCustomField],
        printAt: EcrPrintAt? = nil,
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
            customFields: fields,
            printAt: printAt
        ).json
    }

    private func webService(
        _ type: EcrTransactionType,
        _ fields: [EcrCustomField],
        printAt: EcrPrintAt? = nil,
        key: String = ""
    ) throws -> [String: Any] {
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
            customFields: fields,
            printAt: printAt
        ).1
    }

    private func assertRejected(
        _ fields: [EcrCustomField],
        printAt: EcrPrintAt? = nil,
        _ expected: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try EcrCustomField.wireValue(fields, printAt: printAt), file: file, line: line) { error in
            let message = (error as? EcrInvalidArgument)?.message ?? "\(error)"
            XCTAssertTrue(
                message.hasPrefix(expected),
                "\"\(message)\" should start with \"\(expected)\"",
                file: file,
                line: line
            )
        }
    }

    // MARK: - Public surface

    func testTheLimitsAreTheContractsLimits() {
        XCTAssertEqual(10, EcrCustomField.maxFields)
        XCTAssertEqual(50, EcrCustomField.maxLabelLength)
        XCTAssertEqual(250, EcrCustomField.maxValueLength)
        XCTAssertEqual(field("a", "b"), field("a", "b"))
    }

    func testPrintAtIsTheContractsNumbers() {
        XCTAssertEqual(1, EcrPrintAt.cardScreen.rawValue)
        XCTAssertEqual(2, EcrPrintAt.receipt.rawValue)
        XCTAssertEqual(3, EcrPrintAt.both.rawValue)
        XCTAssertEqual([.cardScreen, .receipt, .both], EcrPrintAt.allCases)
    }


    // MARK: - Wire value

    func testNoFieldsLeavesTheKeyOut() throws {
        XCTAssertNil(try EcrCustomField.wireValue([]))
        XCTAssertNil(try message(.sale, [])["customField"])
        XCTAssertNil(try webService(.sale, [])["customField"])
    }

    func testPrintAtWithoutFieldsSendsNothing() throws {
        for printAt in EcrPrintAt.allCases {
            XCTAssertNil(try EcrCustomField.wireValue([], printAt: printAt))
            XCTAssertNil(try message(.sale, [], printAt: printAt)["customField"])
            XCTAssertNil(try webService(.sale, [], printAt: printAt)["customField"])
        }
    }

    func testTheTextIsACompactObjectWithTheFieldsInTheCallersOrder() throws {
        let fields = [field("Zeta", "1"), field("Table", "12"), field("Alpha", "x"), field("Waiter", "Ali")]

        XCTAssertEqual(
            #"{"fields":[{"label":"Zeta","value":"1"},{"label":"Table","value":"12"},"#
                + #"{"label":"Alpha","value":"x"},{"label":"Waiter","value":"Ali"}]}"#,
            try EcrCustomField.wireValue(fields)
        )
    }

    func testPrintAtIsOneIntegerForTheSaleFirstAndOnlyWhenSet() throws {
        let fields = [field("Table", "12"), field("Branch", "Muscat")]
        let entries = #"[{"label":"Table","value":"12"},{"label":"Branch","value":"Muscat"}]"#

        XCTAssertEqual(#"{"fields":"# + entries + "}", try EcrCustomField.wireValue(fields))
        for (printAt, number) in [(EcrPrintAt.cardScreen, 1), (.receipt, 2), (.both, 3)] {
            XCTAssertEqual(
                #"{"printAt":\#(number),"fields":"# + entries + "}",
                try EcrCustomField.wireValue(fields, printAt: printAt)
            )
        }

        // A standard JSON parser reads an integer, and the fields in order.
        let text = try XCTUnwrap(try EcrCustomField.wireValue(fields, printAt: .both))
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(Set(["printAt", "fields"]), Set(parsed.keys))
        XCTAssertEqual(3, parsed["printAt"] as? Int)
        XCTAssertEqual(
            [["label": "Table", "value": "12"], ["label": "Branch", "value": "Muscat"]],
            parsed["fields"] as? [[String: String]]
        )
    }

    func testQuotesBackslashesAndUnicodeAreEscapedAsJson() throws {
        let fields = [
            field(#"Say "hi""#, #"C:\path/to"#),
            field("Name", "علي"),
            field("Emoji", "☕️ café"),
            field("Empty", ""),
        ]

        let text = try XCTUnwrap(try EcrCustomField.wireValue(fields))
        XCTAssertEqual(
            #"{"fields":[{"label":"Say \"hi\"","value":"C:\\path/to"},{"label":"Name","value":"علي"},"#
                + #"{"label":"Emoji","value":"☕️ café"},{"label":"Empty","value":""}]}"#,
            text
        )

        // A standard JSON parser reads back exactly what was given, in order.
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let parsed = try XCTUnwrap(object["fields"] as? [[String: String]])
        XCTAssertEqual(
            [
                ["label": "Say \"hi\"", "value": #"C:\path/to"#],
                ["label": "Name", "value": "علي"],
                ["label": "Emoji", "value": "☕️ café"],
                ["label": "Empty", "value": ""],
            ],
            parsed
        )
    }

    func testTheLabelIsTrimmedAndTheValueIsSentAsGiven() throws {
        XCTAssertEqual(
            #"{"fields":[{"label":"Table","value":"  12  "}]}"#,
            try EcrCustomField.wireValue([field("  Table ", "  12  ")])
        )
    }

    // MARK: - Validation

    func testAtMostTenFields() throws {
        let ten = (1...10).map { field("L\($0)", "v") }
        XCTAssertNotNil(try EcrCustomField.wireValue(ten))
        assertRejected(ten + [field("L11", "v")], "customFields: at most 10 fields")
    }

    func testALabelIsOneToFiftyCharacters() throws {
        XCTAssertNotNil(try EcrCustomField.wireValue([field(String(repeating: "a", count: 50), "v")]))
        assertRejected([field("ok", "v"), field("   ", "v")], "customFields[1].label: must not be empty")
        assertRejected(
            [field("ok", "v"), field("x", "v"), field(String(repeating: "a", count: 51), "v")],
            "customFields[2].label: at most 50 characters"
        )
    }

    func testAValueIsAtMost250Characters() throws {
        XCTAssertNotNil(try EcrCustomField.wireValue([field("L", String(repeating: "a", count: 250))]))
        assertRejected(
            [field("L", String(repeating: "a", count: 251))],
            "customFields[0].value: at most 250 characters"
        )
    }

    func testLengthsCountUtf16CodeUnits() throws {
        // "☕" is one code unit; "😀" is two.
        XCTAssertNotNil(try EcrCustomField.wireValue([field("L", String(repeating: "😀", count: 125))]))
        assertRejected(
            [field("L", String(repeating: "😀", count: 125) + "a")],
            "customFields[0].value: at most 250 characters"
        )
        assertRejected(
            [field(String(repeating: "😀", count: 26), "v")],
            "customFields[0].label: at most 50 characters"
        )
    }

    func testAmpersandEqualsAndControlCharactersAreRefused() {
        assertRejected([field("A&B", "v")], "customFields[0].label: must not contain '&'")
        assertRejected([field("A=B", "v")], "customFields[0].label: must not contain '='")
        assertRejected([field("A\u{7F}B", "v")], "customFields[0].label: must not contain control characters")
        assertRejected([field("L", "a&b")], "customFields[0].value: must not contain '&'")
        assertRejected([field("L", "a=b")], "customFields[0].value: must not contain '='")
        assertRejected([field("L", "line\nbreak")], "customFields[0].value: must not contain control characters")
        assertRejected([field("L", "tab\there")], "customFields[0].value: must not contain control characters")
        assertRejected([field("L", "nul\u{0}")], "customFields[0].value: must not contain control characters")
    }

    func testLabelsMayRepeat() throws {
        XCTAssertEqual(
            #"{"fields":[{"label":"Item","value":"Tea"},{"label":"Item","value":"Cake"}]}"#,
            try EcrCustomField.wireValue([field("Item", "Tea"), field(" Item ", "Cake")])
        )
    }

    func testValidationIsTheSameWhateverPrintAtSays() {
        for printAt in [nil] + EcrPrintAt.allCases.map(Optional.some) {
            assertRejected([field("A&B", "v")], printAt: printAt, "customFields[0].label: must not contain '&'")
            assertRejected([field("  ", "v")], printAt: printAt, "customFields[0].label: must not be empty")
        }
    }

    // MARK: - Wi‑Fi / USB request

    func testASaleCarriesItAsATopLevelString() throws {
        let json = try message(.sale, [field("Table", "12"), field("Waiter", "Ali")], printAt: .both)
        XCTAssertEqual(
            #"{"printAt":3,"fields":[{"label":"Table","value":"12"},{"label":"Waiter","value":"Ali"}]}"#,
            json["customField"] as? String
        )
    }

    func testTheSignatureCoversIt() throws {
        let config = EcrTestConfigs.lan
        let json = try message(.sale, [field("Table", "12")], printAt: .cardScreen, config: config)

        XCTAssertTrue(
            SecureHash.compose(json).contains(#"customField={"printAt":1,"fields":[{"label":"Table","value":"12"}]}"#)
        )
        XCTAssertTrue(SecureHash.verify(json, key: config.secureHashKey))

        var tampered = json
        tampered["customField"] = #"{"printAt":2,"fields":[{"label":"Table","value":"12"}]}"#
        XCTAssertFalse(SecureHash.verify(tampered, key: config.secureHashKey))
    }

    func testOnlyASaleCarriesIt() throws {
        // Not validated either: a type that never sends it has nothing to check.
        let bad = [field("A&B", "v")]
        for type in [EcrTransactionType.void, .refund] {
            XCTAssertNil(try message(type, bad, printAt: .both)["customField"], "\(type)")
        }
        XCTAssertThrowsError(try message(.sale, bad)) { error in
            XCTAssertTrue(error is EcrInvalidArgument)
        }
    }

    // MARK: - Web Service request

    func testAWebServiceSaleCarriesItAndTheBodySignatureCoversIt() throws {
        let key = EcrTestConfigs.SECURE_HASH_KEY_WEBSERVICE
        let body = try webService(.sale, [field("Table", "12"), field("Waiter", "Ali")], printAt: .receipt, key: key)
        let expected = #"{"printAt":2,"fields":[{"label":"Table","value":"12"},{"label":"Waiter","value":"Ali"}]}"#

        XCTAssertEqual(expected, body["customField"] as? String)
        XCTAssertTrue(WebServiceSecureHash.payloadString(body).contains("customField=" + expected))
        XCTAssertEqual(
            body[WebServiceSecureHash.field] as? String,
            WebServiceSecureHash.sign(body, secretKey: key)
        )
    }

    func testOnlyAWebServiceSaleCarriesIt() throws {
        let fields = [field("Table", "12")]
        for type in [EcrTransactionType.void, .refund, .inquiry] {
            XCTAssertNil(try webService(type, fields, printAt: .both)["customField"], "\(type)")
        }
    }

    func testAnInvalidWebServiceSaleIsMalformedAndNothingIsSent() {
        let terminal = EcrWebServiceTerminal(
            terminalSerial: "P653200085189",
            config: EcrTestConfigs.webService
        )

        let result = terminal.sale(
            amount: Decimal(string: "1.5")!,
            merchantReference: "ORD-1001",
            customFields: (1...11).map { field("L\($0)", "v") }
        )

        guard case let .failed(reference, failure, _) = result,
              case let .malformed(message) = failure
        else { return XCTFail("expected failed(malformed), got \(result)") }
        XCTAssertEqual("ORD-1001", reference)
        XCTAssertTrue(message.hasPrefix("customFields: at most 10 fields"), message)
    }
}
