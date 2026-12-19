#if DEBUG
import Foundation

/// Minimal client for Paylink's REST API (`restapi.paylink.sa` / `restpilot.paylink.sa`).
/// Note: Before publishing to the App Store, move `apiId` and `secretKey` behind a server
/// endpoint so secret credentials are never shipped inside the app binary.
enum PaylinkConfig {
    static let useSandbox = false

    static var baseURL: String {
        useSandbox ? "https://restpilot.paylink.sa" : "https://restapi.paylink.sa"
    }

    static var apiId: String {
        localConfig["apiId"] ?? ProcessInfo.processInfo.environment["PAYLINK_API_ID"] ?? ""
    }

    static var secretKey: String {
        localConfig["secretKey"] ?? ProcessInfo.processInfo.environment["PAYLINK_SECRET_KEY"] ?? ""
    }

    static var isConfigured: Bool { !apiId.isEmpty && !secretKey.isEmpty }

    private static let localConfig: [String: String] = {
        guard let url = Bundle.main.url(forResource: "PaylinkLocal", withExtension: "plist"),
              let dict = NSDictionary(contentsOf: url) as? [String: String] else {
            return [:]
        }
        return dict
    }()

    /// Fixed USD -> SAR peg used for display and invoice conversion.
    static let usdToSarRate: Double = 3.75
    static let minimumUSD: Double = 5.0

    /// Intercepted inside the in-app WebView when Paylink finishes or cancels checkout.
    static let callbackURLString = "https://duolm.app/paylink/callback"
    static let cancelURLString = "https://duolm.app/paylink/cancel"

    static func convertUSDToSAR(_ usd: Double) -> Double {
        ((usd * usdToSarRate) * 100).rounded() / 100
    }
}

struct PaylinkInvoice: Identifiable, Sendable {
    let transactionNo: String
    let orderNumber: String
    let paymentURL: URL
    let usdAmount: Double
    let sarAmount: Double

    var id: String { transactionNo }
}

struct PaylinkVerificationResult: Sendable {
    let transactionNo: String
    let orderStatus: String
    let amount: Double?
    let receiptURL: URL?

    var isPaid: Bool {
        orderStatus.caseInsensitiveCompare("Paid") == .orderedSame
    }
}

enum PaylinkError: LocalizedError {
    case invalidAmount
    case invalidResponse
    case apiError(String)
    case missingPaymentURL

    var errorDescription: String? {
        switch self {
        case .invalidAmount:
            L("الحد الأدنى للدعم هو 5 دولار أمريكي.", "The minimum support amount is $5.00 USD.")
        case .invalidResponse:
            L("تعذّر قراءة رد بوابة باي لينك. حاول مرة أخرى.", "Could not read the response from Paylink. Please try again.")
        case .apiError(let message):
            message
        case .missingPaymentURL:
            L("لم تُرجع باي لينك رابط الدفع.", "Paylink did not return a payment URL.")
        }
    }
}

actor PaylinkService {
    static let shared = PaylinkService()

    private let session: URLSession
    private var cachedToken: String?
    private var tokenExpiry: Date = .distantPast

    init(session: URLSession = .shared) {
        self.session = session
    }

    func createInvoice(
        usdAmount: Double,
        clientName: String,
        clientMobile: String
    ) async throws -> PaylinkInvoice {
        let normalizedUSD = ((usdAmount) * 100).rounded() / 100
        guard normalizedUSD >= PaylinkConfig.minimumUSD else {
            throw PaylinkError.invalidAmount
        }

        let sarAmount = PaylinkConfig.convertUSDToSAR(normalizedUSD)
        let token = try await fetchToken()

        let orderNumber = "DUOLM-\(Int(Date().timeIntervalSince1970))-\(Int.random(in: 100...999))"
        let cleanName = clientName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanMobile = clientMobile.trimmingCharacters(in: .whitespacesAndNewlines)

        let usdText = String(format: "%.2f", normalizedUSD)
        let sarText = String(format: "%.2f", sarAmount)

        let payload: [String: Any] = [
            "orderNumber": orderNumber,
            "amount": sarAmount,
            "currency": "SAR",
            "callBackUrl": PaylinkConfig.callbackURLString,
            "cancelUrl": PaylinkConfig.cancelURLString,
            "clientName": cleanName.isEmpty ? L("داعم DuoLM", "DuoLM Supporter") : cleanName,
            "clientMobile": cleanMobile.isEmpty ? "0500000000" : cleanMobile,
            "note": "Support DuoLM Developer ($\(usdText) USD = \(sarText) SAR)",
            "products": [
                [
                    "title": "Support DuoLM Developer ($\(usdText) USD)",
                    "price": sarAmount,
                    "qty": 1
                ]
            ]
        ]

        guard let url = URL(string: "\(PaylinkConfig.baseURL)/api/addInvoice") else {
            throw PaylinkError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 25
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw PaylinkError.invalidResponse
        }

        if http.statusCode == 401 {
            cachedToken = nil
            tokenExpiry = .distantPast
        }

        let decoded = try JSONDecoder().decode(AddInvoiceResponse.self, from: data)
        guard (200...299).contains(http.statusCode), decoded.success != false else {
            let reason = decoded.paymentErrors ?? decoded.detail ?? decoded.title ?? "HTTP \(http.statusCode)"
            throw PaylinkError.apiError(reason)
        }

        guard let tx = decoded.transactionNo, !tx.isEmpty else {
            throw PaylinkError.invalidResponse
        }

        let urlCandidate = decoded.mobileUrl ?? decoded.url
        guard let rawURL = urlCandidate, let paymentURL = URL(string: rawURL) else {
            throw PaylinkError.missingPaymentURL
        }

        return PaylinkInvoice(
            transactionNo: tx,
            orderNumber: orderNumber,
            paymentURL: paymentURL,
            usdAmount: normalizedUSD,
            sarAmount: sarAmount
        )
    }

    func verifyInvoice(transactionNo: String) async throws -> PaylinkVerificationResult {
        let token = try await fetchToken()
        guard let url = URL(string: "\(PaylinkConfig.baseURL)/api/getInvoice/\(transactionNo)") else {
            throw PaylinkError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw PaylinkError.invalidResponse
        }

        let decoded = try JSONDecoder().decode(GetInvoiceResponse.self, from: data)
        let receipt = decoded.paymentReceipt?.receiptUrl.flatMap { URL(string: $0) }
        return PaylinkVerificationResult(
            transactionNo: decoded.transactionNo ?? transactionNo,
            orderStatus: decoded.orderStatus ?? "Unknown",
            amount: decoded.amount,
            receiptURL: receipt
        )
    }

    private func fetchToken() async throws -> String {
        guard PaylinkConfig.isConfigured else {
            throw PaylinkError.apiError(L("مفاتيح باي لينك غير مضبوطة محلياً.", "Paylink credentials are not configured locally."))
        }
        if let cachedToken, Date() < tokenExpiry {
            return cachedToken
        }

        guard let url = URL(string: "\(PaylinkConfig.baseURL)/api/auth") else {
            throw PaylinkError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "apiId": PaylinkConfig.apiId,
            "secretKey": PaylinkConfig.secretKey,
            "persistToken": false
        ])

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw PaylinkError.invalidResponse
        }

        let decoded = try JSONDecoder().decode(AuthResponse.self, from: data)
        guard (200...299).contains(http.statusCode), let token = decoded.idToken, !token.isEmpty else {
            let reason = decoded.detail ?? decoded.title ?? L("فشل التحقق من بوابة باي لينك (HTTP \(http.statusCode)).", "Paylink authentication failed (HTTP \(http.statusCode)).")
            throw PaylinkError.apiError(reason)
        }

        cachedToken = token
        // Paylink non-persistent tokens last ~30 minutes; refresh a bit early.
        tokenExpiry = Date().addingTimeInterval(25 * 60)
        return token
    }
}

private struct AuthResponse: Decodable {
    let idToken: String?
    let title: String?
    let detail: String?

    enum CodingKeys: String, CodingKey {
        case idToken = "id_token"
        case title
        case detail
    }
}

private struct AddInvoiceResponse: Decodable {
    let transactionNo: String?
    let url: String?
    let mobileUrl: String?
    let orderStatus: String?
    let success: Bool?
    let paymentErrors: String?
    let title: String?
    let detail: String?
}

private struct GetInvoiceResponse: Decodable {
    let transactionNo: String?
    let orderStatus: String?
    let amount: Double?
    let paymentReceipt: PaymentReceipt?

    struct PaymentReceipt: Decodable {
        let receiptUrl: String?
    }
}
#endif
