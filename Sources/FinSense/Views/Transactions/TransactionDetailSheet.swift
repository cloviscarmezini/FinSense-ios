// Sources/FinSense/Views/Transactions/TransactionDetailSheet.swift
import SwiftUI

public struct TransactionDetailSheet: View {
    @ObservedObject var store: FinancialDataStore
    @ObservedObject var syncService: CloudSyncService
    @Environment(\.dismiss) var dismiss

    public var editingTransaction: FinancialTransaction?
    public var initialCreditCardId: UUID?

    @State private var name: String = ""
    @State private var details: String = ""
    @State private var amountString: String = ""
    @State private var date: Date = Date()
    @State private var type: TransactionType = .expense
    @State private var isPaid: Bool = true
    @State private var selectedCategoryId: UUID = UUID()
    @State private var selectedAccountId: UUID = UUID()
    @State private var paymentMethodIsCard: Bool = false
    @State private var selectedCreditCardId: UUID = UUID()
    @State private var recurrenceMode: TransactionRecurrenceMode = .single
    @State private var installmentTotal: Int = 12
    @State private var showDeleteConfirmation: Bool = false
    @State private var pendingSeriesUpdateTransaction: FinancialTransaction? = nil
    @State private var isProfileTransfer: Bool = false
    @State private var selectedTargetProfileId: UUID? = nil
    @State private var isReturnToGlobal: Bool = false
    @State private var selectedReturnGlobalAccountId: UUID? = nil

    public init(
        store: FinancialDataStore,
        syncService: CloudSyncService,
        editingTransaction: FinancialTransaction? = nil,
        initialCreditCardId: UUID? = nil
    ) {
        self.store = store
        self.syncService = syncService
        self.editingTransaction = editingTransaction
        self.initialCreditCardId = initialCreditCardId

        let initialType: TransactionType
        if let editing = editingTransaction {
            initialType = editing.type
        } else {
            initialType = .expense
        }

        let isEditingCardPurchase = editingTransaction?.isCreditCardExpense ?? false
        let initialUseCard = editingTransaction != nil ? isEditingCardPurchase : (initialCreditCardId != nil)

        let fallbackAccId = (isEditingCardPurchase ? nil : editingTransaction?.accountId)
            ?? store.activeAccounts.first?.id
            ?? store.accounts.first?.id
            ?? UUID()

        let fallbackCardId = editingTransaction?.creditCardId
            ?? initialCreditCardId
            ?? store.unarchivedCreditCards.first?.id
            ?? UUID()

        let fallbackCatId = editingTransaction?.categoryId
            ?? store.categories.first(where: { $0.type == initialType })?.id
            ?? store.categories.first?.id
            ?? UUID()

        if let editing = editingTransaction {
            _name = State(initialValue: editing.name)
            _details = State(initialValue: editing.details)
            _amountString = State(initialValue: AppFormatters.currency(editing.amount))
            _date = State(initialValue: editing.date)
            _type = State(initialValue: editing.type)
            _isPaid = State(initialValue: editing.isPaid)
            _selectedCategoryId = State(initialValue: editing.categoryId)
            _selectedAccountId = State(initialValue: fallbackAccId)
            _paymentMethodIsCard = State(initialValue: initialUseCard)
            _selectedCreditCardId = State(initialValue: fallbackCardId)
            _recurrenceMode = State(initialValue: editing.recurrenceMode)
            _installmentTotal = State(initialValue: editing.installmentTotal ?? 12)
        } else {
            _name = State(initialValue: "")
            _details = State(initialValue: "")
            _amountString = State(initialValue: "")
            _date = State(initialValue: Date())
            _type = State(initialValue: initialType)
            _isPaid = State(initialValue: true)
            _selectedCategoryId = State(initialValue: fallbackCatId)
            _selectedAccountId = State(initialValue: fallbackAccId)
            _paymentMethodIsCard = State(initialValue: initialUseCard)
            _selectedCreditCardId = State(initialValue: fallbackCardId)
            _recurrenceMode = State(initialValue: .single)
            _installmentTotal = State(initialValue: 12)
        }
    }

    private var usesCreditCard: Bool {
        type == .expense && paymentMethodIsCard && !(editingTransaction == nil ? store.unarchivedCreditCards : store.creditCards).isEmpty
    }

    private var selectedCard: CreditCard? {
        store.creditCard(for: selectedCreditCardId) ?? store.unarchivedCreditCards.first ?? store.creditCards.first
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("Dados Principais") {
                    Picker("Tipo", selection: $type) {
                        Text("Despesa").tag(TransactionType.expense)
                        Text("Receita").tag(TransactionType.income)
                    }
                    .pickerStyle(.segmented)

                    TextField("Descrição (ex: Supermercado, Aluguel)", text: $name)

                    HStack {
                        Text("Valor")
                        Spacer()
                        BRLCurrencyTextField("R$ 0,00", text: $amountString)
                    }

                    DatePicker("Data", selection: $date, displayedComponents: [.date])

                    if !usesCreditCard {
                        Toggle("Já Liquidado (Pago)", isOn: $isPaid)
                    }
                }

                Section("Classificação") {
                    if type == .expense && store.isActiveProfileMain && !(editingTransaction == nil ? store.unarchivedCreditCards : store.creditCards).isEmpty {
                        Picker("Meio de Pagamento", selection: $paymentMethodIsCard) {
                            Text("Conta Bancária").tag(false)
                            Text("Cartão de Crédito").tag(true)
                        }
                        .pickerStyle(.segmented)
                    }

                    if usesCreditCard {
                        Picker("Cartão de Crédito", selection: $selectedCreditCardId) {
                            ForEach(editingTransaction == nil ? store.unarchivedCreditCards : store.creditCards) { card in
                                HStack {
                                    Image(systemName: card.iconSymbol)
                                    Text(card.name)
                                }
                                .tag(card.id)
                            }
                        }

                        if let card = selectedCard {
                            let cycle = CreditCardEngine.allocateInvoice(forPurchaseDate: date, card: card, calendar: store.calendar)
                            let dates = CreditCardEngine.closingAndDueDates(forInvoiceYear: cycle.year, month: cycle.month, card: card, calendar: store.calendar)
                            let available = store.availableLimit(for: card.id)

                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Image(systemName: "calendar.badge.clock")
                                        .foregroundStyle(Color(hex: "#6366F1"))
                                    Text("Fatura de destino: \(CreditCardEngine.fullInvoiceLabel(year: cycle.year, month: cycle.month, calendar: store.calendar))")
                                        .font(.system(size: 12, weight: .semibold))
                                }
                                HStack {
                                    Text("Vencimento em \(AppFormatters.shortDate(dates.dueDate))")
                                    Spacer()
                                    Text("Disp: \(AppFormatters.currency(available))")
                                        .foregroundStyle(available >= (AppFormatters.parseAmount(amountString) ?? 0) ? Color(hex: "#22C55E") : Color(hex: "#F59E0B"))
                                }
                                .font(.system(size: 11))
                                .foregroundStyle(Color.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                    } else {
                        Picker("Conta Bancária", selection: $selectedAccountId) {
                            ForEach(store.activeAccounts) { acc in
                                HStack {
                                    Image(systemName: acc.iconSymbol)
                                    Text(acc.name)
                                }
                                .tag(acc.id)
                            }
                        }
                    }

                    if editingTransaction == nil && type == .expense && !usesCreditCard {
                        if store.isActiveProfileMain && !store.secondaryProfiles.isEmpty {
                            Toggle("Destinar a um Perfil", isOn: $isProfileTransfer)
                            if isProfileTransfer {
                                Picker("Perfil Destino", selection: Binding(
                                    get: { selectedTargetProfileId ?? store.secondaryProfiles.first?.id ?? UUID() },
                                    set: { selectedTargetProfileId = $0 }
                                )) {
                                    ForEach(store.secondaryProfiles) { prof in
                                        Label(prof.name, systemImage: prof.icon).tag(prof.id)
                                    }
                                }
                            }
                        } else if !store.isActiveProfileMain {
                            let mainId = store.mainProfile?.id
                            let globalAccounts = store.accounts.filter { ($0.profileId ?? mainId) == mainId }
                            if !globalAccounts.isEmpty {
                                Toggle("Devolver para Global", isOn: $isReturnToGlobal)
                                if isReturnToGlobal {
                                    Picker("Conta Global Destino", selection: Binding(
                                        get: { selectedReturnGlobalAccountId ?? globalAccounts.first?.id ?? UUID() },
                                        set: { selectedReturnGlobalAccountId = $0 }
                                    )) {
                                        ForEach(globalAccounts) { acc in
                                            Text(acc.name).tag(acc.id)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Picker("Categoria", selection: $selectedCategoryId) {
                        ForEach(store.categories.filter { $0.type == type }) { cat in
                            HStack {
                                Image(systemName: cat.iconSymbol)
                                Text(cat.name)
                            }
                            .tag(cat.id)
                        }
                    }
                }

                Section("Recorrência & Parcelamento") {
                    Picker("Modo", selection: $recurrenceMode) {
                        Text("Único").tag(TransactionRecurrenceMode.single)
                        if type == .expense {
                            Text("Parcelado").tag(TransactionRecurrenceMode.installment)
                        }
                        if recurrenceMode == .repeated || editingTransaction?.recurrenceMode == .repeated {
                            Text("Repetido").tag(TransactionRecurrenceMode.repeated)
                        }
                        Text("Recorrente Mensal").tag(TransactionRecurrenceMode.recurring)
                    }

                    if recurrenceMode == .installment && type == .expense {
                        if usesCreditCard {
                            HStack(spacing: 6) {
                                ForEach([2, 3, 6, 10, 12], id: \.self) { count in
                                    Button("\(count)x") {
                                        installmentTotal = count
                                    }
                                    .buttonStyle(.bordered)
                                    .tint(installmentTotal == count ? Color(hex: "#6366F1") : .secondary)
                                }
                            }
                        }

                        Stepper("Parcelas: \(installmentTotal)x", value: $installmentTotal, in: 2...120)

                        if usesCreditCard, let parsedTotal = AppFormatters.parseAmount(amountString), parsedTotal > 0 {
                            let parts = CreditCardEngine.splitInstallmentsExactCents(totalAmount: parsedTotal, count: installmentTotal)
                            if let firstPart = parts.first {
                                Text("\(installmentTotal)x de \(AppFormatters.currency(firstPart)) (divisão exata em centavos nas próximas faturas)")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color.secondary)
                            }
                        }
                    }
                }

                Section("Observações") {
                    TextField("Detalhes adicionais (opcional)", text: $details, axis: .vertical)
                        .lineLimit(2...4)
                }

                if editingTransaction != nil {
                    Section {
                        Button(role: .destructive) {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            showDeleteConfirmation = true
                        } label: {
                            HStack {
                                Spacer()
                                Label("Excluir Transação", systemImage: "trash.fill")
                                    .font(.system(size: 15, weight: .semibold))
                                Spacer()
                            }
                        }
                    }
                }
            }
            .navigationTitle(editingTransaction != nil ? "Editar Lançamento" : "Nova Transação")
            .navigationBarTitleDisplayMode(.inline)
            .alert(
                editingTransaction?.isPartOfSeries == true
                    ? "Como deseja remover este lançamento?"
                    : "Excluir Transação?",
                isPresented: $showDeleteConfirmation
            ) {
                if let editing = editingTransaction, editing.isPartOfSeries {
                    Button("Remover todas", role: .destructive) {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        store.deleteTransaction(editing.id, scope: .allInSeries)
                        dismiss()
                    }
                    Button("Remover somente esta", role: .destructive) {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        store.deleteTransaction(editing.id, scope: .onlyThis)
                        dismiss()
                    }
                    Button("Remover desta em diante", role: .destructive) {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        store.deleteTransaction(editing.id, scope: .thisAndPending)
                        dismiss()
                    }
                    Button("Cancelar", role: .cancel) {}
                } else {
                    Button("Excluir", role: .destructive) {
                        if let editing = editingTransaction {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            store.deleteTransaction(editing.id, scope: .onlyThis)
                        }
                        dismiss()
                    }
                    Button("Cancelar", role: .cancel) {}
                }
            } message: {
                if let editing = editingTransaction, editing.isPartOfSeries {
                    Text("O lançamento \"\(name)\" faz parte de uma série (\(editing.recurrenceMode.title.lowercased())). Escolha como deseja excluir:")
                } else {
                    Text("Deseja realmente excluir \"\(name)\"? Esta ação não pode ser desfeita.")
                }
            }
            .alert(
                "Como deseja aplicar a alteração?",
                isPresented: Binding(
                    get: { pendingSeriesUpdateTransaction != nil },
                    set: { if !$0 { pendingSeriesUpdateTransaction = nil } }
                ),
                presenting: pendingSeriesUpdateTransaction
            ) { updatedTx in
                Button("Editar todas") {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    store.updateTransaction(updatedTx, scope: .allInSeries)
                    pendingSeriesUpdateTransaction = nil
                    dismiss()
                }
                Button("Editar somente esta") {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    store.updateTransaction(updatedTx, scope: .onlyThis)
                    pendingSeriesUpdateTransaction = nil
                    dismiss()
                }
                Button("Editar desta em diante") {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    store.updateTransaction(updatedTx, scope: .thisAndFuture)
                    pendingSeriesUpdateTransaction = nil
                    dismiss()
                }
                Button("Cancelar", role: .cancel) {
                    pendingSeriesUpdateTransaction = nil
                }
            } message: { updatedTx in
                Text("Este lançamento faz parte de uma série (\(updatedTx.recurrenceMode.title.lowercased())). Escolha onde aplicar o novo valor de \(AppFormatters.currency(updatedTx.amount)) e as demais alterações:")
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Salvar") {
                        saveTransaction()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || (AppFormatters.parseAmount(amountString) ?? 0.0) <= 0.0)
                }
            }
            .onAppear {
                if !store.activeAccounts.contains(where: { $0.id == selectedAccountId }), let firstAcc = store.activeAccounts.first {
                    selectedAccountId = firstAcc.id
                }
                if selectedTargetProfileId == nil {
                    selectedTargetProfileId = store.secondaryProfiles.first?.id
                }
                if selectedReturnGlobalAccountId == nil {
                    let mainId = store.mainProfile?.id
                    selectedReturnGlobalAccountId = store.accounts.first(where: { ($0.profileId ?? mainId) == mainId })?.id
                }
                let pool = editingTransaction == nil ? store.unarchivedCreditCards : store.creditCards
                if !pool.contains(where: { $0.id == selectedCreditCardId }), let firstCard = pool.first {
                    selectedCreditCardId = firstCard.id
                }
                if !store.categories.contains(where: { $0.id == selectedCategoryId }), let firstCat = store.categories.first(where: { $0.type == type }) ?? store.categories.first {
                    selectedCategoryId = firstCat.id
                }
            }
            .onChange(of: type) { _, newType in
                if newType == .income {
                    paymentMethodIsCard = false
                }
                if store.categories.first(where: { $0.id == selectedCategoryId })?.type != newType,
                   let firstCat = store.categories.first(where: { $0.type == newType }) {
                    selectedCategoryId = firstCat.id
                }
            }
        }
    }

    private func saveTransaction() {
        guard let amount = AppFormatters.parseAmount(amountString), amount > 0 else { return }

        UIImpactFeedbackGenerator(style: .medium).impactOccurred()

        let effectiveAccountId: UUID = store.activeAccounts.contains(where: { $0.id == selectedAccountId })
            ? selectedAccountId
            : (store.activeAccounts.first?.id ?? selectedAccountId)

        let effectiveCardId: UUID? = usesCreditCard
            ? ((editingTransaction == nil ? store.unarchivedCreditCards : store.creditCards).contains(where: { $0.id == selectedCreditCardId }) ? selectedCreditCardId : (editingTransaction == nil ? store.unarchivedCreditCards : store.creditCards).first?.id)
            : nil

        let effectiveCategoryId: UUID = store.categories.contains(where: { $0.id == selectedCategoryId })
            ? selectedCategoryId
            : (store.categories.first(where: { $0.type == type })?.id ?? store.categories.first?.id ?? selectedCategoryId)

        if var editing = editingTransaction {
            let wasUnpaid = !editing.isPaid
            editing.name = name
            editing.details = details
            editing.amount = amount
            editing.date = date
            editing.type = type
            editing.categoryId = effectiveCategoryId
            editing.recurrenceMode = recurrenceMode
            if recurrenceMode == .installment {
                editing.installmentTotal = installmentTotal
            }
            if let cardId = effectiveCardId {
                editing.creditCardId = cardId
                editing.accountId = cardId
                editing.isPaid = false
                editing.confirmedRealInterestCorrectionAmount = nil
            } else {
                editing.creditCardId = nil
                editing.creditCardInvoiceYearMonthKey = nil
                editing.creditCardInvoiceId = nil
                editing.accountId = effectiveAccountId
                editing.isPaid = isPaid
                if wasUnpaid && isPaid, let baseReg = editing.baseInstallmentRegisteredAmount, baseReg > 0 {
                    editing.confirmedRealInterestCorrectionAmount = max(0.0, amount - baseReg)
                } else if !isPaid {
                    editing.confirmedRealInterestCorrectionAmount = nil
                }
            }
            if editing.needsReview == true {
                editing.needsReview = false
            }
            if editing.isPartOfSeries {
                pendingSeriesUpdateTransaction = editing
                return
            }
            store.updateTransaction(editing, scope: .onlyThis)
        } else if let cardId = effectiveCardId {
            if recurrenceMode == .installment && type == .expense && installmentTotal > 1 {
                _ = store.createCreditCardInstallments(
                    name: name,
                    details: details,
                    totalAmount: amount,
                    purchaseDate: date,
                    categoryId: effectiveCategoryId,
                    cardId: cardId,
                    installmentsCount: installmentTotal
                )
            } else {
                store.createTransaction(
                    name: name,
                    details: details,
                    amount: amount,
                    date: date,
                    type: .expense,
                    isPaid: false,
                    categoryId: effectiveCategoryId,
                    accountId: cardId,
                    recurrenceMode: recurrenceMode,
                    creditCardId: cardId
                )
            }
        } else {
            if isProfileTransfer && type == .expense && store.isActiveProfileMain,
               let targetProfId = selectedTargetProfileId ?? store.secondaryProfiles.first?.id {
                _ = store.createProfileTransfer(
                    name: name,
                    details: details,
                    amount: amount,
                    date: date,
                    isPaid: isPaid,
                    categoryId: effectiveCategoryId,
                    sourceAccountId: effectiveAccountId,
                    targetProfileId: targetProfId,
                    recurrenceMode: recurrenceMode == .recurring ? .recurring : .single
                )
            } else if isReturnToGlobal && type == .expense && !store.isActiveProfileMain,
                      let targetGlobalAccId = selectedReturnGlobalAccountId ?? store.accounts.first(where: { ($0.profileId ?? store.mainProfile?.id) == store.mainProfile?.id })?.id {
                _ = store.createReturnToGlobalTransfer(
                    name: name,
                    details: details,
                    amount: amount,
                    date: date,
                    isPaid: isPaid,
                    categoryId: effectiveCategoryId,
                    sourceProfileId: store.activeProfileId,
                    targetGlobalAccountId: targetGlobalAccId,
                    recurrenceMode: recurrenceMode == .recurring ? .recurring : .single
                )
            } else if recurrenceMode == .installment && type == .expense && installmentTotal > 1 {
                // Cria a série parcelada
                let seriesId = UUID()
                let installmentAmount = amount / Double(installmentTotal)
                let cal = Calendar.current
                for i in 1...installmentTotal {
                    let installmentDate = cal.date(byAdding: .month, value: i - 1, to: date) ?? date
                    store.createTransaction(
                        name: "\(name) (\(i)/\(installmentTotal))",
                        details: details,
                        amount: installmentAmount,
                        date: installmentDate,
                        type: type,
                        isPaid: i == 1 ? isPaid : false,
                        categoryId: effectiveCategoryId,
                        accountId: effectiveAccountId,
                        recurrenceMode: .installment,
                        installmentIndex: i,
                        installmentTotal: installmentTotal,
                        seriesGroupId: seriesId
                    )
                }
            } else {
                store.createTransaction(
                    name: name,
                    details: details,
                    amount: amount,
                    date: date,
                    type: type,
                    isPaid: isPaid,
                    categoryId: effectiveCategoryId,
                    accountId: effectiveAccountId,
                    recurrenceMode: recurrenceMode
                )
            }
        }

        dismiss()
    }
}
