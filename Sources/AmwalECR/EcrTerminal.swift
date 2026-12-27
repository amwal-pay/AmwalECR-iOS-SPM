import Foundation

/// Result of `EcrTerminal.probeReachability()`.
public struct EcrReachability {
    public let reachable: Bool
    public let host: String
    public let port: Int
    public let error: String?
    /// What to show an operator: an address and port over Wi‑Fi, the cable otherwise.
    public let endpoint: String

    public init(
        reachable: Bool,
        host: String,
        port: Int,
        error: String? = nil,
        endpoint: String? = nil
    ) {
        self.reachable = reachable
        self.host = host
        self.port = port
        self.error = error
        self.endpoint = endpoint ?? (port > 0 ? "\(host):\(port)" : host)
    }
}

/// A POS terminal reachable over a channel (Wi-Fi TCP, USB cable, or anything
/// else that can carry one request and bring back one answer).
public final class EcrTerminal {

    private let channel: EcrChannel
    private let serialNumber: String
    private let config: EcrConfig
    private let logger: EcrLogger

    private let liveLock = NSLock()
    private var cancelled = false

    /// The terminal reached through an arbitrary byte channel.
    ///
    /// Prefer `init(host:…)` for Wi-Fi, or `EcrSessions.usbCableTerminal` when the
    /// caller already holds a cable channel.
    public init(
        channel: EcrChannel,
        serialNumber: String = "",
        config: EcrConfig = EcrConfig(),
        logger: EcrLogger = .none
    ) {
        self.channel = channel
        self.serialNumber = serialNumber
        self.config = config
        self.logger = logger
    }

    /// The terminal at an address on the local network.
    ///
    /// Kept so callers that address a terminal by IP read exactly as they always
    /// did; it builds a `TcpEcrChannel` and hands it to the channel initialiser.
    public convenience init(
        host: String,
        serialNumber: String = "",
        config: EcrConfig = EcrConfig(),
        logger: EcrLogger = .none
    ) {
        self.init(
            channel: TcpEcrChannel(
                host: host,
                port: config.port,
                connectTimeout: config.connectTimeout
            ),
            serialNumber: serialNumber,
            config: config,
            logger: logger
        )
    }

    public func isReachable() -> Bool {
        probeReachability().reachable
    }

    /// Asks the channel whether the terminal is there, before sending anything.
    public func probeReachability() -> EcrReachability {
        let problem = channel.probe(timeout: config.probeTimeout)
        if let problem {
            logger.debug("Probe failed for \(channel.endpoint) — \(problem)")
        }
        return EcrReachability(
            reachable: problem == nil,
            host: channel.host,
            port: channel.port,
            error: problem,
            endpoint: channel.endpoint
        )
    }

    /// `customFields` are shown in the order given, all where `printAt` says
    /// (card-reading screen, receipt, or both; `nil` lets the terminal use its
    /// default, the card-reading screen); see `EcrCustomField` for the limits.
    /// `printAt` is sent only with fields. Invalid fields throw
    /// `EcrInvalidArgument` and nothing is sent.
    /// `receiptTimeout` is how many seconds the terminal keeps the result
    /// screen up, `EcrReceiptTimeout.minSeconds...maxSeconds`; `nil` keeps its
    /// default. A value outside the range throws `EcrInvalidArgument`.
    public func sale(
        amount: Decimal,
        merchantReference: String = "",
        customFields: [EcrCustomField] = [],
        printAt: EcrPrintAt? = nil,
        receiptTimeout: Int? = nil
    ) throws -> EcrResult {
        try perform(
            .sale,
            amount: amount,
            merchantReference: merchantReference,
            customFields: customFields,
            printAt: printAt,
            receiptTimeout: receiptTimeout
        )
    }

    /// `receiptTimeout` is how many seconds the terminal keeps the result
    /// screen up, `EcrReceiptTimeout.minSeconds...maxSeconds`; `nil` keeps its
    /// default. A value outside the range throws `EcrInvalidArgument`.
    public func void(
        receiptNumber: String,
        originalTerminalId: String = "",
        merchantReference: String = "",
        receiptTimeout: Int? = nil
    ) throws -> EcrResult {
        try run(
            .void,
            originalStan: receiptNumber,
            originalTerminalId: originalTerminalId,
            merchantReference: merchantReference,
            receiptTimeout: receiptTimeout
        )
    }

    /// `receiptTimeout` is how many seconds the terminal keeps the result
    /// screen up, `EcrReceiptTimeout.minSeconds...maxSeconds`; `nil` keeps its
    /// default. A value outside the range throws `EcrInvalidArgument`.
    public func refund(
        amount: Decimal,
        receiptNumber: String,
        transactionDate: String,
        originalTerminalId: String = "",
        merchantReference: String = "",
        receiptTimeout: Int? = nil
    ) throws -> EcrResult {
        try run(
            .refund,
            amount: amount,
            originalStan: receiptNumber,
            originalTerminalId: originalTerminalId,
            originalDate: transactionDate,
            merchantReference: merchantReference,
            receiptTimeout: receiptTimeout
        )
    }

    public func run(
        _ type: EcrTransactionType,
        amount: Decimal? = nil,
        originalStan: String = "",
        originalTerminalId: String = "",
        originalDate: String = "",
        merchantReference: String = "",
        receiptTimeout: Int? = nil
    ) throws -> EcrResult {
        try perform(
            type,
            amount: amount,
            originalStan: originalStan,
            originalTerminalId: originalTerminalId,
            originalDate: originalDate,
            merchantReference: merchantReference,
            receiptTimeout: receiptTimeout
        )
    }

    private func perform(
        _ type: EcrTransactionType,
        amount: Decimal? = nil,
        originalStan: String = "",
        originalTerminalId: String = "",
        originalDate: String = "",
        merchantReference: String = "",
        customFields: [EcrCustomField] = [],
        printAt: EcrPrintAt? = nil,
        receiptTimeout: Int? = nil
    ) throws -> EcrResult {
        precondition(type.movesMoney, "\(type.displayName) is run with inquire()")

        let message = try build(
            type,
            amount: amount,
            originalStan: originalStan,
            originalTerminalId: originalTerminalId,
            originalDate: originalDate,
            merchantReference: merchantReference,
            customFields: customFields,
            printAt: printAt,
            receiptTimeout: receiptTimeout
        )

        switch exchange(message) {
        case .failure(let failure):
            return lost(message.merchantReference, failure)
        case .success(let json):
            return EcrTerminal.result(
                from: json,
                merchantReference: message.merchantReference,
                minorUnitDigits: config.minorUnitDigits
            )
        }
    }

    public func inquire(
        receiptNumber: String,
        transactionDate: String,
        originalTerminalId: String = "",
        merchantReference: String = ""
    ) throws -> EcrInquiry {
        guard !receiptNumber.trimmed.isEmpty else {
            throw EcrInvalidArgument("An inquiry needs a receipt number")
        }

        let message = try build(
            .inquiry,
            originalStan: receiptNumber,
            originalTerminalId: originalTerminalId,
            originalDate: transactionDate,
            merchantReference: merchantReference
        )

        return inquiryAnswer(message)
    }

    public func inquireByReference(
        _ originalReference: String,
        transactionDate: String = "",
        originalTerminalId: String = "",
        merchantReference: String = ""
    ) throws -> EcrInquiry {
        guard !originalReference.trimmed.isEmpty else {
            throw EcrInvalidArgument("An inquiry by reference needs the original's reference")
        }

        let message = try build(
            .inquiry,
            originalTerminalId: originalTerminalId,
            originalDate: transactionDate,
            originalReference: originalReference,
            merchantReference: merchantReference
        )

        return inquiryAnswer(message)
    }

    /// Asks the terminal what it is and what it will accept.
    ///
    /// Reads only. No card is presented and no money moves.
    public func signOn(merchantReference: String = "") throws -> EcrSignOn {
        let message = try build(.signOn, merchantReference: merchantReference)
        switch exchange(message) {
        case .failure(let failure):
            return .failed(merchantReference: message.merchantReference, failure: failure)
        case .success(let json):
            return EcrTerminal.signOn(
                from: json,
                merchantReference: message.merchantReference
            )
        }
    }

    /// Asks the terminal to put its receipt away and return to its idle screen.
    ///
    /// Moves no money. Safe to repeat: a terminal that is already idle answers
    /// the same way.
    public func closeReceipt(merchantReference: String = "") throws -> EcrReceiptClosed {
        let message = try build(.closeReceipt, merchantReference: merchantReference)
        switch exchange(message) {
        case .failure(let failure):
            return .failed(merchantReference: message.merchantReference, failure: failure)
        case .success(let json):
            return EcrTerminal.receiptClosed(
                from: json,
                merchantReference: message.merchantReference
            )
        }
    }

    /// Closes the current batch. The terminal starts as soon as this arrives:
    /// the till confirms with the cashier before calling. Safe to repeat when
    /// the answer is lost.
    /// `receiptTimeout` is how long the summary stays up, as for `sale`.
    public func settlement(
        merchantReference: String = "",
        receiptTimeout: Int? = nil
    ) throws -> EcrSettlement {
        let message = try build(
            .settlement,
            merchantReference: merchantReference,
            receiptTimeout: receiptTimeout
        )
        switch exchange(message) {
        case .failure(let failure):
            return .failed(merchantReference: message.merchantReference, failure: failure)
        case .success(let json):
            return EcrTerminal.settlement(
                from: json,
                merchantReference: message.merchantReference,
                minorUnitDigits: config.minorUnitDigits
            )
        }
    }

    public func receipt(
        receiptNumber: String,
        transactionDate: String,
        originalTerminalId: String = "",
        merchantReference: String = ""
    ) throws -> EcrReceipt {
        guard !receiptNumber.trimmed.isEmpty else {
            throw EcrInvalidArgument("A receipt needs a receipt number")
        }

        let message = try build(
            .receipt,
            originalStan: receiptNumber,
            originalTerminalId: originalTerminalId,
            originalDate: transactionDate,
            merchantReference: merchantReference
        )

        switch exchange(message) {
        case .failure(let failure):
            return .failed(merchantReference: message.merchantReference, failure: failure)
        case .success(let json):
            return EcrTerminal.receipt(
                from: json,
                merchantReference: message.merchantReference
            )
        }
    }

    public func cancel() {
        liveLock.lock()
        cancelled = true
        liveLock.unlock()
        (channel as? TcpEcrChannel)?.cancel()
    }

    private func inquiryAnswer(_ message: EcrMessage) -> EcrInquiry {
        switch exchange(message) {
        case .failure(let failure):
            return .failed(merchantReference: message.merchantReference, failure: failure)
        case .success(let json):
            return EcrTerminal.inquiry(
                from: json,
                merchantReference: message.merchantReference,
                minorUnitDigits: config.minorUnitDigits
            )
        }
    }

    private func lost(_ reference: String, _ failure: EcrFailure) -> EcrResult {
        let plain = EcrResult.failed(
            merchantReference: reference,
            failure: failure,
            recovered: nil
        )

        guard config.autoInquireOnFailure else { return plain }
        guard failure.outcomeUnknown else { return plain }
        guard !reference.isEmpty else { return plain }

        liveLock.lock()
        let abandoned = cancelled
        liveLock.unlock()
        guard !abandoned else { return plain }

        logger.debug("Lost the answer for \(reference) — asking what became of it")

        let found = try? inquireByReference(reference)

        return .failed(merchantReference: reference, failure: failure, recovered: found)
    }

    private func build(
        _ type: EcrTransactionType,
        amount: Decimal? = nil,
        originalStan: String = "",
        originalTerminalId: String = "",
        originalDate: String = "",
        originalReference: String = "",
        merchantReference: String = "",
        customFields: [EcrCustomField] = [],
        printAt: EcrPrintAt? = nil,
        receiptTimeout: Int? = nil
    ) throws -> EcrMessage {
        let message = try EcrMessage.build(
            type: type,
            config: config,
            terminalSerial: serialNumber,
            amount: amount,
            originalStan: originalStan,
            originalTerminalId: originalTerminalId,
            originalDate: originalDate,
            originalReference: originalReference,
            merchantReference: merchantReference,
            customFields: customFields,
            printAt: printAt,
            receiptTimeout: receiptTimeout
        )

        logger.debug(
            "Sending \(type.rawValue) \(message.merchantReference) "
                + "to \(channel.endpoint)"
        )
        logger.debug(EcrMessageCodec.text(message.json))
        return message
    }

    private func exchange(_ message: EcrMessage) -> Result<[String: Any], EcrFailure> {
        liveLock.lock()
        if cancelled {
            liveLock.unlock()
            return .failure(.connectionLost("Cancelled before the request was sent"))
        }
        liveLock.unlock()

        do {
            let body = try JSONSerialization.data(withJSONObject: message.json, options: [])
            let reply = try channel.exchange(body: body, timeout: config.responseTimeout)
            let answer = try EcrMessageCodec.parse(reply)
            logger.debug("Received \(EcrMessageCodec.text(answer))")

            if let rejection = untrustworthy(answer, sent: message) {
                logger.debug("Rejected the answer: \(rejection.message)")
                return .failure(rejection)
            }
            return .success(answer)
        } catch is EcrChannelTimeout {
            return .failure(
                .timeout(
                    "The terminal did not answer within \(Int(config.responseTimeout))s. "
                        + "The transaction may still have completed — inquire before retrying."
                ))
        } catch let error as EcrSocket.SocketError {
            return .failure(
                EcrTerminal.failure(
                    for: error,
                    endpoint: channel.endpoint,
                    responseTimeout: config.responseTimeout
                ))
        } catch let error as EcrFrameError {
            let reason = error.errorDescription ?? "Framing error"
            if reason.contains("empty message") || reason.contains("does not fit") {
                return .failure(.malformed(reason))
            }
            if reason.contains("closed the connection") {
                return .failure(.connectionLost(reason))
            }
            return .failure(.unreachable("\(reason) (\(channel.endpoint))"))
        } catch let error as EcrMessageCodec.CodecError {
            switch error {
            case .tooLarge(let message):
                return .failure(.malformed(message))
            case .empty:
                return .failure(.malformed("Terminal returned an empty message"))
            case .notJson(let message):
                return .failure(.malformed(message))
            }
        } catch {
            let reason = error.localizedDescription
            if reason.contains("not valid JSON") || reason.contains("empty message") {
                return .failure(.malformed(reason))
            }
            if reason.contains("closed the connection") {
                return .failure(.connectionLost(reason))
            }
            return .failure(.unreachable("\(reason) (\(channel.endpoint))"))
        }
    }

    private func untrustworthy(_ answer: [String: Any], sent: EcrMessage) -> EcrFailure? {
        guard config.signsMessages else { return nil }

        guard !ecrString(answer, SecureHash.field).isEmpty else {
            return .unauthenticated(
                "The terminal's answer carried no signature. This till is set to "
                    + "sign, so the terminal must hold the same key: check what is "
                    + "provisioned on it, or leave secureHashKey empty to talk to a "
                    + "terminal that has none."
            )
        }

        guard SecureHash.verify(answer, key: config.secureHashKey) else {
            return .unauthenticated(
                "The answer's signature did not match this till's key. The key on "
                    + "this till and the key on the terminal are not the same."
            )
        }

        guard ecrString(answer, "nonce") == sent.nonce else {
            return .unauthenticated(
                "The answer belongs to a different request. The transaction "
                    + "may still have completed — inquire before retrying."
            )
        }

        return nil
    }

    private static func failure(
        for error: EcrSocket.SocketError,
        endpoint: String,
        responseTimeout: TimeInterval
    ) -> EcrFailure {
        switch error {
        case .unreachable(let message):
            return .unreachable("\(message) (\(endpoint))")
        case .timedOut:
            return .timeout(
                "The terminal did not answer within \(Int(responseTimeout))s. "
                    + "The transaction may still have completed — inquire before retrying."
            )
        case .closed(let message):
            return .connectionLost(message)
        case .cancelled:
            return .connectionLost("The exchange was cancelled by the caller")
        }
    }
}
