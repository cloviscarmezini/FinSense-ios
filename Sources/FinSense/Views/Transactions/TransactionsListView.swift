// Sources/FinSense/Views/Transactions/TransactionsListView.swift
import SwiftUI

public enum TransactionFilterTab: String, CaseIterable, Identifiable {
    case all = "Todos"
    case expenses = "Despesas"
    case incomes = "Receitas"
    case pending = "Pendentes"

    public var id: String { rawValue }
}

public struct TransactionsListView: View {
    @ObservedObject var store: FinancialDataStore
    @ObservedObject var syncService: CloudSyncService
    @ObservedObject var authService: AuthService

    private struct InvoicePaymentSheetContext: Identifiable {
        let id = UUID()
        let card: CreditCard
        let summary: CreditCardInvoiceSummary
    }

    @State private var selectedFilter: TransactionFilterTab = .all
    @State private var searchText: String = ""
    @State private var isSearchVisible: Bool = false
    @State private var isAddSheetPresented: Bool = false
    @State private var isMonthPickerPresented: Bool = false
    @State private var editingTransaction: FinancialTransaction? = nil
    @State private var confirmingInstallmentPaymentTx: FinancialTransaction? = nil
    @State private var payingInvoiceContext: InvoicePaymentSheetContext? = nil
    @State private var transactionPendingPaymentToggle: FinancialTransaction? = nil
    @State private var transactionPendingDeletion: FinancialTransaction? = nil
    @State private var isBulkSelectionMode: Bool = false
    @State private var selectedTransactionIds: Set<UUID> = []
    @State private var showBulkPaymentConfirmation: Bool = false

    public init(
        store: FinancialDataStore,
        syncService: CloudSyncService,
        authService: AuthService
    ) {
        self.store = store
        self.syncService = syncService
        self.authService = authService
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                LiquidColors.background(for: .dark)
                    .ignoresSafeArea()

                VStack(spacing: 12) {
                    // Header de Navegação
                    LiquidNavigationBar(
                        syncService: syncService,
                        title: "Extrato",
                        subtitle: nil,
                        trailingIcon: "plus"
                    ) {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        isAddSheetPresented = true
                    }

                    // Seletor e Navegação de Mês
                    PeriodNavigatorBar(
                        title: AppFormatters.monthYear(store.selectedMonth),
                        isCurrentPeriod: store.isInMonth(Date(), monthReference: store.selectedMonth),
                        onPrevious: { store.changeMonth(by: -1) },
                        onNext: { store.changeMonth(by: 1) },
                        onSelectPeriod: { isMonthPickerPresented = true },
                        onJumpToToday: { store.selectedMonth = Date() }
                    )

                    // Cards de Resumo Rápido do Filtro
                    filterSummaryCards

                    // Alerta de Descasamento de Caixa (Vale Intramês em 2 Níveis)
                    let intraAnalysis = store.buildIntraMonthCashFlowAnalysis(for: store.selectedMonth)
                    if intraAnalysis.alertLevel != .none && !store.isMonthPriorToCurrent(store.selectedMonth) {
                        let isConfirmed = intraAnalysis.alertLevel == .confirmedDeficit
                        let bannerColorHex = isConfirmed ? "#EF4444" : "#F59E0B"
                        HStack(spacing: 10) {
                            Image(systemName: isConfirmed ? "exclamationmark.triangle.fill" : "exclamationmark.circle.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(Color(hex: bannerColorHex))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(
                                    isConfirmed
                                        ? (intraAnalysis.isTemporaryTrough ? "Vale de caixa intramês" : "Falta de caixa confirmada")
                                        : "Possibilidade de caixa negativo"
                                )
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Color(hex: bannerColorHex))
                                Text(intraAnalysis.alertSummaryText ?? "Faltará saldo no período")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            IntraMonthSparklineView(analysis: intraAnalysis, height: 22)
                                .frame(width: 85)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 12)
                                .fill(Color(hex: bannerColorHex).opacity(0.10))
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(hex: bannerColorHex).opacity(0.32), lineWidth: 0.9))
                        )
                        .padding(.horizontal, 20)
                    }

                    // Pílulas Deslizantes de Filtro (Scroll horizontal para nunca achatar)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(TransactionFilterTab.allCases) { tab in
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) {
                                        selectedFilter = tab
                                    }
                                } label: {
                                    Text(tab.rawValue)
                                        .font(.system(size: 13, weight: selectedFilter == tab ? .bold : .medium))
                                        .foregroundStyle(selectedFilter == tab ? .white : Color.primary)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 7)
                                        .background {
                                            if selectedFilter == tab {
                                                Capsule()
                                                    .fill(Color(hex: "#0284C7"))
                                            } else {
                                                Capsule()
                                                    .fill(.ultraThinMaterial)
                                                    .overlay(Capsule().stroke(Color.white.opacity(0.2), lineWidth: 0.8))
                                            }
                                        }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 20)
                    }

                    // Barra de Seleção em Massa (ativada ao segurar uma transação)
                    if isBulkSelectionMode {
                        bulkSelectionHeaderBar
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    // Campo de Busca (revelado ao puxar a tela para baixo)
                    if isSearchVisible || !searchText.isEmpty {
                        searchBarView
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    // Lista de Transações com detecção de scroll
                    ScrollView {
                        // Marcador para detecção de scroll down
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: ScrollOffsetPreferenceKey.self,
                                value: proxy.frame(in: .named("extratoScroll")).minY
                            )
                        }
                        .frame(height: 0)

                        if filteredGroupedDays.isEmpty {
                            VStack(spacing: 12) {
                                Image(systemName: "tray.fill")
                                    .font(.system(size: 40))
                                    .foregroundStyle(Color.secondary.opacity(0.4))
                                Text("Nenhuma transação encontrada")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(Color.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 60)
                            .padding(.bottom, 72)
                        } else {
                            LazyVStack(spacing: 16) {
                                ForEach(filteredGroupedDays, id: \.date) { group in
                                    VStack(alignment: .leading, spacing: 8) {
                                        // Header do Dia
                                        HStack {
                                            Text(AppFormatters.dayGroupHeader(group.date))
                                                .font(.system(size: 12, weight: .bold))
                                                .foregroundStyle(Color.secondary)

                                            Spacer()

                                            Text(AppFormatters.currency(group.netAmount))
                                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                                .foregroundStyle(group.netAmount >= 0 ? Color(hex: "#10B981") : Color.secondary)
                                        }
                                        .padding(.horizontal, 24)

                                        // Linhas do Dia
                                        ForEach(group.transactions) { tx in
                                            TransactionRow(
                                                transaction: tx,
                                                store: store,
                                                intraMonthAnalysis: intraAnalysis,
                                                isBulkSelectionMode: isBulkSelectionMode,
                                                isSelected: selectedTransactionIds.contains(tx.id),
                                                onTap: {
                                                    if isBulkSelectionMode {
                                                        toggleBulkSelection(for: tx)
                                                    } else {
                                                        editingTransaction = tx
                                                    }
                                                },
                                                onTogglePaid: {
                                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                                    if tx.isCreditCardInvoicePayment && !tx.isPaid,
                                                       let cardId = tx.creditCardId,
                                                       let card = store.creditCard(for: cardId) {
                                                        let ymKey = tx.creditCardInvoiceYearMonthKey
                                                            ?? (store.calendar.component(.year, from: tx.date) * 100 + store.calendar.component(.month, from: tx.date))
                                                        let comps = CreditCardEngine.yearMonthComponents(fromKey: ymKey)
                                                        if let summary = store.invoiceSummary(for: cardId, year: comps.year, month: comps.month) {
                                                            payingInvoiceContext = InvoicePaymentSheetContext(card: card, summary: summary)
                                                            return
                                                        }
                                                    }
                                                    if !tx.isPaid && store.installmentCorrectionBreakdown(for: tx) != nil {
                                                        confirmingInstallmentPaymentTx = tx
                                                    } else {
                                                        transactionPendingPaymentToggle = tx
                                                    }
                                                },
                                                onLongPress: {
                                                    enterBulkSelection(with: tx)
                                                },
                                                onRequestDelete: {
                                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                                    transactionPendingDeletion = tx
                                                },
                                                isPendingDeletionConfirmation: transactionPendingDeletion?.id == tx.id
                                            )
                                            .padding(.horizontal, 20)
                                        }
                                    }
                                }
                            }
                            .padding(.top, 4)
                            .padding(.bottom, 72)
                        }
                    }
                    .coordinateSpace(name: "extratoScroll")
                    .onPreferenceChange(ScrollOffsetPreferenceKey.self) { offset in
                        if offset > 25 && !isSearchVisible {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                                isSearchVisible = true
                            }
                        } else if offset < -60 && isSearchVisible && searchText.isEmpty {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                                isSearchVisible = false
                            }
                        }
                    }
                }

                // Barra Flutuante de Confirmação em Massa
                if isBulkSelectionMode {
                    VStack {
                        Spacer()
                        bulkSelectionBottomBar
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .sheet(isPresented: $isAddSheetPresented) {
                TransactionDetailSheet(store: store, syncService: syncService)
            }
            .sheet(isPresented: $isMonthPickerPresented) {
                MonthPickerSheet(selectedMonth: $store.selectedMonth)
            }
            .sheet(item: $editingTransaction) { tx in
                TransactionDetailSheet(store: store, syncService: syncService, editingTransaction: tx)
            }
            .sheet(item: $confirmingInstallmentPaymentTx) { tx in
                ConfirmInstallmentPaymentModalSheet(store: store, transaction: tx)
            }
            .sheet(item: $payingInvoiceContext) { ctx in
                PayCreditCardInvoiceIOSSheet(store: store, card: ctx.card, summary: ctx.summary)
            }
            .alert(
                transactionPendingPaymentToggle.map { paymentAlertTitle(for: $0) } ?? "",
                isPresented: Binding(
                    get: { transactionPendingPaymentToggle != nil },
                    set: { if !$0 { transactionPendingPaymentToggle = nil } }
                ),
                presenting: transactionPendingPaymentToggle
            ) { tx in
                Button(tx.isPaid ? "Desfazer" : (tx.type == .expense ? "Confirmar Pagamento" : "Confirmar Recebimento")) {
                    _ = store.toggleTransactionPaid(transactionId: tx.id)
                    transactionPendingPaymentToggle = nil
                }
                Button("Cancelar", role: .cancel) {
                    transactionPendingPaymentToggle = nil
                }
            } message: { tx in
                Text(paymentAlertMessage(for: tx))
            }
            .alert(
                bulkPaymentAlertTitle,
                isPresented: $showBulkPaymentConfirmation
            ) {
                Button(bulkPaymentConfirmLabel) {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    _ = store.markTransactionsPaid(Array(selectedTransactionIds))
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                        isBulkSelectionMode = false
                        selectedTransactionIds.removeAll()
                    }
                }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text(bulkPaymentAlertMessage)
            }
            .alert(
                "Excluir Transação?",
                isPresented: Binding(
                    get: { transactionPendingDeletion != nil },
                    set: { if !$0 { transactionPendingDeletion = nil } }
                ),
                presenting: transactionPendingDeletion
            ) { tx in
                Button("Excluir", role: .destructive) {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    selectedTransactionIds.remove(tx.id)
                    store.deleteTransaction(tx.id)
                    transactionPendingDeletion = nil
                }
                Button("Cancelar", role: .cancel) {
                    transactionPendingDeletion = nil
                }
            } message: { tx in
                Text("\"\(tx.name)\" • \(AppFormatters.currency(store.effectiveTransactionAmount(for: tx))) • \(AppFormatters.shortDate(tx.date))\n\nDeseja realmente excluir esta transação?")
            }
        }
    }

    // MARK: - Barra de Busca Retrátil
    private var searchBarView: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14))
                .foregroundStyle(Color.secondary)

            TextField("Buscar por nome, conta ou valor...", text: $searchText)
                .font(.system(size: 14))

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.secondary)
                }
                .buttonStyle(.plain)
            } else if isSearchVisible {
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        isSearchVisible = false
                    }
                } label: {
                    Text("Cancelar")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(hex: "#0284C7"))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.15), lineWidth: 0.8))
        )
        .padding(.horizontal, 20)
    }

    // MARK: - Cards Resumo do Filtro
    private var filterSummaryCards: some View {
        let summary = store.buildUnifiedFinancialKPISummary(referenceDate: store.selectedMonth, isAnnual: false)

        let (leftTitle, leftAmount, leftColor, leftIcon, rightTitle, rightAmount, rightColor, rightIcon): (String, Double, String, String, String, Double, String, String) = {
            switch selectedFilter {
            case .all:
                return (
                    "Saldo em contas", summary.currentAccountBalanceNow, "#0284C7", "building.columns.fill",
                    summary.isPast ? "Resultado fechado" : "Balanço do mês", summary.transactionsNetBalance, summary.transactionsNetBalance >= 0 ? "#10B981" : "#EF4444", "chart.line.uptrend.xyaxis"
                )
            case .expenses:
                return (
                    "Total pago", summary.paidExpense, "#EF4444", "creditcard.fill",
                    "Total pendente", summary.pendingExpense, summary.pendingExpense > 0 ? "#EF4444" : "#10B981", "clock.fill"
                )
            case .incomes:
                return (
                    "Total de receitas", summary.projectedIncome, "#10B981", "arrow.down.left.circle.fill",
                    "Total recebido", summary.receivedIncome, "#059669", "checkmark.circle.fill"
                )
            case .pending:
                return (
                    "Despesas pendentes", summary.pendingExpense, "#EF4444", "exclamationmark.circle.fill",
                    "Receitas pendentes", summary.pendingIncome, "#10B981", "hourglass"
                )
            }
        }()

        return HStack(spacing: 12) {
            summaryMiniCard(title: leftTitle, amount: leftAmount, colorHex: leftColor, icon: leftIcon)
            summaryMiniCard(title: rightTitle, amount: rightAmount, colorHex: rightColor, icon: rightIcon)
        }
        .padding(.horizontal, 20)
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: selectedFilter)
    }

    private func summaryMiniCard(title: String, amount: Double, colorHex: String, icon: String) -> some View {
        LiquidGlassCard(cornerRadius: 16, padding: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color(hex: colorHex))
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.secondary)
                        .lineLimit(1)
                }

                Text(AppFormatters.currency(amount))
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private struct DayGroup {
        let date: Date
        let transactions: [FinancialTransaction]
        let netAmount: Double
    }

    private var filteredGroupedDays: [DayGroup] {
        let cal = Calendar.current
        var list = store.transactions(for: store.selectedMonth)
            .filter { store.isTransactionVisibleInCurrentScenario($0) }

        // Filtro por Segmento
        switch selectedFilter {
        case .all: break
        case .expenses: list = list.filter { $0.type == .expense }
        case .incomes: list = list.filter { $0.type == .income }
        case .pending: list = list.filter { !$0.isPaid }
        }

        // Busca
        if !searchText.isEmpty {
            let query = searchText.lowercased()
            list = list.filter {
                $0.name.lowercased().contains(query) ||
                $0.details.lowercased().contains(query) ||
                (store.creditCard(for: $0.creditCardId)?.name.lowercased().contains(query) ?? false) ||
                String(format: "%.2f", $0.amount).contains(query)
            }
        }

        // Agrupamento por dia (normalizado meia-noite)
        let grouped = Dictionary(grouping: list) { tx -> Date in
            cal.startOfDay(for: tx.date)
        }

        return grouped.keys.sorted(by: >).map { date in
            let dayTxs = grouped[date]!.sorted(by: { $0.date > $1.date })
            let dayNet = dayTxs.reduce(0.0) { $0 + store.effectiveSignedTransactionAmount(for: $1) }
            return DayGroup(date: date, transactions: dayTxs, netAmount: dayNet)
        }
    }

    // MARK: - Seleção em Massa & Confirmações de Pagamento

    private var visiblePendingTransactions: [FinancialTransaction] {
        filteredGroupedDays.flatMap(\.transactions).filter {
            !$0.isPaid && !$0.isCreditCardExpense && store.transactionProjectionStatus(for: $0) != .shadowed
        }
    }

    private var selectedPendingTransactions: [FinancialTransaction] {
        visiblePendingTransactions.filter { selectedTransactionIds.contains($0.id) }
    }

    private var selectedPendingTotalAmount: Double {
        selectedPendingTransactions.reduce(0.0) { $0 + store.effectiveTransactionAmount(for: $1) }
    }

    private var bulkPaymentConfirmLabel: String {
        let items = selectedPendingTransactions
        let hasExpenses = items.contains { $0.type == .expense }
        let hasIncomes = items.contains { $0.type == .income }
        if hasExpenses && !hasIncomes {
            return "Confirmar Pagamento (\(items.count))"
        } else if hasIncomes && !hasExpenses {
            return "Confirmar Recebimento (\(items.count))"
        }
        return "Confirmar Liquidação (\(items.count))"
    }

    private var bulkPaymentAlertTitle: String {
        let items = selectedPendingTransactions
        let hasExpenses = items.contains { $0.type == .expense }
        let hasIncomes = items.contains { $0.type == .income }
        if hasExpenses && !hasIncomes {
            return "Confirmar Pagamento em Massa?"
        } else if hasIncomes && !hasExpenses {
            return "Confirmar Recebimento em Massa?"
        }
        return "Confirmar Liquidação em Massa?"
    }

    private var bulkPaymentAlertMessage: String {
        let items = selectedPendingTransactions
        let total = AppFormatters.currency(selectedPendingTotalAmount)
        let hasFuture = items.contains { store.isDateInFuture($0.date) }
        var msg = "\(items.count) transação(ões) pendente(s) selecionada(s) • Total: \(total)."
        if hasFuture {
            msg += "\n\nTransações agendadas para o futuro serão movidas para a data de hoje (\(AppFormatters.shortDate(Date()))."
        }
        msg += "\n\nTransações já pagas/recebidas são ignoradas automaticamente. Deseja confirmar?"
        return msg
    }

    private func paymentAlertTitle(for tx: FinancialTransaction) -> String {
        if tx.isPaid {
            return tx.type == .expense ? "Desfazer Pagamento?" : "Desfazer Recebimento?"
        }
        return tx.type == .expense ? "Confirmar Pagamento?" : "Confirmar Recebimento?"
    }

    private func paymentAlertMessage(for tx: FinancialTransaction) -> String {
        let effectiveAmount = store.effectiveTransactionAmount(for: tx)
        let base = "\"\(tx.name)\" • \(AppFormatters.currency(effectiveAmount)) • \(AppFormatters.shortDate(tx.date))"
        if tx.isPaid {
            return "\(base)\n\nA transação voltará a ficar como \(tx.type == .expense ? "não paga" : "não recebida")."
        }
        if store.isDateInFuture(tx.date) {
            return "\(base)\n\nEsta transação está agendada para o futuro. Ao confirmar, ela será marcada como \(tx.type == .expense ? "paga" : "recebida") e movida para a data de hoje (\(AppFormatters.shortDate(Date())))."
        }
        return "\(base)\n\nDeseja marcar como \(tx.type == .expense ? "paga" : "recebida")?"
    }

    private func enterBulkSelection(with tx: FinancialTransaction) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            isBulkSelectionMode = true
            if !tx.isPaid && !tx.isCreditCardExpense && store.transactionProjectionStatus(for: tx) != .shadowed {
                selectedTransactionIds.insert(tx.id)
            }
        }
    }

    private func toggleBulkSelection(for tx: FinancialTransaction) {
        // Ignora transações já pagas, de cartão (liquidadas pela fatura) ou suprimidas para pagamento em massa
        guard !tx.isPaid && !tx.isCreditCardExpense && store.transactionProjectionStatus(for: tx) != .shadowed else {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if selectedTransactionIds.contains(tx.id) {
            selectedTransactionIds.remove(tx.id)
        } else {
            selectedTransactionIds.insert(tx.id)
        }
    }

    private var bulkSelectionHeaderBar: some View {
        HStack(spacing: 10) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                let pendingIds = Set(visiblePendingTransactions.map(\.id))
                if !pendingIds.isEmpty && pendingIds.isSubset(of: selectedTransactionIds) {
                    selectedTransactionIds.subtract(pendingIds)
                } else {
                    selectedTransactionIds.formUnion(pendingIds)
                }
            } label: {
                let allSelected = !visiblePendingTransactions.isEmpty && Set(visiblePendingTransactions.map(\.id)).isSubset(of: selectedTransactionIds)
                Label(allSelected ? "Desmarcar" : "Selecionar Pendentes", systemImage: allSelected ? "checkmark.circle.fill" : "checklist")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(hex: "#0284C7"))
            }
            .buttonStyle(.plain)
            .disabled(visiblePendingTransactions.isEmpty)

            Spacer()

            Text("\(selectedPendingTransactions.count) selecionada(s)")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Color.secondary)

            Spacer()

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    isBulkSelectionMode = false
                    selectedTransactionIds.removeAll()
                }
            } label: {
                Text("Cancelar")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(hex: "#EF4444"))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(hex: "#0284C7").opacity(0.35), lineWidth: 1))
        )
        .padding(.horizontal, 20)
    }

    private var bulkSelectionBottomBar: some View {
        let count = selectedPendingTransactions.count
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(count) pendente(s)")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color.primary)
                Text(AppFormatters.currency(selectedPendingTotalAmount))
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color(hex: "#10B981"))
            }

            Spacer()

            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                showBulkPaymentConfirmation = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                    Text(count > 0 ? "Pagar / Receber (\(count))" : "Selecione pendentes")
                }
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Capsule().fill(count > 0 ? Color(hex: "#10B981") : Color.secondary.opacity(0.4)))
            }
            .buttonStyle(.plain)
            .disabled(count == 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 20)
                .fill(.ultraThinMaterial)
                .shadow(color: Color.black.opacity(0.35), radius: 14, y: 6)
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.white.opacity(0.18), lineWidth: 0.9))
        )
        .padding(.horizontal, 20)
        .padding(.bottom, 74)
    }
}

public struct TransactionRow: View {
    public let transaction: FinancialTransaction
    @ObservedObject public var store: FinancialDataStore
    public var intraMonthAnalysis: IntraMonthCashFlowAnalysis? = nil
    public var isBulkSelectionMode: Bool = false
    public var isSelected: Bool = false
    public var onTap: () -> Void
    public var onTogglePaid: (() -> Void)? = nil
    public var onLongPress: (() -> Void)? = nil
    public var onRequestDelete: (() -> Void)? = nil
    public var isPendingDeletionConfirmation: Bool = false

    @State private var swipeOffset: CGFloat = 0
    @State private var isDeleteRevealed: Bool = false
    @State private var isDraggingHorizontally: Bool = false
    @State private var suppressPayButtonUntil: Date = .distantPast

    public var body: some View {
        let cat = store.category(for: transaction.categoryId)
        let acc = store.account(for: transaction.accountId)
        let card = store.creditCard(for: transaction.creditCardId)
        let projStatus = store.transactionProjectionStatus(for: transaction)
        let isFullPayoffTx = store.isPlannedAmortizationFullPayoff(transaction)
        let effectiveAmount = store.effectiveTransactionAmount(for: transaction)
        let isShadowed = projStatus == .shadowed
        let correctionBreakdown = store.installmentCorrectionBreakdown(for: transaction)
        let isEligibleForBulk = !transaction.isPaid && !isShadowed && !transaction.isCreditCardExpense
        let isCutoffTx = intraMonthAnalysis?.cutoffTransactionIds.contains(transaction.id) == true
        let isDeepeningTx = intraMonthAnalysis?.deepeningDeficitTransactionIds.contains(transaction.id) == true
        let isRecoveryTx = intraMonthAnalysis?.recoveryTransactionIds.contains(transaction.id) == true
        let isInDeficitZone = intraMonthAnalysis?.deficitZoneTransactionIds.contains(transaction.id) == true
        let runningBalance = intraMonthAnalysis?.runningBalanceByTransactionId[transaction.id]

        ZStack(alignment: .trailing) {
            LiquidGlassCard(cornerRadius: 16, padding: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    if isCutoffTx {
                        HStack(spacing: 4) {
                            Image(systemName: "scissors")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("LINHA DE CORTE — Saldo fica negativo aqui")
                                .font(.system(size: 9.5, weight: .bold))
                            Spacer()
                        }
                        .foregroundStyle(Color(hex: "#EF4444"))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color(hex: "#EF4444").opacity(0.14)))
                    } else if isDeepeningTx {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("CAIXA NEGATIVO — Agrava o déficit")
                                .font(.system(size: 9.5, weight: .bold))
                            Spacer()
                        }
                        .foregroundStyle(Color(hex: "#EF4444"))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color(hex: "#EF4444").opacity(0.12)))
                    } else if isRecoveryTx {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.right.circle.fill")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("CAIXA NORMALIZADO")
                                .font(.system(size: 9.5, weight: .bold))
                            Spacer()
                        }
                        .foregroundStyle(Color(hex: "#10B981"))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color(hex: "#10B981").opacity(0.14)))
                    }

                    HStack(alignment: .center, spacing: 12) {
                        if isBulkSelectionMode {
                            Image(systemName: isEligibleForBulk
                                  ? (isSelected ? "checkmark.circle.fill" : "circle")
                                  : (transaction.isPaid ? "checkmark.circle.fill" : "minus.circle"))
                                .font(.system(size: 21, weight: .semibold))
                                .foregroundStyle(isEligibleForBulk
                                                 ? (isSelected ? Color(hex: "#10B981") : Color.secondary.opacity(0.7))
                                                 : Color.secondary.opacity(0.3))
                        }

                        ZStack {
                            Circle()
                                .fill((isFullPayoffTx ? Color(hex: "#10B981") : Color(hex: cat?.colorHex ?? "#3B82F6")).opacity(0.18))
                                .frame(width: 40, height: 40)
                            Image(systemName: isFullPayoffTx ? "checkmark.seal.fill" : (cat?.iconSymbol ?? "tag.fill"))
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(isFullPayoffTx ? Color(hex: "#10B981") : Color(hex: cat?.colorHex ?? "#3B82F6"))
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text(transaction.name)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(isShadowed ? Color.secondary : (isFullPayoffTx ? Color(hex: "#10B981") : Color.primary))
                                .strikethrough(isShadowed, color: .secondary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)

                            if let acc {
                                Text(acc.name)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Color.secondary)
                                    .lineLimit(1)
                            } else if let card, transaction.isCreditCardExpense {
                                Text("💳 \(card.name)")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Color(hex: card.colorHex))
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        VStack(alignment: .trailing, spacing: 4) {
                            Text(AppFormatters.currency(effectiveAmount))
                                .font(.system(size: 14, weight: .bold, design: .monospaced))
                                .lineLimit(1)
                                .foregroundStyle(
                                    isShadowed
                                        ? Color(hex: "#10B981")
                                        : (isFullPayoffTx ? Color(hex: "#10B981") : (transaction.type == .income ? Color(hex: "#10B981") : Color.primary))
                                )

                            if isShadowed {
                                Text(AppFormatters.currency(transaction.amount))
                                    .font(.system(size: 10, design: .monospaced))
                                    .strikethrough(true, color: .secondary)
                                    .foregroundStyle(Color.secondary)
                                    .lineLimit(1)
                            } else if transaction.isCreditCardExpense {
                                let invStatus: CreditCardInvoiceStatus = {
                                    if let cardId = transaction.creditCardId, let ymKey = transaction.creditCardInvoiceYearMonthKey {
                                        let comps = CreditCardEngine.yearMonthComponents(fromKey: ymKey)
                                        return store.invoiceSummary(for: cardId, year: comps.year, month: comps.month)?.status ?? .open
                                    }
                                    return .open
                                }()
                                Text("Na Fatura (\(invStatus.rawValue))")
                                    .font(.system(size: 10, weight: .bold))
                                    .lineLimit(1)
                                    .foregroundStyle(Color(hex: invStatus.colorHex))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Capsule().fill(Color(hex: invStatus.colorHex).opacity(0.16)))
                            } else if !isBulkSelectionMode, let onTogglePaid {
                                Button {
                                    guard !isDraggingHorizontally, Date() > suppressPayButtonUntil else { return }
                                    onTogglePaid()
                                } label: {
                                    let isPaid = transaction.isPaid
                                    let isInvoicePayment = transaction.isCreditCardInvoicePayment
                                    let labelText = isPaid
                                        ? (transaction.type == .expense ? "Pago" : "Recebido")
                                        : (isInvoicePayment ? "Pagar Fatura" : (transaction.type == .expense ? "Pagar" : "Receber"))
                                    let iconName = isPaid
                                        ? "checkmark.circle.fill"
                                        : (transaction.type == .expense ? "creditcard.fill" : "arrow.down.circle.fill")
                                    let accentHex = isPaid
                                        ? "#10B981"
                                        : (isInvoicePayment ? "#6366F1" : (transaction.type == .expense ? "#0284C7" : "#10B981"))

                                    HStack(spacing: 4) {
                                        Image(systemName: iconName)
                                            .font(.system(size: 10, weight: .bold))
                                        Text(labelText)
                                            .font(.system(size: 11, weight: .bold))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(isPaid ? Color(hex: "#10B981") : .white)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(
                                        Capsule()
                                            .fill(isPaid ? Color(hex: "#10B981").opacity(0.16) : Color(hex: accentHex))
                                    )
                                }
                                .buttonStyle(.plain)
                            }

                            if let rb = runningBalance {
                                Text("Saldo: \(AppFormatters.currency(rb))")
                                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                    .lineLimit(1)
                                    .foregroundStyle(rb < -0.005 ? Color(hex: "#EF4444") : Color.secondary)
                            }
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }

                    // Faixa de Badges em largura total com quebra automática (sem esmagar texto)
                    let hasBadges = (transaction.isCreditCardExpense && transaction.creditCardInvoiceYearMonthKey != nil)
                        || transaction.isCreditCardInvoicePayment
                        || transaction.installmentBadge != nil
                        || isFullPayoffTx
                        || projStatus == .pendingAmortization
                        || isShadowed
                        || transaction.needsReview == true
                        || !transaction.isPaid

                    if hasBadges {
                        BadgeFlowLayout(horizontalSpacing: 6, verticalSpacing: 5) {
                            if transaction.isCreditCardExpense, let ymKey = transaction.creditCardInvoiceYearMonthKey {
                                let comps = CreditCardEngine.yearMonthComponents(fromKey: ymKey)
                                Text("Fatura \(CreditCardEngine.shortInvoiceLabel(year: comps.year, month: comps.month, calendar: store.calendar))")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(Capsule().fill(Color(hex: "#6366F1").opacity(0.16)))
                                    .foregroundStyle(Color(hex: "#6366F1"))
                            } else if transaction.isCreditCardInvoicePayment {
                                Text("Pagamento de Fatura")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(Capsule().fill(Color(hex: "#6366F1").opacity(0.16)))
                                    .foregroundStyle(Color(hex: "#6366F1"))
                            }

                            if let badge = transaction.installmentBadge {
                                Text(badge)
                                    .font(.system(size: 9.5, weight: .bold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                                    .foregroundStyle(Color.secondary)
                            }

                            if isFullPayoffTx {
                                Text("Liquidação Planejada (Quitação Total)")
                                    .font(.system(size: 9.5, weight: .heavy))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(Capsule().fill(Color(hex: "#10B981").opacity(0.22)))
                                    .foregroundStyle(Color(hex: "#10B981"))
                            } else if projStatus == .pendingAmortization {
                                Text("Amortização Planejada")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(Capsule().fill(Color(hex: "#8B5CF6").opacity(0.18)))
                                    .foregroundStyle(Color(hex: "#8B5CF6"))
                            } else if isShadowed {
                                Text("Suprimida pelo Plano (R$ 0,00)")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(Capsule().fill(Color(hex: "#10B981").opacity(0.16)))
                                    .foregroundStyle(Color(hex: "#10B981"))
                            } else if transaction.needsReview == true {
                                Text("Revisar")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(Capsule().fill(Color(hex: "#6366F1").opacity(0.20)))
                                    .foregroundStyle(Color(hex: "#6366F1"))
                            } else if !transaction.isPaid {
                                Text("Pendente")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(Capsule().fill(Color(hex: "#F59E0B").opacity(0.18)))
                                    .foregroundStyle(Color(hex: "#F59E0B"))
                            }
                        }
                    }

                    if let breakdown = correctionBreakdown {
                        if let confirmed = breakdown.confirmedRealCorrectionAmount, transaction.isPaid {
                            Text("Base: \(AppFormatters.currency(breakdown.baseRegisteredAmount)) • Juros/Correção Efetivada: +\(AppFormatters.currency(confirmed))")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color(hex: "#10B981"))
                                .lineLimit(2)
                        } else {
                            Text("Base: \(AppFormatters.currency(breakdown.baseRegisteredAmount)) • Projeção (+\(breakdown.futureMonthStep)m): +\(AppFormatters.currency(breakdown.projectedCorrectionAmount))")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color(hex: "#F59E0B"))
                                .lineLimit(2)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(
                        isBulkSelectionMode && isSelected
                            ? Color(hex: "#10B981").opacity(0.85)
                            : (isInDeficitZone ? Color(hex: "#EF4444").opacity(0.55) : (isFullPayoffTx ? Color(hex: "#10B981").opacity(0.55) : Color.clear)),
                        lineWidth: (isBulkSelectionMode && isSelected) || isInDeficitZone ? 1.6 : 1.3
                    )
            )
            .offset(x: swipeOffset)
            .contentShape(Rectangle())
            .onTapGesture {
                guard !isDraggingHorizontally else { return }
                if isDeleteRevealed {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        swipeOffset = 0
                        isDeleteRevealed = false
                    }
                    return
                }
                onTap()
            }
            .onLongPressGesture(minimumDuration: 0.45) {
                guard !isDeleteRevealed, !isDraggingHorizontally else { return }
                onLongPress?()
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 18, coordinateSpace: .local)
                    .onChanged { value in
                        guard !isBulkSelectionMode, onRequestDelete != nil else { return }
                        let dx = value.translation.width
                        let dy = value.translation.height
                        guard isDraggingHorizontally || abs(dx) > abs(dy) * 1.3 else { return }
                        isDraggingHorizontally = true
                        suppressPayButtonUntil = Date().addingTimeInterval(0.35)
                        let base: CGFloat = isDeleteRevealed ? -88 : 0
                        swipeOffset = max(-220, min(0, base + dx))
                    }
                    .onEnded { value in
                        guard !isBulkSelectionMode, onRequestDelete != nil else { return }
                        let wasDraggingHorizontally = isDraggingHorizontally
                        isDraggingHorizontally = false
                        if wasDraggingHorizontally {
                            suppressPayButtonUntil = Date().addingTimeInterval(0.35)
                        }
                        guard wasDraggingHorizontally || swipeOffset < 0 else { return }
                        if swipeOffset <= -165 {
                            onRequestDelete?()
                        } else if swipeOffset <= -42 {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                swipeOffset = -88
                                isDeleteRevealed = true
                            }
                        } else {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                swipeOffset = 0
                                isDeleteRevealed = false
                            }
                        }
                    }
            )

            // Botão de Exclusão acima da área original do card na faixa direita para receber o toque sem conflito
            if !isBulkSelectionMode && onRequestDelete != nil && swipeOffset < -4 {
                Button {
                    onRequestDelete?()
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "trash.fill")
                            .font(.system(size: 16, weight: .bold))
                        Text("Excluir")
                            .font(.system(size: 11, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .frame(width: 80)
                    .frame(maxHeight: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color(hex: "#EF4444"))
                    )
                }
                .buttonStyle(.plain)
                .zIndex(2)
                .transition(.opacity)
            }
        }
        .onChange(of: isPendingDeletionConfirmation) { wasConfirming, isNowConfirming in
            if wasConfirming && !isNowConfirming {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                    swipeOffset = 0
                    isDeleteRevealed = false
                }
            }
        }
        .opacity(isBulkSelectionMode && !isEligibleForBulk ? 0.55 : 1.0)
    }
}

/// Layout em fluxo horizontal com quebra de linha automática para badges sem achatamento.
private struct BadgeFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            usedWidth = max(usedWidth, currentX + size.width)
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }

        return CGSize(
            width: maxWidth.isFinite ? maxWidth : usedWidth,
            height: currentY + rowHeight
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                proposal: ProposedViewSize(size)
            )
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Modal para Confirmar Valor Real Final de Parcela com Correção Projetada (Caixa TP)

public struct ConfirmInstallmentPaymentModalSheet: View {
    @ObservedObject var store: FinancialDataStore
    public let transaction: FinancialTransaction
    @Environment(\.dismiss) var dismiss

    @State private var finalPaidAmountText: String = ""

    public init(store: FinancialDataStore, transaction: FinancialTransaction) {
        self.store = store
        self.transaction = transaction
        _finalPaidAmountText = State(initialValue: AppFormatters.currency(transaction.amount))
    }

    private var breakdown: InstallmentCorrectionBreakdown? {
        store.installmentCorrectionBreakdown(for: transaction)
    }

    private var baseAmount: Double {
        breakdown?.baseRegisteredAmount ?? transaction.baseInstallmentRegisteredAmount ?? transaction.amount
    }

    private var projectedCorrection: Double {
        breakdown?.projectedCorrectionAmount ?? transaction.projectedInstallmentCorrectionAmount ?? max(0.0, transaction.amount - baseAmount)
    }

    private var parsedFinalAmount: Double {
        AppFormatters.parseAmount(finalPaidAmountText) ?? transaction.amount
    }

    private var effectiveCorrectionOnOccasion: Double {
        max(0.0, parsedFinalAmount - baseAmount)
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("Composição da Parcela") {
                    HStack {
                        Text("Parcela Base Cadastrada")
                        Spacer()
                        Text(AppFormatters.currency(baseAmount))
                            .font(.system(.body, design: .monospaced))
                            .bold()
                    }

                    HStack {
                        Text("Correção/Juros Projetado")
                        Spacer()
                        Text("+\(AppFormatters.currency(projectedCorrection))")
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(Color(hex: "#F59E0B"))
                    }

                    HStack {
                        Text("Total Projetado no Fechamento")
                        Spacer()
                        Text(AppFormatters.currency(baseAmount + projectedCorrection))
                            .font(.system(.body, design: .monospaced))
                            .bold()
                    }
                }

                Section("Confirmação do Pagamento Efetivo") {
                    HStack {
                        Text("Valor Real Final Pago")
                        Spacer()
                        BRLCurrencyTextField("R$ 0,00", text: $finalPaidAmountText)
                    }

                    HStack {
                        Text("Juros / Correção Efetivada na Ocasião")
                        Spacer()
                        Text("+\(AppFormatters.currency(effectiveCorrectionOnOccasion))")
                            .font(.system(.body, design: .monospaced))
                            .bold()
                            .foregroundStyle(Color(hex: "#10B981"))
                    }

                    HStack(spacing: 8) {
                        Button("Usar Projetado") {
                            finalPaidAmountText = AppFormatters.currency(baseAmount + projectedCorrection)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("Usar Base") {
                            finalPaidAmountText = AppFormatters.currency(baseAmount)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                Section {
                    Label(
                        "Este ajuste de correção/juros impacta apenas o fechamento mensal do fluxo de caixa e não altera o saldo devedor de quitação do financiamento.",
                        systemImage: "shield.checkered"
                    )
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
                }
            }
            .navigationTitle("Confirmar Pagamento")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Confirmar e Pagar") {
                        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                        store.confirmContractInstallmentPayment(
                            transactionId: transaction.id,
                            realPaidAmount: parsedFinalAmount
                        )
                        dismiss()
                    }
                    .bold()
                    .disabled(parsedFinalAmount <= 0)
                }
            }
        }
    }
}

// MARK: - PreferenceKey para detecção de Scroll Down
private struct ScrollOffsetPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
