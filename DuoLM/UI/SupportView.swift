#if DEBUG
import SwiftUI
import WebKit

struct SupportView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var useCustomAmount = false
    @State private var customAmountText = ""
    @State private var clientName = ""
    @State private var clientMobile = ""
    @State private var showDonorDetails = false

    @State private var isCreatingInvoice = false
    @State private var isVerifying = false
    @State private var activeInvoice: PaylinkInvoice?
    @State private var errorMessage: String?
    @State private var resultBanner: SupportResult?

    private var parsedCustomAmount: Double? {
        let normalized = customAmountText.normalizedDecimalString
        guard !normalized.isEmpty else { return nil }
        return Double(normalized)
    }

    private var selectedUSD: Double? {
        if !useCustomAmount { return PaylinkConfig.minimumUSD }
        guard let value = parsedCustomAmount, value >= PaylinkConfig.minimumUSD else { return nil }
        return (value * 100).rounded() / 100
    }

    private var convertedSAR: Double? {
        selectedUSD.map { PaylinkConfig.convertUSDToSAR($0) }
    }

    private var customAmountTooLow: Bool {
        guard useCustomAmount, let value = parsedCustomAmount else { return false }
        return value < PaylinkConfig.minimumUSD
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    headerCard

                    if let resultBanner {
                        resultCard(resultBanner)
                    }

                    amountCard

                    conversionNoticeCard

                    donorDetailsCard

                    if let errorMessage {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(Color.duoRed)
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(Color.ink)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.panel, in: RoundedRectangle(cornerRadius: 14))
                    }

                    payButton

                    Text(L(
                        "الدفع الآمن عبر بوابة باي لينك (Paylink) — يدعم مدى والبطاقات البنكية.",
                        "Secure payment via Paylink gateway — supports mada and bank cards."
                    ))
                    .font(.caption)
                    .foregroundStyle(Color.quiet)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .multilineTextAlignment(.center)
                    .padding(.top, 2)

                    VStack(spacing: 3) {
                        Text(L("المطور: مؤيد خياط (Moayyad Khayyat) © 2026", "Developer: Moayyad Khayyat © 2026"))
                            .font(.caption2)
                            .foregroundStyle(Color.quiet)
                        Link("Contact@mkh.sa", destination: URL(string: "mailto:Contact@mkh.sa")!)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Color.duoGreen)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
                }
                .padding(16)
            }
            .background(Color.ground.ignoresSafeArea())
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(L("ادعمني", "Support Me"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("إغلاق", "Close")) { dismiss() }
                }
            }
            .sheet(item: $activeInvoice) { invoice in
                PaylinkCheckoutSheet(invoice: invoice) { outcome in
                    activeInvoice = nil
                    handleCheckoutOutcome(outcome, for: invoice)
                }
            }
        }
    }

    private var headerCard: some View {
        Panel {
            HStack(spacing: 12) {
                Image(systemName: "heart.fill")
                    .font(.title2)
                    .foregroundStyle(Color.duoRed)
                    .frame(width: 44, height: 44)
                    .background(Color.raised, in: RoundedRectangle(cornerRadius: 12))

                VStack(alignment: .leading, spacing: 3) {
                    Text(L("ادعم تطوير DuoLM", "Support DuoLM Development"))
                        .font(.headline)
                    Text(L(
                        "مساهمتك تساعد على استمرار تطوير التطبيق وتحسينه كمطور مستقل.",
                        "Your support helps keep DuoLM updated and improved by an independent developer."
                    ))
                    .font(.footnote)
                    .foregroundStyle(Color.quiet)
                }
            }
        }
    }

    private var amountCard: some View {
        Panel {
            Text(L("اختر مبلغ الدعم (بالدولار الأمريكي)", "Choose support amount (USD)"))
                .font(.headline)

            Button {
                useCustomAmount = false
                errorMessage = nil
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("دعم سريع — $5 دولار", "Quick Support — $5 USD"))
                            .font(.body.weight(.semibold))
                        Text(L("يعادل 18.75 ريال سعودي", "Equals 18.75 SAR"))
                            .font(.caption)
                            .foregroundStyle(!useCustomAmount ? Color.ground.opacity(0.8) : Color.quiet)
                    }
                    Spacer()
                    Image(systemName: !useCustomAmount ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                }
                .foregroundStyle(!useCustomAmount ? Color.ground : Color.ink)
                .padding(14)
                .frame(maxWidth: .infinity)
                .background(!useCustomAmount ? Color.ink : Color.raised, in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 8) {
                Button {
                    useCustomAmount = true
                    errorMessage = nil
                } label: {
                    HStack {
                        Text(L("مبلغ آخر (5 دولار أو أكثر)", "Custom amount ($5 or more)"))
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Image(systemName: useCustomAmount ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(useCustomAmount ? Color.ink : Color.quiet)
                    }
                    .foregroundStyle(Color.ink)
                }
                .buttonStyle(.plain)

                if useCustomAmount {
                    HStack(spacing: 10) {
                        Text("$")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Color.quiet)
                        TextField(L("مثال: 10 أو 25", "e.g. 10 or 25"), text: $customAmountText)
                            .keyboardType(.decimalPad)
                            .font(.title3.weight(.semibold).monospacedDigit())
                            .environment(\.layoutDirection, .leftToRight)
                        Text("USD")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Color.quiet)
                    }
                    .padding(12)
                    .background(Color.raised, in: RoundedRectangle(cornerRadius: 12))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(customAmountTooLow ? Color.duoRed : Color.hairline, lineWidth: 1)
                    }

                    if customAmountTooLow {
                        Text(L(
                            "الرجاء إدخال مبلغ 5 دولار أمريكي أو أكثر.",
                            "Please enter $5.00 USD or more."
                        ))
                        .font(.caption)
                        .foregroundStyle(Color.duoRed)
                    }
                }
            }
        }
    }

    private var conversionNoticeCard: some View {
        Panel {
            HStack(spacing: 8) {
                Image(systemName: "arrow.left.arrow.right.circle.fill")
                    .foregroundStyle(Color.ink)
                Text(L("توضيح العملة قبل الدفع", "Currency Notice Before Payment"))
                    .font(.subheadline.weight(.semibold))
            }

            if let usd = selectedUSD, let sar = convertedSAR {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("المبلغ بالدولار", "Amount in USD"))
                            .font(.caption)
                            .foregroundStyle(Color.quiet)
                        Text("$\(usd.formatted2) USD")
                            .font(.title3.weight(.bold).monospacedDigit())
                            .environment(\.layoutDirection, .leftToRight)
                    }
                    Spacer()
                    Image(systemName: AppLanguage.isArabic ? "arrow.left" : "arrow.right")
                        .foregroundStyle(Color.quiet)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(L("يُخصم بالريال", "Charged in SAR"))
                            .font(.caption)
                            .foregroundStyle(Color.quiet)
                        Text(L("\(sar.formatted2) ر.س", "\(sar.formatted2) SAR"))
                            .font(.title3.weight(.bold).monospacedDigit())
                    }
                }
                .padding(12)
                .background(Color.raised, in: RoundedRectangle(cornerRadius: 12))

                Text(L(
                    "سيتم تحويل المبلغ تلقائيًا من الدولار الأمريكي (USD) إلى الريال السعودي (SAR) بسعر الصرف الثابت (1 دولار = 3.75 ريال) عند إتمام الدفع عبر بوابة باي لينك، لذلك سيظهر لك المبلغ النهائي بالريال السعودي (\(sar.formatted2) ر.س) في صفحة الدفع.",
                    "Your payment will be automatically converted from USD to Saudi Riyal (SAR) at the fixed rate ($1 = 3.75 SAR) when sent to Paylink, so the final checkout page will display \(sar.formatted2) SAR."
                ))
                .font(.footnote)
                .foregroundStyle(Color.quiet)
            } else {
                Text(L(
                    "جميع المبالغ بالدولار تُحوّل تلقائيًا إلى الريال السعودي (1 دولار = 3.75 ريال) قبل الانتقال إلى صفحة دفع باي لينك.",
                    "All USD amounts are automatically converted to Saudi Riyal ($1 = 3.75 SAR) before opening the Paylink checkout page."
                ))
                .font(.footnote)
                .foregroundStyle(Color.quiet)
            }
        }
    }

    private var donorDetailsCard: some View {
        Panel {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showDonorDetails.toggle() }
            } label: {
                HStack {
                    Text(L("بيانات الداعم (اختياري)", "Supporter details (optional)"))
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Image(systemName: showDonorDetails ? "chevron.up" : "chevron.down")
                        .font(.caption)
                        .foregroundStyle(Color.quiet)
                }
                .foregroundStyle(Color.ink)
            }
            .buttonStyle(.plain)

            if showDonorDetails {
                TextField(L("الاسم", "Name"), text: $clientName)
                    .textContentType(.name)
                    .padding(12)
                    .background(Color.raised, in: RoundedRectangle(cornerRadius: 12))
                TextField(L("رقم الجوال (مثال: 05XXXXXXXX)", "Mobile number (e.g. 05XXXXXXXX)"), text: $clientMobile)
                    .keyboardType(.phonePad)
                    .textContentType(.telephoneNumber)
                    .environment(\.layoutDirection, .leftToRight)
                    .padding(12)
                    .background(Color.raised, in: RoundedRectangle(cornerRadius: 12))
                Text(L(
                    "إذا تركتها فارغة سيتم استخدام بيانات عامة لإصدار فاتورة باي لينك.",
                    "If left empty, default placeholder details are used to issue the Paylink invoice."
                ))
                .font(.caption)
                .foregroundStyle(Color.quiet)
            }
        }
    }

    private var payButton: some View {
        Button {
            Task { await startPayment() }
        } label: {
            if isCreatingInvoice || isVerifying {
                HStack(spacing: 10) {
                    ProgressView()
                        .tint(Color.ground)
                    Text(isVerifying
                         ? L("جاري التحقق من حالة الدفع…", "Verifying payment status…")
                         : L("جاري تجهيز صفحة باي لينك…", "Preparing Paylink checkout…"))
                }
            } else if let usd = selectedUSD, let sar = convertedSAR {
                Text(L(
                    "ادفع عبر باي لينك — $\(usd.formatted2) (\(sar.formatted2) ر.س)",
                    "Pay with Paylink — $\(usd.formatted2) (\(sar.formatted2) SAR)"
                ))
            } else {
                Text(L("أدخل مبلغًا صحيحًا (5 دولار أو أكثر)", "Enter a valid amount ($5 or more)"))
            }
        }
        .buttonStyle(StrongButton())
        .disabled(selectedUSD == nil || isCreatingInvoice || isVerifying)
    }

    private func resultCard(_ result: SupportResult) -> some View {
        Panel {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: result.isSuccess ? "checkmark.seal.fill" : "info.circle.fill")
                    .font(.title3)
                    .foregroundStyle(result.isSuccess ? Color.green : Color.duoRed)
                VStack(alignment: .leading, spacing: 4) {
                    Text(result.title)
                        .font(.headline)
                    Text(result.message)
                        .font(.footnote)
                        .foregroundStyle(Color.quiet)
                    if let receiptURL = result.receiptURL {
                        Button(L("عرض الإيصال", "View Receipt")) {
                            openURL(receiptURL)
                        }
                        .font(.footnote.weight(.semibold))
                        .padding(.top, 4)
                    }
                }
            }
        }
    }

    @MainActor
    private func startPayment() async {
        guard let usd = selectedUSD else { return }
        errorMessage = nil
        resultBanner = nil
        isCreatingInvoice = true
        defer { isCreatingInvoice = false }

        do {
            let invoice = try await PaylinkService.shared.createInvoice(
                usdAmount: usd,
                clientName: clientName,
                clientMobile: clientMobile
            )
            activeInvoice = invoice
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func handleCheckoutOutcome(_ outcome: PaylinkCheckoutOutcome, for invoice: PaylinkInvoice) {
        switch outcome {
        case .cancelled:
            resultBanner = SupportResult(
                isSuccess: false,
                title: L("تم إلغاء الدفع", "Payment cancelled"),
                message: L("لم يتم إتمام العملية. يمكنك المحاولة في أي وقت.", "No payment was completed. You can try again anytime."),
                receiptURL: nil
            )
        case .completedCallback(let returnedTx):
            let tx = returnedTx ?? invoice.transactionNo
            Task { await verifyPayment(transactionNo: tx, invoice: invoice) }
        }
    }

    @MainActor
    private func verifyPayment(transactionNo: String, invoice: PaylinkInvoice) async {
        isVerifying = true
        defer { isVerifying = false }

        do {
            let verification = try await PaylinkService.shared.verifyInvoice(transactionNo: transactionNo)
            if verification.isPaid {
                resultBanner = SupportResult(
                    isSuccess: true,
                    title: L("شكرًا جزيلًا لدعمك!", "Thank you so much for your support!"),
                    message: L(
                        "تم تأكيد دفعتك بقيمة \(invoice.sarAmount.formatted2) ر.س ($\(invoice.usdAmount.formatted2)). رقم العملية: \(verification.transactionNo)",
                        "Your payment of \(invoice.sarAmount.formatted2) SAR ($\(invoice.usdAmount.formatted2)) is confirmed. Transaction: \(verification.transactionNo)"
                    ),
                    receiptURL: verification.receiptURL
                )
            } else {
                resultBanner = SupportResult(
                    isSuccess: false,
                    title: L("حالة الدفع: \(verification.orderStatus)", "Payment status: \(verification.orderStatus)"),
                    message: L(
                        "رقم العملية: \(verification.transactionNo). إذا تم الخصم من حسابك فقد يستغرق التحديث لحظات.",
                        "Transaction: \(verification.transactionNo). If charged, confirmation may take a moment."
                    ),
                    receiptURL: verification.receiptURL
                )
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct SupportResult {
    let isSuccess: Bool
    let title: String
    let message: String
    let receiptURL: URL?
}

private enum PaylinkCheckoutOutcome {
    case completedCallback(transactionNo: String?)
    case cancelled
}

private struct PaylinkCheckoutSheet: View {
    let invoice: PaylinkInvoice
    let onFinish: (PaylinkCheckoutOutcome) -> Void

    @State private var isLoading = true
    @State private var didFinish = false

    var body: some View {
        NavigationStack {
            ZStack {
                PaylinkWebView(
                    url: invoice.paymentURL,
                    isLoading: $isLoading,
                    onIntercept: { outcome in
                        guard !didFinish else { return }
                        didFinish = true
                        onFinish(outcome)
                    }
                )
                .ignoresSafeArea(edges: .bottom)

                if isLoading {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(L(
                            "جاري فتح صفحة الدفع (\(invoice.sarAmount.formatted2) ر.س)…",
                            "Opening checkout (\(invoice.sarAmount.formatted2) SAR)…"
                        ))
                        .font(.footnote)
                        .foregroundStyle(Color.quiet)
                    }
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .navigationTitle("Paylink • \(invoice.sarAmount.formatted2) \(L("ر.س", "SAR"))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("إلغاء", "Cancel")) {
                        guard !didFinish else { return }
                        didFinish = true
                        onFinish(.cancelled)
                    }
                }
            }
        }
        .interactiveDismissDisabled()
    }
}

private struct PaylinkWebView: UIViewRepresentable {
    let url: URL
    @Binding var isLoading: Bool
    let onIntercept: (PaylinkCheckoutOutcome) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isLoading: $isLoading, onIntercept: onIntercept)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        @Binding var isLoading: Bool
        let onIntercept: (PaylinkCheckoutOutcome) -> Void

        init(isLoading: Binding<Bool>, onIntercept: @escaping (PaylinkCheckoutOutcome) -> Void) {
            _isLoading = isLoading
            self.onIntercept = onIntercept
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            isLoading = true
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoading = false
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            isLoading = false
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let targetURL = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }

            let absolute = targetURL.absoluteString
            if absolute.hasPrefix(PaylinkConfig.callbackURLString) {
                let components = URLComponents(url: targetURL, resolvingAgainstBaseURL: false)
                let tx = components?.queryItems?.first(where: { $0.name.lowercased() == "transactionno" })?.value
                decisionHandler(.cancel)
                onIntercept(.completedCallback(transactionNo: tx))
                return
            }

            if absolute.hasPrefix(PaylinkConfig.cancelURLString) {
                decisionHandler(.cancel)
                onIntercept(.cancelled)
                return
            }

            decisionHandler(.allow)
        }
    }
}

private extension Double {
    var formatted2: String {
        String(format: "%.2f", self)
    }
}

private extension String {
    var normalizedDecimalString: String {
        let arabicDigits: [Character: Character] = [
            "٠": "0", "١": "1", "٢": "2", "٣": "3", "٤": "4",
            "٥": "5", "٦": "6", "٧": "7", "٨": "8", "٩": "9",
            "٫": ".", "،": ".", ",": "."
        ]
        var result = ""
        for ch in trimmingCharacters(in: .whitespacesAndNewlines) {
            if let mapped = arabicDigits[ch] {
                result.append(mapped)
            } else if ch.isNumber || ch == "." {
                result.append(ch)
            }
        }
        return result
    }
}
#endif
