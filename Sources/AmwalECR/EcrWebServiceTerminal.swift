import Foundation

/// Web Service ECR client — REST over HTTPS with JSON body signing.
///
/// Use this instead of `EcrTerminal` when the terminal is configured for
/// Web Service mode (`ecrMode: 4`).
public final class EcrWebServiceTerminal {
    private let terminalSerial: String
    private let config: EcrConfig
    private let logger: EcrLogger
    private let api: HttpEcrWebServiceApi

    public init(
        terminalSerial: String,
        config: EcrConfig = EcrConfig(),
        logger: EcrLogger = .none
    ) {
        self.terminalSerial = terminalSerial
        self.config = config
        self.logger = logger
        self.api = HttpEcrWebServiceApi(config: config, logger: logger)
    }

    /// `customFields` are shown in the order given, all where `printAt` says
    /// (card-reading screen, receipt, or both; `nil` lets the terminal use its
    /// default, the card-reading screen); see `EcrCustomField` for the limits.
    /// `printAt` is sent only with fields. Invalid fields answer
    /// `.failed(.malformed)` and nothing is sent.
    /// `receiptTimeout` is how many seconds the terminal keeps the result
    /// screen up, 1 to 60; `nil` keeps its default. Outside the range answers
    /// `.failed(.malformed)` and nothing is sent.
    public func sale(
        amount: Decimal,
        merchantReference: String = "",
        customFields: [EcrCustomField] = [],
        printAt: EcrPrintAt? = nil,
        receiptTimeout: Int? = nil
    ) -> EcrResult {
        guard let ids = backendIds() else { return invalidIds() }
        do {
            let (reference, body) = try buildRequest(
                type: .sale,
                ids: ids,
                merchantReference: merchantReference,
                amountMinorUnits: amount.toMinorUnits(digits: config.minorUnitDigits),
                customFields: customFields,
                printAt: printAt,
                receiptTimeout: receiptTimeout
            )
            let response = api.postJson(operation: .sale, body: body)
            return EcrTerminal.result(
                from: response,
                merchantReference: reference,
                minorUnitDigits: config.minorUnitDigits
            )
        } catch let error as EcrInvalidArgument {
            return .failed(
                merchantReference: merchantReference,
                failure: .malformed(error.message),
                recovered: nil
            )
        } catch {
            return .failed(
                merchantReference: merchantReference,
                failure: .malformed(error.localizedDescription),
                recovered: nil
            )
        }
    }

    /// `receiptTimeout` is how many seconds the terminal keeps the result
    /// screen up, 1 to 60; `nil` keeps its default. Outside the range answers
    /// `.failed(.malformed)` and nothing is sent.
    public func void(
        receiptNumber: String,
        merchantReference: String = "",
        receiptTimeout: Int? = nil
    ) -> EcrResult {
        guard let ids = backendIds() else { return invalidIds() }
        do {
            let (reference, body) = try buildRequest(
                type: .void,
                ids: ids,
                merchantReference: merchantReference,
                stan: receiptNumber,
                receiptTimeout: receiptTimeout
            )
            let response = api.postJson(operation: .void, body: body)
            return EcrTerminal.result(
                from: response,
                merchantReference: reference,
                minorUnitDigits: config.minorUnitDigits
            )
        } catch let error as EcrInvalidArgument {
            return .failed(
                merchantReference: merchantReference,
                failure: .malformed(error.message),
                recovered: nil
            )
        } catch {
            return .failed(
                merchantReference: merchantReference,
                failure: .malformed(error.localizedDescription),
                recovered: nil
            )
        }
    }

    /// `receiptTimeout` is how many seconds the terminal keeps the result
    /// screen up, 1 to 60; `nil` keeps its default. Outside the range answers
    /// `.failed(.malformed)` and nothing is sent.
    public func refund(
        amount: Decimal,
        receiptNumber: String,
        transactionDate: String,
        merchantReference: String = "",
        receiptTimeout: Int? = nil
    ) -> EcrResult {
        guard let ids = backendIds() else { return invalidIds() }
        do {
            let (reference, body) = try buildRequest(
                type: .refund,
                ids: ids,
                merchantReference: merchantReference,
                amountMinorUnits: amount.toMinorUnits(digits: config.minorUnitDigits),
                stan: receiptNumber,
                originalTransactionDate: transactionDate,
                receiptTimeout: receiptTimeout
            )
            let response = api.postJson(operation: .refund, body: body)
            return EcrTerminal.result(
                from: response,
                merchantReference: reference,
                minorUnitDigits: config.minorUnitDigits
            )
        } catch let error as EcrInvalidArgument {
            return .failed(
                merchantReference: merchantReference,
                failure: .malformed(error.message),
                recovered: nil
            )
        } catch {
            return .failed(
                merchantReference: merchantReference,
                failure: .malformed(error.localizedDescription),
                recovered: nil
            )
        }
    }

    public func inquire(
        receiptNumber: String,
        transactionDate: String,
        merchantReference: String = ""
    ) -> EcrInquiry {
        guard let ids = backendIds() else {
            return .failed(
                merchantReference: merchantReference,
                failure: .malformed("merchantId and terminalId are required for Web Service ECR")
            )
        }
        do {
            let (reference, body) = try buildRequest(
                type: .inquiry,
                ids: ids,
                merchantReference: merchantReference,
                stan: receiptNumber,
                originalTransactionDate: transactionDate
            )
            let response = api.postJson(operation: .transactionStatus, body: body)
            return readInquiry(response, reference: reference)
        } catch let error as EcrInvalidArgument {
            return .failed(merchantReference: merchantReference, failure: .malformed(error.message))
        } catch {
            return .failed(
                merchantReference: merchantReference,
                failure: .malformed(error.localizedDescription)
            )
        }
    }

    public func inquireByReference(
        originalReference: String,
        transactionDate: String,
        merchantReference: String = ""
    ) -> EcrInquiry {
        guard !originalReference.trimmed.isEmpty else {
            return .failed(
                merchantReference: merchantReference,
                failure: .malformed("An inquiry by reference needs the original's reference")
            )
        }
        guard let ids = backendIds() else {
            return .failed(
                merchantReference: merchantReference,
                failure: .malformed("merchantId and terminalId are required for Web Service ECR")
            )
        }
        do {
            let (reference, body) = try buildRequest(
                type: .inquiry,
                ids: ids,
                merchantReference: merchantReference,
                stan: "",
                originalTransactionDate: transactionDate,
                originalMerchantReference: originalReference
            )
            let response = api.postJson(operation: .transactionStatus, body: body)
            return readInquiry(response, reference: reference)
        } catch let error as EcrInvalidArgument {
            return .failed(merchantReference: merchantReference, failure: .malformed(error.message))
        } catch {
            return .failed(
                merchantReference: merchantReference,
                failure: .malformed(error.localizedDescription)
            )
        }
    }

    /// Posts `/Ecr/closeReceipt` for the sale, void, or refund named by
    /// [originalMerchantReference]. Call when the cashier taps Close receipt.
    /// Not sent by sale, void, or refund.
    public func closeReceipt(
        originalMerchantReference: String,
        merchantReference: String = ""
    ) -> EcrReceiptClosed {
        if originalMerchantReference.trimmed.isEmpty {
            return .failed(
                merchantReference: merchantReference,
                failure: .malformed("Close receipt needs the original merchant reference")
            )
        }
        guard let ids = backendIds() else {
            return .failed(
                merchantReference: merchantReference,
                failure: .malformed("merchantId and terminalId are required for Web Service ECR")
            )
        }
        do {
            let (merchantId, terminalId) = ids
            let (reference, body) = try EcrWebServiceMessage.buildCloseReceipt(
                merchantId: merchantId,
                terminalId: terminalId,
                terminalSerial: terminalSerial,
                secureHashKey: config.secureHashKey,
                ecrId: config.ecrId,
                merchantReference: merchantReference,
                originalMerchantReference: originalMerchantReference
            )
            WebServiceHttpLog.operation(
                logger: logger,
                messageType: EcrTransactionType.closeReceipt.messageType,
                merchantReference: reference,
                terminalSerial: terminalSerial,
                merchantId: merchantId,
                terminalId: terminalId
            )
            let response = api.postJson(operation: .closeReceipt, body: body)
            return EcrTerminal.receiptClosed(from: response, merchantReference: reference)
        } catch let error as EcrInvalidArgument {
            return .failed(merchantReference: merchantReference, failure: .malformed(error.message))
        } catch {
            return .failed(
                merchantReference: merchantReference,
                failure: .malformed(error.localizedDescription)
            )
        }
    }

    /// Posts `/Ecr/settle`. Confirm with the cashier before calling: the Hub
    /// starts the close as soon as the request arrives. The answer is read the
    /// same way as a Wi‑Fi `SETTLEMENT`.
    /// `receiptTimeout` is how long the summary stays up, as for `sale`.
    public func settlement(
        merchantReference: String = "",
        receiptTimeout: Int? = nil
    ) -> EcrSettlement {
        guard let ids = backendIds() else {
            return .failed(
                merchantReference: merchantReference,
                failure: .malformed("merchantId and terminalId are required for Web Service ECR")
            )
        }
        do {
            let (merchantId, terminalId) = ids
            let (reference, body) = try EcrWebServiceMessage.buildPlain(
                merchantId: merchantId,
                terminalId: terminalId,
                terminalSerial: terminalSerial,
                secureHashKey: config.secureHashKey,
                currencyCode: config.currencyCode,
                ecrId: config.ecrId,
                merchantReference: merchantReference,
                receiptTimeout: receiptTimeout
            )
            WebServiceHttpLog.operation(
                logger: logger,
                messageType: EcrWebServiceOperation.settle.label,
                merchantReference: reference,
                terminalSerial: terminalSerial,
                merchantId: merchantId,
                terminalId: terminalId
            )
            let response = api.postJson(operation: .settle, body: body)
            if lost(response) {
                let reason = ecrString(response, "message")
                return .failed(
                    merchantReference: reference,
                    failure: .connectionLost(
                        reason.isEmpty ? "The Web Service did not answer" : reason
                    )
                )
            }
            return EcrTerminal.settlement(
                from: response,
                merchantReference: reference,
                minorUnitDigits: config.minorUnitDigits
            )
        } catch let error as EcrInvalidArgument {
            return .failed(merchantReference: merchantReference, failure: .malformed(error.message))
        } catch {
            return .failed(
                merchantReference: merchantReference,
                failure: .malformed(error.localizedDescription)
            )
        }
    }

    private func lost(_ response: [String: Any]) -> Bool {
        ecrString(response, "nextStep") == HttpEcrWebServiceApi.unknownOutcomeStep
            && !(response["data"] is [String: Any])
    }

    private func readInquiry(_ response: [String: Any], reference: String) -> EcrInquiry {
        // A transport failure is synthesised as an answer with no data, which
        // would read as "not found" — and a till told nothing was taken may
        // charge again. It is a failed lookup, not a finding.
        Self.inquiryTransportFailure(response, reference: reference)
            ?? EcrTerminal.inquiry(
                from: response,
                merchantReference: reference,
                minorUnitDigits: config.minorUnitDigits
            )
    }

    /// When the HTTP layer marks an unknown outcome and there is no transaction
    /// record, returns `.failed(.connectionLost)` instead of letting the reader
    /// treat that as "not found".
    static func inquiryTransportFailure(_ response: [String: Any], reference: String) -> EcrInquiry? {
        guard ecrString(response, "nextStep") == HttpEcrWebServiceApi.unknownOutcomeStep else {
            return nil
        }
        if response["data"] is [String: Any] { return nil }
        let reason = ecrString(response, "message")
        return .failed(
            merchantReference: reference,
            failure: .connectionLost(reason.isEmpty ? "The Web Service did not answer" : reason)
        )
    }

    private func buildRequest(
        type: EcrTransactionType,
        ids: (Int64, Int64),
        merchantReference: String = "",
        amountMinorUnits: Int64? = nil,
        stan: String = "",
        originalTransactionDate: String = "",
        originalMerchantReference: String = "",
        customFields: [EcrCustomField] = [],
        printAt: EcrPrintAt? = nil,
        receiptTimeout: Int? = nil
    ) throws -> (String, [String: Any]) {
        let (merchantId, terminalId) = ids
        let built = try EcrWebServiceMessage.build(
            type: type,
            merchantId: merchantId,
            terminalId: terminalId,
            terminalSerial: terminalSerial,
            secureHashKey: config.secureHashKey,
            currencyCode: config.currencyCode,
            ecrId: config.ecrId,
            amountMinorUnits: amountMinorUnits,
            stan: stan,
            originalTransactionDate: originalTransactionDate,
            originalMerchantReference: originalMerchantReference,
            merchantReference: merchantReference,
            customFields: customFields,
            printAt: printAt,
            receiptTimeout: receiptTimeout
        )
        WebServiceHttpLog.operation(
            logger: logger,
            messageType: type.messageType,
            merchantReference: built.0,
            terminalSerial: terminalSerial,
            merchantId: merchantId,
            terminalId: terminalId
        )
        return built
    }

    private func backendIds() -> (Int64, Int64)? {
        guard let merchantId = Int64(config.merchantId),
              let terminalId = Int64(config.terminalId) else {
            return nil
        }
        return (merchantId, terminalId)
    }

    private func invalidIds() -> EcrResult {
        .failed(
            merchantReference: "",
            failure: .malformed(
                "merchantId and terminalId must be set on EcrConfig for Web Service ECR"
            ),
            recovered: nil
        )
    }
}

private extension Decimal {
    func toMinorUnits(digits: Int) -> Int64 {
        let scaled = NSDecimalNumber(decimal: self)
            .multiplying(byPowerOf10: Int16(digits))
            .rounding(accordingToBehavior: NSDecimalNumberHandler(
                roundingMode: .plain,
                scale: 0,
                raiseOnExactness: false,
                raiseOnOverflow: false,
                raiseOnUnderflow: false,
                raiseOnDivideByZero: false
            ))
        return scaled.int64Value
    }
}
