// Sources/FinSense/Views/Dashboard/DashboardView.swift
import SwiftUI
import Charts

public struct DashboardView: View {
    @ObservedObject var store: FinancialDataStore
    @ObservedObject var syncService: CloudSyncService
    @ObservedObject var authService: AuthService
    @Binding var selectedTab: AppTab

    @State private var isAddTransactionSheetPresented: Bool = false
    @State private var isAddAccountSheetPresented: Bool = false
    @State private var isAddCardSheetPresented: Bool = false
    @State private var isMonthPickerPresented: Bool = false
    @State private var isProvisionsSheetPresented: Bool = false

    public init(
        store: FinancialDataStore,
        syncService: CloudSyncService,
        authService: AuthService,
        selectedTab: Binding<AppTab>
    ) {
        self.store = store
        self.syncService = syncService
        self.authService = authService
        self._selectedTab = selectedTab
    }

    private var isAnnual: Bool {
        store.dashboardPeriodMode == .annual
    }

    private var yearString: String {
        AppFormatters.yearString(store.selectedMonth)
    }

    private var isPastPeriod: Bool {
        if isAnnual {
            let selectedYear = store.calendar.component(.year, from: store.selectedMonth)
            let currentYear = store.calendar.component(.year, from: store.effectiveCurrentDate)
            return selectedYear < currentYear
        } else {
            return store.isMonthPriorToCurrent(store.selectedMonth)
        }
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                LiquidColors.background(for: .dark)
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 20) {
                        // Header com Mês Selecionado, Navegação e Status de Sync
                        headerSection

                        // Seletor de Período (Mensal vs Anual)
                        periodModeSelector

                        // Os 4 Cards de Ciclo de Vida do Orçamento (KPIs)
                        kpiCardsGrid

                        // Previsões & Tetos do Mês (quando em modo mensal)
                        if !isAnnual {
                            provisionsAndQuotasSection
                        }

                        // Gráfico de Fluxo de Caixa (Mensal ou Anual)
                        cashFlowChartCard

                        // Gráfico de Pizza: Despesas por Categoria
                        categoryExpensesPieChartCard

                        // Seção Completa de Passivos & Compromissos Futuros
                        if store.isActiveProfileMain {
                            liabilitiesSection
                        }

                        // Comprometimento de Renda vs. Receitas (Donut Chart + Lista)
                        IncomeCommitmentDonutCard(
                            store: store,
                            referenceDate: store.selectedMonth,
                            isAnnual: isAnnual
                        )
                        .padding(.horizontal, 20)

                        // Carrossel Horizontal de Contas Bancárias
                        AccountsCarouselView(store: store) {
                            isAddAccountSheetPresented = true
                        }

                        // Carrossel Horizontal de Cartões de Crédito
                        if store.isActiveProfileMain {
                            creditCardsCarouselSection
                        }

                        // Saúde Financeira
                        FinancialHealthCard(store: store, selectedMonth: store.selectedMonth)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 24)
                    }
                    .padding(.top, 10)
                }
                .refreshable {
                    await syncService.performManualSync()
                }
            }
            .sheet(isPresented: $isAddTransactionSheetPresented) {
                TransactionDetailSheet(store: store, syncService: syncService)
            }
            .sheet(isPresented: $isAddAccountSheetPresented) {
                AccountEditorSheet(store: store)
            }
            .sheet(isPresented: $isAddCardSheetPresented) {
                CreditCardEditorSheet(store: store)
            }
            .sheet(isPresented: $isMonthPickerPresented) {
                MonthPickerSheet(selectedMonth: $store.selectedMonth)
            }
            .sheet(isPresented: $isProvisionsSheetPresented) {
                NavigationStack {
                    ProvisionsView(store: store)
                }
            }
        }
    }

    // MARK: - Header
    private var headerSection: some View {
        VStack(spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                Text("FinSense")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.primary)

                Spacer()

                // Atalho global de Cenário (Real Base vs Com Planejamento)
                if store.hasAnyAmortizationPlan {
                    Menu {
                        ForEach(BudgetProjectionScenario.allCases) { scenario in
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                store.budgetProjectionScenario = scenario
                            } label: {
                                HStack {
                                    Label(scenario.rawValue, systemImage: scenario.iconSymbol)
                                    if store.budgetProjectionScenario == scenario {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: store.budgetProjectionScenario.iconSymbol)
                                .font(.system(size: 11, weight: .bold))
                            Text(store.budgetProjectionScenario == .withPlanning ? "Com Plano" : "Real (Base)")
                                .font(.system(size: 10.5, weight: .bold))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .foregroundStyle(store.budgetProjectionScenario == .withPlanning ? Color(hex: "#8B5CF6") : Color.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            Capsule()
                                .fill(store.budgetProjectionScenario == .withPlanning ? Color(hex: "#8B5CF6").opacity(0.16) : Color.primary.opacity(0.06))
                        )
                        .overlay(
                            Capsule()
                                .stroke(store.budgetProjectionScenario == .withPlanning ? Color(hex: "#8B5CF6").opacity(0.35) : Color.white.opacity(0.2), lineWidth: 0.8)
                        )
                    }
                }

                // Indicador de Sync (clique inicia sincronização manual se habilitada)
                if authService.isAuthenticated {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        syncService.performSync()
                    } label: {
                        HStack(spacing: 6) {
                            if syncService.isSyncing {
                                ProgressView()
                                    .progressViewStyle(CircularProgressViewStyle())
                                    .scaleEffect(0.7)
                            } else {
                                ZStack(alignment: .topTrailing) {
                                    Image(systemName: syncService.syncStatus.iconSymbol)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(syncStatusColor)

                                    if syncService.hasRemoteUpdates {
                                        Circle()
                                            .fill(Color(hex: "#F59E0B"))
                                            .frame(width: 6, height: 6)
                                            .offset(x: 2, y: -2)
                                    }
                                }
                            }

                            if syncService.pendingMutationsCount > 0 {
                                Text("\(syncService.pendingMutationsCount)")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(Color.primary)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(.ultraThinMaterial))
                        .overlay(Capsule().stroke(Color.white.opacity(0.25), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                }

                // Botão Nova Transação
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    isAddTransactionSheetPresented = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(9)
                        .background(Circle().fill(Color(hex: "#0284C7")))
                        .shadow(color: Color(hex: "#0284C7").opacity(0.4), radius: 6, x: 0, y: 3)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)

            if store.selectableProfiles.count > 1, let active = store.activeProfile {
                HStack {
                    Menu {
                        ForEach(store.selectableProfiles) { profile in
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                store.switchActiveProfile(to: profile.id)
                            } label: {
                                HStack {
                                    Label(profile.name, systemImage: profile.icon)
                                    if profile.id == active.id {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: active.icon)
                                .font(.system(size: 12, weight: .bold))
                            Text("Workspace: \(active.name)")
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                        }
                        .foregroundStyle(Color(hex: active.accentColorHex))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color(hex: active.accentColorHex).opacity(0.16)))
                        .overlay(Capsule().stroke(Color(hex: active.accentColorHex).opacity(0.35), lineWidth: 0.8))
                    }

                    Spacer()
                }
                .padding(.horizontal, 20)
            }

            // Barra dedicada de troca de Mês / Ano (largura total para nunca achatar)
            PeriodNavigatorBar(
                title: isAnnual ? "Ano \(yearString)" : AppFormatters.monthYear(store.selectedMonth),
                isCurrentPeriod: isAnnual
                    ? store.calendar.component(.year, from: store.selectedMonth) == store.calendar.component(.year, from: Date())
                    : store.isInMonth(Date(), monthReference: store.selectedMonth),
                onPrevious: {
                    if isAnnual {
                        store.changeYear(by: -1)
                    } else {
                        store.changeMonth(by: -1)
                    }
                },
                onNext: {
                    if isAnnual {
                        store.changeYear(by: 1)
                    } else {
                        store.changeMonth(by: 1)
                    }
                },
                onSelectPeriod: {
                    isMonthPickerPresented = true
                },
                onJumpToToday: {
                    store.selectedMonth = Date()
                }
            )
        }
    }

    // MARK: - Period Mode Selector
    private var periodModeSelector: some View {
        Picker("Período", selection: $store.dashboardPeriodMode) {
            Text("Mensal").tag(DashboardPeriodMode.monthly)
            Text("Anual").tag(DashboardPeriodMode.annual)
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 20)
        .onChange(of: store.dashboardPeriodMode) { _, newMode in
            if newMode == .annual {
                store.ensureRecurringTransactionsMaterialized(upTo: store.endOfYear(for: store.selectedMonth))
            } else {
                store.ensureRecurringTransactionsMaterialized(upTo: store.endOfMonth(for: store.selectedMonth))
            }
        }
    }

    // MARK: - 6 Unified Financial KPI Cards (Mobile Edition)
    private var kpiCardsGrid: some View {
        let summary = store.buildUnifiedFinancialKPISummary(
            referenceDate: store.selectedMonth,
            isAnnual: isAnnual
        )

        // Card 1 — Receitas Previstas
        let incomeTitle = isAnnual ? "Receitas do Ano" : (summary.isPast ? "Receitas Realizadas" : "Receitas Previstas")
        let incomeSubtitle = "\(AppFormatters.currency(summary.receivedIncome)) rec. • \(AppFormatters.currency(summary.pendingIncome)) pend."
        let incomeFootnote = summary.extraordinaryIncome > 0
            ? "Hab: \(AppFormatters.currency(summary.habitualIncome)) • Ext: \(AppFormatters.currency(summary.extraordinaryIncome))"
            : "Receitas habituais da rotina"

        // Card 2 — Despesas Lançadas
        let expenseTitle = isAnnual ? "Despesas do Ano" : (summary.isPast ? "Despesas Realizadas" : "Despesas Lançadas")
        let paidStr = "\(AppFormatters.currency(summary.paidExpense)) pagas"
        let pendingStr = "\(AppFormatters.currency(summary.pendingExpense)) pendentes"
        let expenseCustomSubtitle = Text("\(paidStr) • ").foregroundColor(.secondary) + Text(pendingStr).foregroundColor(Color(hex: "#EF4444"))
        let expenseFootnote = "Fixas: \(AppFormatters.currency(summary.fixedExpenses)) • Var: \(AppFormatters.currency(summary.variableExpenses))"

        // Card 3 — Orçamentos e Cotas Restantes
        let budgetsTitle = "Orçamentos e Cotas"
        let budgetsSubtitle = "Tetos: \(AppFormatters.currency(summary.categoryCeilingsRemaining)) • Cotas: \(AppFormatters.currency(summary.specificQuotasRemaining))"
        let budgetsFootnote = summary.hasBudgetOverrun ? "Alerta de orçamento ultrapassado" : "Reserva planejada restante"
        let budgetsFootnoteColor = summary.hasBudgetOverrun ? Color(hex: "#EF4444") : Color.secondary
        let budgetsTint = summary.hasBudgetOverrun ? Color(hex: "#EF4444") : Color(hex: "#8B5CF6")

        // Card 4 — Total de Gastos Planejados
        let plannedTitle = "Total Planejado"
        let plannedSubtitle = "\(AppFormatters.currency(summary.recordedExpense)) desp. + \(AppFormatters.currency(summary.remainingBudgetsAndQuotas)) orç."
        let plannedFootnote = "Teto máximo planejado"

        // Card 5 — Sobra Após Planejamento
        let surplusTitle = "Sobra Planejada"
        let surplusSubtitle = summary.surplusAfterPlanning >= 0 ? "Superávit após despesas e tetos" : "Déficit após despesas e tetos"
        let surplusFootnote = summary.surplusAfterPlanning >= 0 ? "Planejamento sustentável" : "Ajuste de gastos recomendado"
        let surplusColor = summary.surplusAfterPlanning >= 0 ? Color(hex: "#10B981") : Color(hex: "#EF4444")

        // Card 6 — Saldo Previsto na Conta (com alerta em 2 níveis + sparkline)
        let intraAnalysis: IntraMonthCashFlowAnalysis? = (!isAnnual && !summary.isPast)
            ? store.buildIntraMonthCashFlowAnalysis(for: store.selectedMonth)
            : nil
        let cardAlertLevel: IntraMonthAlertLevel = summary.isPast ? .none : (intraAnalysis?.alertLevel ?? .none)

        let projectedBalanceValue = summary.isPast
            ? summary.projectedAccountBalance
            : summary.balanceIfAllBudgetsConsumed

        let projectedBalanceTint: Color = {
            if cardAlertLevel == .confirmedDeficit || projectedBalanceValue < 0 { return Color(hex: "#EF4444") }
            if cardAlertLevel == .possibleRisk { return Color(hex: "#F59E0B") }
            return Color(hex: "#10B981")
        }()

        let accountCustomSubtitle: Text = {
            if summary.isPast {
                return Text("Saldo final histórico conciliado").foregroundColor(.secondary)
            }
            if cardAlertLevel == .confirmedDeficit, let alertMsg = intraAnalysis?.alertSummaryText {
                return Text("⚠️ \(alertMsg)").fontWeight(.semibold).foregroundColor(Color(hex: "#EF4444"))
            }
            if cardAlertLevel == .possibleRisk, let alertMsg = intraAnalysis?.alertSummaryText {
                return Text("⚠️ \(alertMsg)").fontWeight(.semibold).foregroundColor(Color(hex: "#D97706"))
            }
            let prefix = "Se não usar o orçamento: "
            let valueStr = AppFormatters.currency(summary.projectedAccountBalance)
            let amountColor = summary.projectedAccountBalance >= 0 ? Color(hex: "#10B981") : Color(hex: "#EF4444")
            return Text(prefix).foregroundColor(.secondary) + Text(valueStr).foregroundColor(amountColor)
        }()

        let accountFootnote: String = {
            if summary.isPast {
                return "Resultado final registrado"
            }
            switch cardAlertLevel {
            case .confirmedDeficit:
                return intraAnalysis?.isTemporaryTrough == true
                    ? "Vale intramês detectado"
                    : "Falta de caixa confirmada"
            case .possibleRisk:
                return "Possível déficit por previsões"
            case .none:
                if projectedBalanceValue < 0 {
                    return "Alerta: Risco de caixa negativo"
                }
                return "Saldo projetado em conta"
            }
        }()

        let accountFootnoteColor: Color = {
            if summary.isPast { return .secondary }
            switch cardAlertLevel {
            case .confirmedDeficit: return Color(hex: "#EF4444")
            case .possibleRisk: return Color(hex: "#D97706")
            case .none: return projectedBalanceValue >= 0 ? Color(hex: "#10B981") : Color(hex: "#EF4444")
            }
        }()

        let accountIcon: String = {
            switch cardAlertLevel {
            case .confirmedDeficit: return "exclamationmark.triangle.fill"
            case .possibleRisk: return "exclamationmark.circle.fill"
            case .none: return summary.isPast ? "checkmark.seal.fill" : "building.columns.fill"
            }
        }()

        let rowCardHeight: CGFloat = (intraAnalysis != nil) ? 160 : 132

        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            // 1. Receitas Previstas
            LiquidKPICard(
                title: incomeTitle,
                value: AppFormatters.currency(summary.projectedIncome),
                subtitle: incomeSubtitle,
                icon: "arrow.down.left.circle.fill",
                tint: Color(hex: "#10B981"),
                footnote: incomeFootnote,
                footnoteColor: .secondary
            )

            // 2. Despesas Lançadas (com pendentes em vermelho)
            LiquidKPICard(
                title: expenseTitle,
                value: AppFormatters.currency(summary.recordedExpense),
                customSubtitle: expenseCustomSubtitle,
                icon: "arrow.up.right.circle.fill",
                tint: Color(hex: "#EF4444"),
                footnote: expenseFootnote,
                footnoteColor: .secondary
            )

            // 3. Orçamentos e Cotas Restantes
            LiquidKPICard(
                title: budgetsTitle,
                value: AppFormatters.currency(summary.remainingBudgetsAndQuotas),
                subtitle: budgetsSubtitle,
                icon: "archivebox.circle.fill",
                tint: budgetsTint,
                footnote: budgetsFootnote,
                footnoteColor: budgetsFootnoteColor
            )

            // 4. Total de Gastos Planejados
            LiquidKPICard(
                title: plannedTitle,
                value: AppFormatters.currency(summary.totalPlannedExpenses),
                subtitle: plannedSubtitle,
                icon: "doc.text.below.ecg.fill",
                tint: Color(hex: "#3B82F6"),
                footnote: plannedFootnote,
                footnoteColor: .secondary
            )

            // 5. Sobra Após Planejamento
            LiquidKPICard(
                title: surplusTitle,
                value: AppFormatters.currency(summary.surplusAfterPlanning),
                subtitle: surplusSubtitle,
                icon: summary.surplusAfterPlanning >= 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                tint: surplusColor,
                footnote: surplusFootnote,
                footnoteColor: surplusColor,
                cardHeight: rowCardHeight
            )

            // 6. Saldo Previsto na Conta
            LiquidKPICard(
                title: summary.projectedAccountBalanceTitle,
                value: AppFormatters.currency(projectedBalanceValue),
                valueColor: nil,
                customSubtitle: accountCustomSubtitle,
                icon: accountIcon,
                tint: projectedBalanceTint,
                footnote: accountFootnote,
                footnoteColor: accountFootnoteColor,
                intraMonthAnalysis: intraAnalysis,
                cardHeight: rowCardHeight
            )
        }
        .padding(.horizontal, 20)
    }

    // MARK: - Previsões & Tetos do Mês
    private var provisionsAndQuotasSection: some View {
        let estimatedProvisionsTotal = store.totalEstimatedProvision(for: store.selectedMonth)
        let remainingProvisionsTotal = isPastPeriod ? 0.0 : store.totalRemainingProvision(for: store.selectedMonth)
        let monthEnvelopes = store.provisionEnvelopes(for: store.selectedMonth)
        let monthQuotas = store.allQuotaEnvelopes(for: store.selectedMonth)
        let hasAny = !monthEnvelopes.isEmpty || !monthQuotas.isEmpty

        return LiquidGlassCard(cornerRadius: 20, padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    HStack(spacing: 6) {
                        Image(systemName: "tray.full.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Color(hex: "#6366F1"))
                        Text("Previsões & Tetos do Mês")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Color.primary)
                    }

                    Spacer()

                    Button {
                        isProvisionsSheetPresented = true
                    } label: {
                        Text(hasAny ? "Gerenciar" : "Configurar")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Color(hex: "#6366F1"))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color(hex: "#6366F1").opacity(0.15)))
                    }
                    .buttonStyle(.plain)
                }

                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Total Orçado")
                            .font(.system(size: 10))
                            .foregroundStyle(Color.secondary)
                        Text(AppFormatters.currency(estimatedProvisionsTotal))
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color.primary)
                    }

                    Divider().frame(height: 24).opacity(0.4)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Provisão Restante")
                            .font(.system(size: 10))
                            .foregroundStyle(Color.secondary)
                        Text(AppFormatters.currency(remainingProvisionsTotal))
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color(hex: "#6366F1"))
                    }

                    Spacer()

                    Text("\(monthEnvelopes.count) teto(s) • \(monthQuotas.count) cota(s)")
                        .font(.system(size: 10))
                        .foregroundStyle(Color.secondary)
                }
            }
        }
        .padding(.horizontal, 20)
    }

    // MARK: - Gráfico de Fluxo de Caixa (Swift Charts)
    private var cashFlowChartCard: some View {
        let points = isAnnual
            ? store.annualCashFlowSeries(for: store.selectedMonth)
            : store.cashFlowSeries(around: store.selectedMonth, monthsBack: 2, monthsForward: 3)

        return LiquidGlassCard(cornerRadius: 22, padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(isAnnual ? "Projeção Anual (\(yearString))" : "Fluxo de Caixa Mensal")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Color.primary)
                        Text(isAnnual ? "Receitas vs despesas mês a mês" : "Comparativo entre meses adjacentes")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color.secondary)
                    }

                    Spacer()

                    HStack(spacing: 8) {
                        HStack(spacing: 3) {
                            Circle().fill(Color(hex: "#10B981")).frame(width: 6, height: 6)
                            Text("Rec").font(.system(size: 9.5)).foregroundStyle(Color.secondary)
                        }
                        HStack(spacing: 3) {
                            Circle().fill(Color(hex: "#EF4444")).frame(width: 6, height: 6)
                            Text("Desp").font(.system(size: 9.5)).foregroundStyle(Color.secondary)
                        }
                        HStack(spacing: 3) {
                            Capsule().fill(Color(hex: "#3B82F6")).frame(width: 8, height: 3)
                            Text("Saldo").font(.system(size: 9.5)).foregroundStyle(Color.secondary)
                        }
                    }
                }

                if points.isEmpty {
                    Text("Sem dados de movimentação para o período.")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.secondary)
                        .frame(maxWidth: .infinity, minHeight: 140)
                } else {
                    Chart {
                        ForEach(points) { pt in
                            // Barra de Receitas
                            BarMark(
                                x: .value("Mês", pt.label),
                                y: .value("Receitas", pt.income)
                            )
                            .foregroundStyle(Color(hex: "#10B981"))
                            .position(by: .value("Tipo", "Receitas"))
                            .cornerRadius(3)

                            // Barra de Despesas lançadas
                            BarMark(
                                x: .value("Mês", pt.label),
                                yStart: .value("Base", 0),
                                yEnd: .value("Despesas", pt.expense)
                            )
                            .foregroundStyle(Color(hex: "#EF4444"))
                            .position(by: .value("Tipo", "Despesas"))
                            .cornerRadius(!pt.isPastMonth && pt.remainingProvisions > 0 ? 0 : 3)

                            // Topo translúcido: Previsões restantes
                            if !pt.isPastMonth && pt.remainingProvisions > 0 {
                                BarMark(
                                    x: .value("Mês", pt.label),
                                    yStart: .value("Base", pt.expense),
                                    yEnd: .value("Total", pt.totalBudgetedExpense)
                                )
                                .foregroundStyle(Color(hex: "#EF4444").opacity(0.45))
                                .position(by: .value("Tipo", "Despesas"))
                                .cornerRadius(3)
                            }

                            // Linha de Saldo Acumulado
                            LineMark(
                                x: .value("Mês", pt.label),
                                y: .value("Saldo", pt.accumulatedBalance)
                            )
                            .foregroundStyle(Color(hex: "#3B82F6"))
                            .interpolationMethod(.catmullRom)
                            .lineStyle(StrokeStyle(lineWidth: 2))

                            PointMark(
                                x: .value("Mês", pt.label),
                                y: .value("Saldo", pt.accumulatedBalance)
                            )
                            .foregroundStyle(Color(hex: "#3B82F6"))
                            .symbolSize(22)
                        }
                    }
                    .frame(height: 170)
                }
            }
        }
        .padding(.horizontal, 20)
    }

    // MARK: - Gráfico de Pizza / Donut: Despesas por Categoria (Swift Charts)
    private var categoryExpensesPieChartCard: some View {
        let expenseByCategory = isAnnual
            ? store.annualCategoryBreakdown(for: store.selectedMonth, type: .expense)
            : store.categoryBreakdown(for: store.selectedMonth, type: .expense)
        let totalExpense = expenseByCategory.reduce(0.0) { $0 + $1.total }
        let periodLabel = isAnnual ? yearString : AppFormatters.monthYear(store.selectedMonth)

        return LiquidGlassCard(cornerRadius: 22, padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Image(systemName: "chart.pie.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(Color(hex: "#6366F1"))
                            Text("Despesas por Categoria")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(Color.primary)
                        }
                        Text(isAnnual ? "Distribuição anual em \(periodLabel)" : "Distribuição de gastos em \(periodLabel)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color.secondary)
                    }

                    Spacer()

                    Text(AppFormatters.currency(totalExpense))
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color(hex: "#EF4444"))
                }

                if expenseByCategory.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "chart.pie")
                            .font(.system(size: 32))
                            .foregroundStyle(Color.secondary.opacity(0.4))
                        Text(isAnnual ? "Nenhuma despesa registrada ou projetada neste ano." : "Nenhuma despesa registrada neste mês.")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                } else {
                    VStack(spacing: 16) {
                        Chart(expenseByCategory) { item in
                            SectorMark(
                                angle: .value("Total", item.total),
                                innerRadius: .ratio(0.58),
                                angularInset: 1.5
                            )
                            .cornerRadius(4)
                            .foregroundStyle(Color(hex: item.category.colorHex))
                        }
                        .frame(height: 180)

                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(expenseByCategory.prefix(6)) { item in
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(Color(hex: item.category.colorHex))
                                        .frame(width: 8, height: 8)
                                    Image(systemName: item.category.iconSymbol)
                                        .font(.system(size: 11))
                                        .foregroundStyle(Color(hex: item.category.colorHex))
                                        .frame(width: 16)
                                    Text(item.category.name)
                                        .font(.system(size: 12, weight: .medium))
                                        .lineLimit(1)
                                    Spacer()
                                    Text(String(format: "%.1f%%", item.percentage))
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(Color.secondary)
                                    Text(AppFormatters.currency(item.total))
                                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(Color.primary)
                                }
                            }
                            if expenseByCategory.count > 6 {
                                let remaining = expenseByCategory.dropFirst(6)
                                let remTotal = remaining.reduce(0.0) { $0 + $1.total }
                                let remPct = (remTotal / (totalExpense > 0 ? totalExpense : 1.0)) * 100.0
                                HStack(spacing: 8) {
                                    Circle().fill(Color.secondary).frame(width: 8, height: 8)
                                    Text("Outras categorias (\(remaining.count))")
                                        .font(.system(size: 12))
                                        .foregroundStyle(Color.secondary)
                                    Spacer()
                                    Text(String(format: "%.1f%%", remPct))
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(Color.secondary)
                                    Text(AppFormatters.currency(remTotal))
                                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(Color.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 20)
    }

    // MARK: - Passivos & Compromissos Futuros
    private var liabilitiesSection: some View {
        let debtSummary = store.buildComprehensiveDebtSummary(
            referenceDate: store.selectedMonth,
            isAnnual: isAnnual
        )

        let loansPeriodInstallment = store.periodInstallmentsTotal(
            for: .loan,
            referenceDate: store.selectedMonth,
            isAnnual: isAnnual
        )

        let financingsPeriodInstallment = store.periodInstallmentsTotal(
            for: .financing,
            referenceDate: store.selectedMonth,
            isAnnual: isAnnual
        )

        let totalPeriodInstallments = loansPeriodInstallment + financingsPeriodInstallment

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Passivos & Compromissos")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Color.primary)
                    Text("Dívidas contratuais e saldo a liquidar")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.secondary)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 1) {
                    Text("Total a Quitar (PV)")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color.secondary)
                    Text(AppFormatters.currency(debtSummary.grandTotalWithPayoffProjection))
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(Color(hex: "#EF4444"))
                    if abs(debtSummary.grandTotalNominal - debtSummary.grandTotalWithPayoffProjection) > 0.01 {
                        Text("Nominal Futuro: \(AppFormatters.currency(debtSummary.grandTotalNominal))")
                            .font(.system(size: 9))
                            .foregroundStyle(Color.secondary)
                    }
                }
            }
            .padding(.horizontal, 20)

            // Grade 2x2 dos 4 Pilares de Passivos Contratuais
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                // Card 1 — Passivo Total (Dívida Real)
                debtPillarMiniCard(
                    title: "Passivo Total",
                    subtitle: "Parcelas: \(AppFormatters.currency(totalPeriodInstallments))",
                    amount: debtSummary.grandTotalWithPayoffProjection,
                    nominal: debtSummary.grandTotalNominal,
                    icon: "shield.lefthalf.filled",
                    colorHex: "#EF4444"
                )

                // Card 2 — Dívidas (Acordos / Serasa)
                debtPillarMiniCard(
                    title: "Dívidas (Acordos)",
                    subtitle: "\(debtSummary.activeDebts.count) dívida(s) ativa(s)",
                    amount: debtSummary.unpaidDebtsTotal,
                    icon: "exclamationmark.triangle.fill",
                    colorHex: "#DC2626"
                )

                // Card 3 — Empréstimos
                debtPillarMiniCard(
                    title: "Empréstimos",
                    subtitle: "\(debtSummary.activeLoans.count) contr. • \(AppFormatters.currency(loansPeriodInstallment))",
                    amount: debtSummary.loansProjectedPayoffTotal,
                    nominal: debtSummary.loansRemainingNominalTotal,
                    icon: "banknote.fill",
                    colorHex: "#F59E0B"
                )

                // Card 4 — Financiamentos
                debtPillarMiniCard(
                    title: "Financiamentos",
                    subtitle: "\(debtSummary.activeFinancings.count) contr. • \(AppFormatters.currency(financingsPeriodInstallment))",
                    amount: debtSummary.financingsProjectedPayoffTotal,
                    nominal: debtSummary.financingsRemainingNominalTotal,
                    icon: "house.fill",
                    colorHex: "#8B5CF6"
                )
            }
            .padding(.horizontal, 20)
        }
    }

    private func debtPillarMiniCard(
        title: String,
        subtitle: String,
        amount: Double,
        nominal: Double? = nil,
        icon: String,
        colorHex: String
    ) -> some View {
        LiquidGlassCard(cornerRadius: 18, padding: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color(hex: colorHex))
                    Text(title)
                        .font(.system(size: 11, weight: .bold))
                        .lineLimit(1)
                }

                Text(AppFormatters.currency(amount))
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(Color(hex: colorHex))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                Text(subtitle)
                    .font(.system(size: 9.5))
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                if let nominal, abs(nominal - amount) > 0.01 {
                    Text("Nominal: \(AppFormatters.currency(nominal))")
                        .font(.system(size: 8.5))
                        .foregroundStyle(Color.secondary.opacity(0.8))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var syncStatusColor: Color {
        switch syncService.syncStatus {
        case .synced: return Color(hex: "#10B981")
        case .syncing: return Color(hex: "#0284C7")
        case .remoteUpdatesAvailable: return Color(hex: "#0EA5E9")
        case .outOfSync: return Color(hex: "#F59E0B")
        case .authError: return Color(hex: "#EF4444")
        case .disabled: return Color.secondary
        }
    }

    // MARK: - Carrossel de Cartões de Crédito

    private var creditCardsCarouselSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Meus Cartões")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Color.primary)

                Spacer()

                NavigationLink {
                    CreditCardsManagerView(store: store, syncService: syncService)
                } label: {
                    Text("Gerenciar")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(hex: "#6366F1"))
                }

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    isAddCardSheetPresented = true
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color(hex: "#6366F1"))
                }
            }
            .padding(.horizontal, 20)

            if store.creditCards.isEmpty {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    isAddCardSheetPresented = true
                } label: {
                    LiquidGlassCard(cornerRadius: 18, padding: 14) {
                        HStack(spacing: 12) {
                            ZStack {
                                Circle()
                                    .fill(Color(hex: "#6366F1").opacity(0.18))
                                    .frame(width: 40, height: 40)
                                Image(systemName: "creditcard.fill")
                                    .foregroundStyle(Color(hex: "#6366F1"))
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text("Adicionar Cartão de Crédito")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(Color.primary)
                                Text("Controle faturas, limites e compras parceladas sem contagem dupla")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color.secondary)
                                    .lineLimit(2)
                            }

                            Spacer()

                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Color.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 20)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(store.creditCards) { card in
                            let used = store.usedLimit(for: card.id)
                            let available = store.availableLimit(for: card.id)
                            let ratio = card.totalLimit > 0 ? min(1.0, max(0.0, used / card.totalLimit)) : 0.0
                            let currentCycle = CreditCardEngine.allocateInvoice(
                                forPurchaseDate: store.effectiveCurrentDate,
                                card: card,
                                calendar: store.calendar
                            )
                            let invoiceSummary = store.invoiceSummary(for: card.id, year: currentCycle.year, month: currentCycle.month)

                            NavigationLink {
                                CreditCardsManagerView(store: store, syncService: syncService, initialCardId: card.id)
                            } label: {
                                LiquidGlassCard(cornerRadius: 18, padding: 14) {
                                    VStack(alignment: .leading, spacing: 10) {
                                        HStack {
                                            ZStack {
                                                Circle()
                                                    .fill(Color(hex: card.colorHex).opacity(0.22))
                                                    .frame(width: 34, height: 34)
                                                Image(systemName: card.iconSymbol)
                                                    .font(.system(size: 14, weight: .semibold))
                                                    .foregroundStyle(Color(hex: card.colorHex))
                                            }

                                            Spacer()

                                            if let summary = invoiceSummary {
                                                Text(summary.status.rawValue)
                                                    .font(.system(size: 10, weight: .bold))
                                                    .padding(.horizontal, 7)
                                                    .padding(.vertical, 3)
                                                    .background(Capsule().fill(Color(hex: summary.status.colorHex).opacity(0.18)))
                                                    .foregroundStyle(Color(hex: summary.status.colorHex))
                                            }
                                        }

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(card.name)
                                                .font(.system(size: 14, weight: .bold))
                                                .foregroundStyle(Color.primary)
                                                .lineLimit(1)
                                            Text("\(card.brand.shortBadge) • Fecha \(card.closingDay) • Vence \(card.dueDay)")
                                                .font(.system(size: 10))
                                                .foregroundStyle(Color.secondary)
                                                .lineLimit(1)
                                        }

                                        VStack(alignment: .leading, spacing: 4) {
                                            HStack {
                                                Text("Fatura \(CreditCardEngine.shortInvoiceLabel(year: currentCycle.year, month: currentCycle.month, calendar: store.calendar))")
                                                    .font(.system(size: 10))
                                                    .foregroundStyle(Color.secondary)
                                                Spacer()
                                                Text(AppFormatters.currency(invoiceSummary?.totalAmount ?? 0))
                                                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                                                    .foregroundStyle(Color.primary)
                                            }

                                            GeometryReader { geo in
                                                ZStack(alignment: .leading) {
                                                    Capsule()
                                                        .fill(Color.primary.opacity(0.1))
                                                    Capsule()
                                                        .fill(Color(hex: ratio > 0.85 ? "#EF4444" : card.colorHex))
                                                        .frame(width: geo.size.width * ratio)
                                                }
                                            }
                                            .frame(height: 5)

                                            HStack {
                                                Text("Disp.")
                                                    .font(.system(size: 9))
                                                    .foregroundStyle(Color.secondary)
                                                Spacer()
                                                Text(AppFormatters.currency(available))
                                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                                    .foregroundStyle(available >= 0 ? Color(hex: "#22C55E") : Color(hex: "#EF4444"))
                                            }
                                        }
                                    }
                                    .frame(width: 192)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
        }
    }
}

// MARK: - MonthPickerSheet

public struct MonthPickerSheet: View {
    @Binding public var selectedMonth: Date
    @Environment(\.dismiss) var dismiss

    public init(selectedMonth: Binding<Date>) {
        self._selectedMonth = selectedMonth
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                DatePicker(
                    "Selecione o Mês",
                    selection: $selectedMonth,
                    displayedComponents: [.date]
                )
                .datePickerStyle(.graphical)
                .padding()

                Spacer()
            }
            .navigationTitle("Selecionar Mês")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Pronto") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
