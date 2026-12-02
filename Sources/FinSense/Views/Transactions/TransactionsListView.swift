// Sources/FinSense/Views/Transactions/TransactionsListView.swift
import SwiftUI

public enum TransactionFilterTab: String, CaseIterable, Identifiable {
    case all = "Todos"
    case expenses = "Despesas"
    case incomes = "Receitas"
    case pending = "Pendentes"

    public var id: String { rawValue }
}

public enum TransactionsViewMode: String, CaseIterable, Identifiable {
    case competence = "Competência"
    case cash = "Caixa / Conferência"

    public var id: String { rawValue }
}

public enum ExtratoSortOrder: String, CaseIterable, Identifiable {
    case dateDescending = "date_desc"
    case dateAscending = "date_asc"
    case amountDescending = "amount_desc"
    case amountAscending = "amount_asc"
    case nameAscending = "name_asc"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .dateDescending: return "Data (Mais recentes)"
        case .dateAscending: return "Data (Mais antigas)"
        case .amountDescending: return "Maior valor"
        case .amountAscending: return "Menor valor"
        case .nameAscending: return "Nome (A–Z)"
        }
    }

    public var shortTitle: String {
        switch self {
        case .dateDescending: return "Mais recentes"
        case .dateAscending: return "Mais antigas"
        case .amountDescending: return "Maior valor"
        case .amountAscending: return "Menor valor"
        case .nameAscending: return "Nome (A–Z)"
        }
    }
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

    private struct CreditCardInvoiceCacheKey: Hashable {
        let cardId: UUID
        let yearMonthKey: Int
    }

    private struct CreditCardShortcutContext: Identifiable {
        let id = UUID()
        let cardId: UUID
        let yearMonthKey: Int
    }

    @State private var selectedFilter: TransactionFilterTab = .all
    @State private var viewMode: TransactionsViewMode = .competence
    @State private var creditCardShortcutContext: CreditCardShortcutContext? = nil
    @AppStorage("extrato_sort_order") private var sortOrderRaw: String = ExtratoSortOrder.dateDescending.rawValue
    @State private var selectedCategoryFilter: UUID? = nil
    @State private var selectedAccountFilter: UUID? = nil
    @State private var selectedCreditCardFilter: UUID? = nil
    @State private var onlyNeedsReviewFilter: Bool = false
    @State private var isFilterSheetPresented: Bool = false
    @State private var searchText: String = ""
    @State private var isSearchVisible: Bool = false
    @FocusState private var isSearchFieldFocused: Bool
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
        let groupedDays = filteredGroupedDays
        let intraAnalysis = store.buildIntraMonthCashFlowAnalysis(for: store.selectedMonth)
        let invoiceStatusMap = precomputedInvoiceStatusMap(for: groupedDays)
        let pendingVisible = pendingTransactions(in: groupedDays)

        return NavigationStack {
            ZStack {
                LiquidColors.background(for: .dark)
                    .ignoresSafeArea()

                VStack(spacing: 8) {
                    // Cabeçalho fixo enxuto: Título, Ações e Navegação de Mês
                    LiquidNavigationBar(
                        syncService: syncService,
                        title: "Extrato",
                        subtitle: nil,
                        trailingIcon: "plus"
                    ) {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        isAddSheetPresented = true
                    }

                    PeriodNavigatorBar(
                        title: AppFormatters.monthYear(store.selectedMonth),
                        isCurrentPeriod: store.isInMonth(Date(), monthReference: store.selectedMonth),
                        showJumpToToday: false,
                        onPrevious: { store.changeMonth(by: -1) },
                        onNext: { store.changeMonth(by: 1) },
                        onSelectPeriod: { isMonthPickerPresented = true }
                    )

                    // Barra de Seleção em Massa (ativada ao segurar uma transação)
                    if isBulkSelectionMode {
                        bulkSelectionHeaderBar(visiblePending: pendingVisible)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    // Campo de Busca (ativado pelo botão de busca e fixado enquanto ativo)
                    if isSearchVisible || !searchText.isEmpty {
                        searchBarView
                            .transition(.opacity)
                    }

                    // Lista Nativa Única (resumo, alerta, filtros e transações rolam juntos sem solavancos)
                    List {
                        Section {
                            filterSummaryCards
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))

                            if intraAnalysis.alertLevel != .none && !store.isMonthPriorToCurrent(store.selectedMonth) {
                                intraMonthAlertBanner(intraAnalysis)
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                                    .listRowInsets(EdgeInsets(top: 2, leading: 20, bottom: 4, trailing: 20))
                            }

                            VStack(spacing: 10) {
                                Picker("Tipo de lançamento", selection: $selectedFilter) {
                                    ForEach(TransactionFilterTab.allCases) { tab in
                                        Text(tab.rawValue).tag(tab)
                                    }
                                }
                                .pickerStyle(.segmented)

                                Picker("Modo de visualização", selection: $viewMode) {
                                    ForEach(TransactionsViewMode.allCases) { mode in
                                        Text(mode.rawValue).tag(mode)
                                    }
                                }
                                .pickerStyle(.segmented)

                                sortAndFiltersBar

                                if !store.activeCreditCards.isEmpty {
                                    invoiceStatusStrip
                                }
                            }
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 8, trailing: 20))
                        }

                        if groupedDays.isEmpty {
                            VStack(spacing: 12) {
                                Image(systemName: "tray.fill")
                                    .font(.system(size: 40))
                                    .foregroundStyle(Color.secondary.opacity(0.4))
                                Text("Nenhuma transação encontrada")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(Color.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 48)
                            .padding(.bottom, 72)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                        } else {
                            ForEach(groupedDays, id: \.date) { group in
                                Section {
                                    ForEach(group.transactions) { tx in
                                        let cachedInvStatus: CreditCardInvoiceStatus? = {
                                            guard tx.isCreditCardExpense,
                                                  let cardId = tx.creditCardId,
                                                  let ymKey = tx.creditCardInvoiceYearMonthKey else { return nil }
                                            return invoiceStatusMap[CreditCardInvoiceCacheKey(cardId: cardId, yearMonthKey: ymKey)]
                                        }()

                                        TransactionRow(
                                            transaction: tx,
                                            store: store,
                                            intraMonthAnalysis: intraAnalysis,
                                            precomputedInvoiceStatus: cachedInvStatus,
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
                                            onTapCardBadge: { cardId, ymKey in
                                                creditCardShortcutContext = CreditCardShortcutContext(cardId: cardId, yearMonthKey: ymKey)
                                            }
                                        )
                                        .listRowBackground(Color.clear)
                                        .listRowSeparator(.hidden)
                                        .listRowInsets(EdgeInsets(top: 5, leading: 20, bottom: 5, trailing: 20))
                                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                            if !isBulkSelectionMode {
                                                Button {
                                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                                    transactionPendingDeletion = tx
                                                } label: {
                                                    Label("Excluir", systemImage: "trash.fill")
                                                }
                                                .tint(Color(hex: "#EF4444"))
                                            }
                                        }
                                    }
                                } header: {
                                    HStack {
                                        Text(AppFormatters.dayGroupHeader(group.date))
                                            .font(.system(size: 12, weight: .bold))
                                            .foregroundStyle(Color.secondary)

                                        Spacer()

                                        Text(AppFormatters.currency(group.netAmount))
                                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                                            .foregroundStyle(group.netAmount >= 0 ? Color(hex: "#10B981") : Color.secondary)
                                    }
                                    .padding(.horizontal, 4)
                                    .padding(.top, 4)
                                }
                            }

                            if isBulkSelectionMode {
                                Color.clear
                                    .frame(height: 72)
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .scrollDismissesKeyboard(.interactively)
                    .environment(\.defaultMinListRowHeight, 1)
                }

                // Barra Flutuante de Confirmação em Massa
                if isBulkSelectionMode {
                    VStack {
                        Spacer()
                        bulkSelectionBottomBar(visiblePending: pendingVisible)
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
            .sheet(item: $creditCardShortcutContext) { ctx in
                NavigationStack {
                    CreditCardsManagerView(
                        store: store,
                        syncService: syncService,
                        initialCardId: ctx.cardId,
                        initialInvoiceKey: ctx.yearMonthKey
                    )
                }
            }
            .sheet(isPresented: $isFilterSheetPresented) {
                ExtratoFiltersSheet(
                    store: store,
                    selectedCategoryId: $selectedCategoryFilter,
                    selectedAccountId: $selectedAccountFilter,
                    selectedCreditCardId: $selectedCreditCardFilter,
                    onlyNeedsReview: $onlyNeedsReviewFilter
                )
            }
            .onDisappear {
                // Filtros não devem ser salvos ao sair do Extrato
                if !isFilterSheetPresented && !isAddSheetPresented && !isMonthPickerPresented && editingTransaction == nil && confirmingInstallmentPaymentTx == nil && payingInvoiceContext == nil {
                    selectedCategoryFilter = nil
                    selectedAccountFilter = nil
                    selectedCreditCardFilter = nil
                    onlyNeedsReviewFilter = false
                }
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

    // MARK: - Barra de Busca
    private var searchBarView: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14))
                .foregroundStyle(Color.secondary)

            TextField("Buscar por nome, conta ou valor...", text: $searchText)
                .font(.system(size: 14))
                .focused($isSearchFieldFocused)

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
                    isSearchFieldFocused = false
                    withAnimation(.easeOut(duration: 0.18)) {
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

    // MARK: - Card Unificado de Resumo do Filtro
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

        return LiquidGlassCard(cornerRadius: 16, padding: 12) {
            HStack(spacing: 12) {
                summaryMetricColumn(title: leftTitle, amount: leftAmount, colorHex: leftColor, icon: leftIcon)

                Rectangle()
                    .fill(Color.white.opacity(0.12))
                    .frame(width: 1, height: 32)

                summaryMetricColumn(title: rightTitle, amount: rightAmount, colorHex: rightColor, icon: rightIcon)
            }
        }
    }

    private func summaryMetricColumn(title: String, amount: Double, colorHex: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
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

    private func intraMonthAlertBanner(_ analysis: IntraMonthCashFlowAnalysis) -> some View {
        let isConfirmed = analysis.alertLevel == .confirmedDeficit
        let bannerColorHex = isConfirmed ? "#EF4444" : "#F59E0B"
        return HStack(spacing: 10) {
            Image(systemName: isConfirmed ? "exclamationmark.triangle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Color(hex: bannerColorHex))
            VStack(alignment: .leading, spacing: 2) {
                Text(
                    isConfirmed
                        ? (analysis.isTemporaryTrough ? "Vale de caixa intramês" : "Falta de caixa confirmada")
                        : "Possibilidade de caixa negativo"
                )
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color(hex: bannerColorHex))
                Text(analysis.alertSummaryText ?? "Faltará saldo no período")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            IntraMonthSparklineView(analysis: analysis, height: 22)
                .frame(width: 85)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(hex: bannerColorHex).opacity(0.10))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(hex: bannerColorHex).opacity(0.32), lineWidth: 0.9))
        )
    }

    private var sortOrder: ExtratoSortOrder {
        ExtratoSortOrder(rawValue: sortOrderRaw) ?? .dateDescending
    }

    private var activeFiltersCount: Int {
        var count = 0
        if selectedCategoryFilter != nil { count += 1 }
        if selectedAccountFilter != nil { count += 1 }
        if selectedCreditCardFilter != nil { count += 1 }
        if onlyNeedsReviewFilter { count += 1 }
        return count
    }

    private var sortAndFiltersBar: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(ExtratoSortOrder.allCases) { order in
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        sortOrderRaw = order.rawValue
                    } label: {
                        HStack {
                            Text(order.title)
                            if sortOrder == order {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 11, weight: .bold))
                    Text("Ordenar: \(sortOrder.shortTitle)")
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                }
                .foregroundStyle(Color.primary)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .overlay(Capsule().stroke(Color.white.opacity(0.2), lineWidth: 0.8))
                )
            }
            .buttonStyle(.borderless)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                isFilterSheetPresented = true
            } label: {
                let count = activeFiltersCount
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal.decrease.circle\(count > 0 ? ".fill" : "")")
                        .font(.system(size: 12, weight: .bold))
                    Text(count > 0 ? "Filtros (\(count))" : "Filtros")
                        .font(.system(size: 12, weight: .bold))
                        .lineLimit(1)
                }
                .foregroundStyle(count > 0 ? .white : Color.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background {
                    if count > 0 {
                        Capsule().fill(Color(hex: "#0284C7"))
                    } else {
                        Capsule()
                            .fill(.ultraThinMaterial)
                            .overlay(Capsule().stroke(Color.white.opacity(0.2), lineWidth: 0.8))
                    }
                }
            }
            .buttonStyle(.borderless)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                if isSearchVisible || !searchText.isEmpty {
                    isSearchFieldFocused = false
                    searchText = ""
                    withAnimation(.easeOut(duration: 0.18)) {
                        isSearchVisible = false
                    }
                } else {
                    withAnimation(.easeOut(duration: 0.18)) {
                        isSearchVisible = true
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        isSearchFieldFocused = true
                    }
                }
            } label: {
                let searchActive = isSearchVisible || !searchText.isEmpty
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(searchActive ? .white : Color.primary)
                    .frame(width: 34, height: 34)
                    .background {
                        if searchActive {
                            Circle().fill(Color(hex: "#0284C7"))
                        } else {
                            Circle()
                                .fill(.ultraThinMaterial)
                                .overlay(Circle().stroke(Color.white.opacity(0.2), lineWidth: 0.8))
                        }
                    }
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Buscar transações")
        }
    }

    private func precomputedInvoiceStatusMap(for groupedDays: [DayGroup]) -> [CreditCardInvoiceCacheKey: CreditCardInvoiceStatus] {
        var result: [CreditCardInvoiceCacheKey: CreditCardInvoiceStatus] = [:]
        let invoices = store.creditCardInvoices
        let referenceNow = store.effectiveCurrentDate
        let calendar = store.calendar

        for group in groupedDays {
            for tx in group.transactions where tx.isCreditCardExpense {
                guard let cardId = tx.creditCardId,
                      let ymKey = tx.creditCardInvoiceYearMonthKey else { continue }
                let cacheKey = CreditCardInvoiceCacheKey(cardId: cardId, yearMonthKey: ymKey)
                if result[cacheKey] != nil { continue }
                guard let card = store.creditCard(for: cardId) else { continue }
                let isPaid = invoices.first { $0.creditCardId == cardId && $0.yearMonthKey == ymKey }?.isPaid ?? false
                let comps = CreditCardEngine.yearMonthComponents(fromKey: ymKey)
                result[cacheKey] = CreditCardEngine.invoiceStatus(
                    isPaid: isPaid,
                    invoiceYear: comps.year,
                    invoiceMonth: comps.month,
                    card: card,
                    referenceNow: referenceNow,
                    calendar: calendar
                )
            }
        }
        return result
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

        if viewMode == .cash {
            list = list.filter { !$0.isCreditCardExpense }
        }

        // Filtros avançados do modal (não persistentes)
        if let catId = selectedCategoryFilter {
            list = list.filter { $0.categoryId == catId }
        }
        if let accId = selectedAccountFilter {
            list = list.filter { $0.accountId == accId }
        }
        if let cardId = selectedCreditCardFilter {
            list = list.filter { $0.creditCardId == cardId }
        }
        if onlyNeedsReviewFilter {
            list = list.filter { $0.needsReview == true }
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

        let sortedDates: [Date] = {
            switch sortOrder {
            case .dateAscending:
                return grouped.keys.sorted(by: <)
            default:
                return grouped.keys.sorted(by: >)
            }
        }()

        return sortedDates.map { date in
            let dayItems = grouped[date] ?? []
            let sortedItems: [FinancialTransaction] = {
                switch sortOrder {
                case .dateDescending:
                    return dayItems.sorted { $0.date > $1.date }
                case .dateAscending:
                    return dayItems.sorted { $0.date < $1.date }
                case .amountDescending:
                    return dayItems.sorted { store.effectiveTransactionAmount(for: $0) > store.effectiveTransactionAmount(for: $1) }
                case .amountAscending:
                    return dayItems.sorted { store.effectiveTransactionAmount(for: $0) < store.effectiveTransactionAmount(for: $1) }
                case .nameAscending:
                    return dayItems.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                }
            }()
            let dayNet = sortedItems.reduce(0.0) { $0 + store.effectiveSignedTransactionAmount(for: $1) }
            return DayGroup(date: date, transactions: sortedItems, netAmount: dayNet)
        }
    }

    // MARK: - Seleção em Massa & Confirmações de Pagamento

    private func pendingTransactions(in groupedDays: [DayGroup]) -> [FinancialTransaction] {
        groupedDays.flatMap(\.transactions).filter {
            !$0.isPaid && !$0.isCreditCardExpense && store.transactionProjectionStatus(for: $0) != .shadowed
        }
    }

    private var visiblePendingTransactions: [FinancialTransaction] {
        pendingTransactions(in: filteredGroupedDays)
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

    private func bulkSelectionHeaderBar(visiblePending: [FinancialTransaction]) -> some View {
        let selectedInView = visiblePending.filter { selectedTransactionIds.contains($0.id) }
        return HStack(spacing: 10) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                let pendingIds = Set(visiblePending.map(\.id))
                if !pendingIds.isEmpty && pendingIds.isSubset(of: selectedTransactionIds) {
                    selectedTransactionIds.subtract(pendingIds)
                } else {
                    selectedTransactionIds.formUnion(pendingIds)
                }
            } label: {
                let allSelected = !visiblePending.isEmpty && Set(visiblePending.map(\.id)).isSubset(of: selectedTransactionIds)
                Label(allSelected ? "Desmarcar" : "Selecionar Pendentes", systemImage: allSelected ? "checkmark.circle.fill" : "checklist")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(hex: "#0284C7"))
            }
            .buttonStyle(.plain)
            .disabled(visiblePending.isEmpty)

            Spacer()

            Text("\(selectedInView.count) selecionada(s)")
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

    private func bulkSelectionBottomBar(visiblePending: [FinancialTransaction]) -> some View {
        let selectedInView = visiblePending.filter { selectedTransactionIds.contains($0.id) }
        let count = selectedInView.count
        let total = selectedInView.reduce(0.0) { $0 + store.effectiveTransactionAmount(for: $1) }
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(count) pendente(s)")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color.primary)
                Text(AppFormatters.currency(total))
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

    private struct InvoiceStripChipItem: Identifiable {
        let id: String
        let card: CreditCard
        let yearMonthKey: Int
        let summary: CreditCardInvoiceSummary
        let isDueInSelectedMonth: Bool
        let dueDayText: String
    }

    private var invoiceStripChips: [InvoiceStripChipItem] {
        let cal = store.calendar
        let selComps = cal.dateComponents([.year, .month], from: store.selectedMonth)
        guard let selYear = selComps.year, let selMonth = selComps.month else { return [] }
        let selYM = selYear * 100 + selMonth
        let monthTxs = store.transactions(for: store.selectedMonth)

        let dateFmt = DateFormatter()
        dateFmt.locale = Locale(identifier: "pt_BR")
        dateFmt.dateFormat = "dd/MM"

        var items: [InvoiceStripChipItem] = []
        var seen = Set<String>()

        for card in store.activeCreditCards {
            if let dueSum = store.invoiceSummary(for: card.id, year: selYear, month: selMonth),
               dueSum.totalAmount > 0.001 || dueSum.status == .paid {
                let key = "\(card.id.uuidString)|\(selYM)"
                if seen.insert(key).inserted {
                    items.append(InvoiceStripChipItem(
                        id: key,
                        card: card,
                        yearMonthKey: selYM,
                        summary: dueSum,
                        isDueInSelectedMonth: true,
                        dueDayText: dateFmt.string(from: dueSum.dueDate)
                    ))
                }
            }

            let formingKeys = Set(monthTxs.compactMap { tx -> Int? in
                guard tx.isCreditCardExpense, tx.creditCardId == card.id else { return nil }
                return tx.creditCardInvoiceYearMonthKey
            }).sorted()

            for ym in formingKeys where ym != selYM {
                let key = "\(card.id.uuidString)|\(ym)"
                guard seen.insert(key).inserted else { continue }
                let comps = CreditCardEngine.yearMonthComponents(fromKey: ym)
                if let formSum = store.invoiceSummary(for: card.id, year: comps.year, month: comps.month),
                   formSum.totalAmount > 0.001 || formSum.status == .paid {
                    items.append(InvoiceStripChipItem(
                        id: key,
                        card: card,
                        yearMonthKey: ym,
                        summary: formSum,
                        isDueInSelectedMonth: false,
                        dueDayText: dateFmt.string(from: formSum.dueDate)
                    ))
                }
            }
        }
        return items.sorted { a, b in
            if a.isDueInSelectedMonth != b.isDueInSelectedMonth { return a.isDueInSelectedMonth }
            if a.yearMonthKey != b.yearMonthKey { return a.yearMonthKey < b.yearMonthKey }
            return a.card.name < b.card.name
        }
    }

    @ViewBuilder
    private var invoiceStatusStrip: some View {
        let chips = invoiceStripChips
        if !chips.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(chips) { item in
                        let status = item.summary.status
                        let statusLabel: String = {
                            switch status {
                            case .paid: return "Paga"
                            case .closed: return "Fechada"
                            case .open: return "Aberta"
                            }
                        }()
                        let statusColor: Color = {
                            switch status {
                            case .paid: return Color(hex: "#10B981")
                            case .closed: return Color(hex: "#F59E0B")
                            case .open: return Color(hex: "#94A3B8")
                            }
                        }()
                        let iconName = status == .paid ? "checkmark.circle.fill" : (status == .closed ? "exclamationmark.circle.fill" : "creditcard.fill")

                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            creditCardShortcutContext = CreditCardShortcutContext(cardId: item.card.id, yearMonthKey: item.yearMonthKey)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: iconName)
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(statusColor)
                                Text("\(item.card.name) (Venc. \(item.dueDayText))")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color.primary)
                                Text("· \(statusLabel) · \(AppFormatters.currency(item.summary.totalAmount))")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(statusColor)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                Capsule()
                                    .fill(statusColor.opacity(0.10))
                                    .overlay(Capsule().stroke(statusColor.opacity(0.26), lineWidth: 0.8))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }
}

public struct TransactionRow: View {
    public let transaction: FinancialTransaction
    public let store: FinancialDataStore
    public var intraMonthAnalysis: IntraMonthCashFlowAnalysis? = nil
    public var precomputedInvoiceStatus: CreditCardInvoiceStatus? = nil
    public var isBulkSelectionMode: Bool = false
    public var isSelected: Bool = false
    public var onTap: () -> Void
    public var onTogglePaid: (() -> Void)? = nil
    public var onLongPress: (() -> Void)? = nil
    public var onTapCardBadge: ((UUID, Int) -> Void)? = nil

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
                                let invoiceComps: (year: Int, month: Int)? = {
                                    if let ymKey = transaction.creditCardInvoiceYearMonthKey {
                                        return CreditCardEngine.yearMonthComponents(fromKey: ymKey)
                                    }
                                    if let cardId = transaction.creditCardId, let card {
                                        let alloc = CreditCardEngine.allocateInvoice(forPurchaseDate: transaction.date, card: card, calendar: store.calendar)
                                        return (alloc.year, alloc.month)
                                    }
                                    return nil
                                }()
                                let invStatus: CreditCardInvoiceStatus = {
                                    if let precomputedInvoiceStatus {
                                        return precomputedInvoiceStatus
                                    }
                                    if let cardId = transaction.creditCardId, let comps = invoiceComps {
                                        return store.invoiceSummary(for: cardId, year: comps.year, month: comps.month)?.status ?? .open
                                    }
                                    return .open
                                }()
                                let shortLabel = invoiceComps.map { CreditCardEngine.shortInvoiceLabel(year: $0.year, month: $0.month, calendar: store.calendar) } ?? ""
                                let badgeText: String = {
                                    switch invStatus {
                                    case .open:
                                        return shortLabel.isEmpty ? "Fatura · Aberta" : "Fatura \(shortLabel) · Aberta"
                                    case .closed:
                                        return shortLabel.isEmpty ? "Fatura · Fechada" : "Fatura \(shortLabel) · Fechada"
                                    case .paid:
                                        return shortLabel.isEmpty ? "Fatura · Paga ✓" : "Fatura \(shortLabel) · Paga ✓"
                                    }
                                }()
                                let badgeColor: Color = {
                                    switch invStatus {
                                    case .open: return Color(hex: "#94A3B8")
                                    case .closed: return Color(hex: "#F59E0B")
                                    case .paid: return Color(hex: "#10B981")
                                    }
                                }()

                                Button {
                                    if let cid = transaction.creditCardId, let comps = invoiceComps {
                                        onTapCardBadge?(cid, comps.year * 100 + comps.month)
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: invStatus == .paid ? "checkmark.circle.fill" : (invStatus == .closed ? "exclamationmark.circle" : "creditcard"))
                                            .font(.system(size: 9.5, weight: .semibold))
                                        Text(badgeText)
                                            .font(.system(size: 10, weight: .semibold))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(badgeColor)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(
                                        Capsule()
                                            .fill(badgeColor.opacity(invStatus == .open ? 0.10 : 0.12))
                                            .overlay(Capsule().stroke(badgeColor.opacity(invStatus == .open ? 0.20 : 0.28), lineWidth: 0.7))
                                    )
                                }
                                .buttonStyle(.plain)
                            } else if !isBulkSelectionMode, let onTogglePaid {
                                Button {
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
            .contentShape(Rectangle())
            .onTapGesture {
                onTap()
            }
            .onLongPressGesture(minimumDuration: 0.45) {
                onLongPress?()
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

// MARK: - Modal de Filtros Diversos do Extrato (não persistente)

public struct ExtratoFiltersSheet: View {
    @ObservedObject var store: FinancialDataStore
    @Binding var selectedCategoryId: UUID?
    @Binding var selectedAccountId: UUID?
    @Binding var selectedCreditCardId: UUID?
    @Binding var onlyNeedsReview: Bool
    @Environment(\.dismiss) private var dismiss

    public var body: some View {
        NavigationStack {
            Form {
                Section("Categoria") {
                    Picker("Categoria", selection: $selectedCategoryId) {
                        Text("Todas as categorias").tag(UUID?.none)
                        ForEach(store.categories.sorted { $0.name < $1.name }) { cat in
                            Text(cat.name).tag(UUID?.some(cat.id))
                        }
                    }
                }

                Section("Conta Bancária") {
                    Picker("Conta", selection: $selectedAccountId) {
                        Text("Todas as contas").tag(UUID?.none)
                        ForEach(store.activeAccounts.sorted { $0.name < $1.name }) { acc in
                            Text(acc.name).tag(UUID?.some(acc.id))
                        }
                    }
                }

                if !store.creditCards.isEmpty {
                    Section("Cartão de Crédito") {
                        Picker("Cartão", selection: $selectedCreditCardId) {
                            Text("Todos os cartões").tag(UUID?.none)
                            ForEach(store.creditCards.sorted { $0.name < $1.name }) { card in
                                Text(card.name).tag(UUID?.some(card.id))
                            }
                        }
                    }
                }

                Section("Revisão") {
                    Toggle("Apenas transações para revisar", isOn: $onlyNeedsReview)
                }

                Section {
                    Button(role: .destructive) {
                        selectedCategoryId = nil
                        selectedAccountId = nil
                        selectedCreditCardId = nil
                        onlyNeedsReview = false
                    } label: {
                        HStack {
                            Spacer()
                            Text("Limpar Filtros")
                            Spacer()
                        }
                    }
                }
            }
            .navigationTitle("Filtros do Extrato")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Aplicar") {
                        dismiss()
                    }
                    .bold()
                }
            }
        }
        .presentationDetents([.medium, .large])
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
