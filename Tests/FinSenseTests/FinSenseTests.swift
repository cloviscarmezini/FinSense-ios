// Tests/FinSenseTests/FinSenseTests.swift
import XCTest
@testable import FinSense

final class FinSenseTests: XCTestCase {
    var tempDirectoryURL: URL!
    var tempDatabaseURL: URL!

    override func setUp() {
        super.setUp()
        tempDirectoryURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDirectoryURL, withIntermediateDirectories: true)
        tempDatabaseURL = tempDirectoryURL.appendingPathComponent("financial_database.json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDirectoryURL)
        super.tearDown()
    }

    @MainActor
    func testOfflineFirstPersistenceAndReload() throws {
        let store = FinancialDataStore(customFileURL: tempDatabaseURL)

        // Cria conta bancária
        store.createAccount(name: "Nubank Teste", initialBalance: 1500.0)
        XCTAssertEqual(store.accounts.count, 1)

        let accountId = store.accounts.first!.id
        let categoryId = store.categories.first!.id

        // Cria transação
        let tx = store.createTransaction(
            name: "Compras Supermercado",
            amount: 250.0,
            date: Date(),
            type: .expense,
            isPaid: true,
            categoryId: categoryId,
            accountId: accountId
        )

        XCTAssertEqual(store.transactions.count, 1)
        XCTAssertEqual(store.accountBalance(for: accountId), 1250.0)

        // Recarrega banco a partir do disco
        let reloadedStore = FinancialDataStore(customFileURL: tempDatabaseURL)
        XCTAssertEqual(reloadedStore.accounts.count, 1)
        XCTAssertEqual(reloadedStore.accounts.first?.name, "Nubank Teste")
        XCTAssertEqual(reloadedStore.transactions.count, 1)
        XCTAssertEqual(reloadedStore.transactions.first?.id, tx.id)
        XCTAssertEqual(reloadedStore.accountBalance(for: accountId), 1250.0)
    }

    @MainActor
    func testExactDuplicatesPreservedWithDistinctUUIDs() throws {
        // Regra 06: Duas transações idênticas no mesmo dia, valor e descrição devem ter UUIDs distintos e NUNCA ser descartadas.
        let store = FinancialDataStore(customFileURL: tempDatabaseURL)
        store.createAccount(name: "Itaú Teste", initialBalance: 500.0)
        let accountId = store.accounts.first!.id
        let categoryId = store.categories.first!.id
        let now = Date()

        let tx1 = store.createTransaction(
            name: "Café da Manhã",
            amount: 15.50,
            date: now,
            type: .expense,
            isPaid: true,
            categoryId: categoryId,
            accountId: accountId
        )

        let tx2 = store.createTransaction(
            name: "Café da Manhã",
            amount: 15.50,
            date: now,
            type: .expense,
            isPaid: true,
            categoryId: categoryId,
            accountId: accountId
        )

        XCTAssertNotEqual(tx1.id, tx2.id)
        XCTAssertEqual(store.transactions.count, 2)
        XCTAssertEqual(store.accountBalance(for: accountId), 500.0 - 31.0)
    }

    @MainActor
    func testIntraMonthCashFlowTroughCutoffAndRecovery() throws {
        let store = FinancialDataStore(customFileURL: tempDatabaseURL)
        var comps = DateComponents(year: 2026, month: 11, day: 1, hour: 12)
        let refNow = Calendar.current.date(from: comps)!
        store.simulatedCurrentDate = refNow

        store.createAccount(name: "Itaú iOS", initialBalance: 300.0)
        let accId = store.accounts.first!.id
        let expCatId = store.categories.first(where: { $0.type == .expense })!.id
        let incCatId = store.categories.first(where: { $0.type == .income })!.id

        comps.day = 8
        let txCut = store.createTransaction(
            name: "Aluguel iOS",
            amount: 1500.0,
            date: Calendar.current.date(from: comps)!,
            type: .expense,
            isPaid: false,
            categoryId: expCatId,
            accountId: accId
        )

        comps.day = 26
        let txRec = store.createTransaction(
            name: "Salário iOS",
            amount: 3000.0,
            date: Calendar.current.date(from: comps)!,
            type: .income,
            isPaid: false,
            categoryId: incCatId,
            accountId: accId
        )

        let analysis = store.buildIntraMonthCashFlowAnalysis(for: refNow)
        XCTAssertTrue(analysis.hasIntraMonthDeficit)
        XCTAssertTrue(analysis.isTemporaryTrough)
        XCTAssertEqual(analysis.closingBalance, 1800.0, accuracy: 0.01)
        XCTAssertEqual(analysis.minimumBalance, -1200.0, accuracy: 0.01)
        XCTAssertEqual(analysis.cutoffTransactionId, txCut.id)
        XCTAssertEqual(analysis.recoveryTransactionId, txRec.id)
        XCTAssertEqual(analysis.riskStartDay, 8)
        XCTAssertEqual(analysis.riskEndDay, 26)
    }

    @MainActor
    func testAmortizationExtraordinarySAC() throws {
        let store = FinancialDataStore(customFileURL: tempDatabaseURL)
        store.createAccount(name: "CAIXA", initialBalance: 50000.0)
        let accountId = store.accounts.first!.id
        let categoryId = store.categories.first!.id

        store.createContract(
            kind: .financing,
            name: "Financiamento Imóvel CAIXA",
            financingSubtype: .imovel,
            amortizationSystem: .sac,
            totalContractedAmount: 200000.0,
            installmentAmount: 2200.0,
            billingDay: 15,
            totalInstallments: 360,
            monthlyInterestRate: 0.85,
            accountId: accountId,
            categoryId: categoryId
        )

        let contract = store.contracts.first!
        XCTAssertEqual(contract.outstandingBalance, 200000.0)

        // Realiza amortização de 10.000
        store.recordAmortization(
            contractId: contract.id,
            amount: 10000.0,
            mode: .reduceTerm,
            paidFromAccountId: accountId
        )

        let updated = store.contracts.first!
        XCTAssertEqual(updated.outstandingBalance, 190000.0)
        XCTAssertEqual(updated.extraAmortizedTotal, 10000.0)
        XCTAssertEqual(updated.amortizationHistory.count, 1)

        // Verifica que o débito foi lançado na conta
        XCTAssertEqual(store.accountBalance(for: accountId), 40000.0)
    }

    @MainActor
    func testCategoryQuotaRedemptionGeneratesRealTransaction() throws {
        let store = FinancialDataStore(customFileURL: tempDatabaseURL)
        store.createAccount(name: "Conta Corrente", initialBalance: 1000.0)
        let accountId = store.accounts.first!.id
        let categoryId = store.categories.first!.id

        let cal = Calendar.current
        let year = cal.component(.year, from: Date())
        let month = cal.component(.month, from: Date())

        store.createQuota(
            categoryId: categoryId,
            name: "Galão de Água 20L",
            year: year,
            month: month,
            quantity: 4,
            unitPrice: 15.0
        )

        let quota = store.categoryQuotas.first!
        XCTAssertEqual(quota.plannedQuantity, 4)

        // Dá baixa em 2 galões
        store.redeemQuotaUnits(quotaId: quota.id, units: 2, accountId: accountId)

        // Verifica que transação foi criada e saldo da conta atualizado
        XCTAssertEqual(store.transactions.count, 1)
        let tx = store.transactions.first!
        XCTAssertEqual(tx.amount, 30.0)
        XCTAssertEqual(store.accountBalance(for: accountId), 970.0)

        // Verifica envelope da cota
        let envelopes = store.calculateQuotaEnvelopes(for: Date())
        XCTAssertEqual(envelopes.first?.consumedUnits, 2)
        XCTAssertEqual(envelopes.first?.pendingUnits, 2)
    }

    func testSyncPushPullSerialization() throws {
        let mutation = SyncMutationDTO(
            mutationId: UUID(),
            entityName: "bank_accounts",
            entityId: UUID(),
            operation: "UPSERT",
            updatedAt: "2026-11-08T01:00:00Z",
            payload: ["name": .string("Nubank")]
        )

        let request = SyncPushPullRequest(
            clientId: "test-client-id",
            clientLastSyncRevision: 42,
            mutations: [mutation]
        )

        let encoder = JSONEncoder()
        let data = try encoder.encode(request)

        let decoder = JSONDecoder()
        let decoded = try decoder.decode(SyncPushPullRequest.self, from: data)

        XCTAssertEqual(decoded.clientId, "test-client-id")
        XCTAssertEqual(decoded.sinceRevision, 42)
        XCTAssertEqual(decoded.clientLastSyncRevision, 42)
        XCTAssertEqual(decoded.mutations.count, 1)
        XCTAssertEqual(decoded.mutations.first?.entityName, "bank_accounts")
    }

    func testServerPayloadSafeDecoding() throws {
        let sampleServerJSON = """
        {
            "server_current_revision": 1717,
            "latest_revision": 1717,
            "applied_mutation_ids": [],
            "acknowledged_mutation_ids": [],
            "rejected_mutations": [],
            "server_changes": [
                {
                    "mutation_id": "11111111-1111-1111-1111-111111111111",
                    "entity_name": "financial_transactions",
                    "entity_id": "22222222-2222-2222-2222-222222222222",
                    "operation": "INSERT",
                    "updated_at": "2026-11-08T22:43:21.74302+00:00",
                    "data": {
                        "id": "22222222-2222-2222-2222-222222222222",
                        "user_id": "33333333-3333-3333-3333-333333333333",
                        "account_id": "44444444-4444-4444-4444-444444444444",
                        "category_id": "55555555-5555-5555-5555-555555555555",
                        "name": "Financiamento Imóvel",
                        "details": null,
                        "amount": 2658.04,
                        "date": "2026-11-08T22:43:21.74302+00:00",
                        "type": "expense",
                        "is_paid": false,
                        "statement_occurrence_index": 1,
                        "recurrence_mode": "installment",
                        "created_at": "2026-11-08T22:43:21.74302+00:00"
                    }
                }
            ],
            "deltas": {
                "bank_accounts": [
                    {
                        "id": "44444444-4444-4444-4444-444444444444",
                        "name": "Itaú",
                        "initial_balance": 1500.0,
                        "agency": null,
                        "account_number": null,
                        "created_at": "2026-11-08T22:43:21.724145+00:00"
                    }
                ],
                "financial_transactions": [
                    {
                        "id": "22222222-2222-2222-2222-222222222222",
                        "account_id": "44444444-4444-4444-4444-444444444444",
                        "category_id": "55555555-5555-5555-5555-555555555555",
                        "name": "Financiamento Imóvel",
                        "details": null,
                        "amount": 2658.04,
                        "date": "2026-11-08T22:43:21.74302+00:00",
                        "type": "expense",
                        "is_paid": false,
                        "created_at": "2026-11-08T22:43:21.74302+00:00"
                    }
                ]
            },
            "tombstones": []
        }
        """.data(using: .utf8)!

        let decoder = BackendAPIClient.makeFlexibleDateDecoder()
        let response = try decoder.decode(SyncPushPullResponse.self, from: sampleServerJSON)

        XCTAssertEqual(response.latestRevision, 1717)
        XCTAssertEqual(response.serverChanges?.count, 1)
        XCTAssertEqual(response.deltas?.bankAccounts?.count, 1)
        XCTAssertEqual(response.deltas?.financialTransactions?.count, 1)
        XCTAssertEqual(response.deltas?.bankAccounts?.first?.name, "Itaú")
        XCTAssertEqual(response.deltas?.financialTransactions?.first?.amount, 2658.04)
        XCTAssertEqual(response.deltas?.financialTransactions?.first?.isPaid, false)
    }

    func testAuthModelsSerialization() throws {
        let login = LoginRequestDTO(email: "test@finsense.com", password: "secretPassword123")
        let loginData = try JSONEncoder().encode(login)
        let loginDecoded = try JSONDecoder().decode(LoginRequestDTO.self, from: loginData)
        XCTAssertEqual(loginDecoded.email, "test@finsense.com")
        XCTAssertEqual(loginDecoded.password, "secretPassword123")

        let register = RegisterRequestDTO(email: "novo@finsense.com", password: "pass", fullName: "Usuário Teste")
        let regData = try JSONEncoder().encode(register)
        let regDecoded = try JSONDecoder().decode(RegisterRequestDTO.self, from: regData)
        XCTAssertEqual(regDecoded.fullName, "Usuário Teste")
        XCTAssertEqual(regDecoded.email, "novo@finsense.com")

        let authResponseJSON = """
        {
            "access_token": "mock_jwt_token_12345",
            "refresh_token": "mock_refresh_token_67890",
            "token_type": "bearer",
            "expires_in": 3600,
            "user": {
                "id": "11111111-2222-3333-4444-555555555555",
                "email": "teste@finsense.com",
                "full_name": "Maria Silva"
            }
        }
        """.data(using: .utf8)!

        let authResponse = try JSONDecoder().decode(AuthResponseDTO.self, from: authResponseJSON)
        XCTAssertEqual(authResponse.accessToken, "mock_jwt_token_12345")
        XCTAssertEqual(authResponse.refreshToken, "mock_refresh_token_67890")
        XCTAssertEqual(authResponse.user.fullName, "Maria Silva")
        XCTAssertEqual(authResponse.user.email, "teste@finsense.com")
    }

    @MainActor
    func testCloudSyncDisabledWhenUnauthenticated() throws {
        let store = FinancialDataStore(customFileURL: tempDatabaseURL)
        let auth = AuthService()
        // Garante que está deslogado
        UserDefaults.standard.removeObject(forKey: "finsense_auth_access_token")
        UserDefaults.standard.removeObject(forKey: "finsense_auth_refresh_token")
        UserDefaults.standard.removeObject(forKey: "finsense_auth_user_summary")
        auth.restoreSession()

        XCTAssertFalse(auth.isAuthenticated)

        let sync = CloudSyncService(store: store, authService: auth)
        sync.isEnabled = true
        sync.evaluateInitialStatus()

        // Sem autenticação, o syncStatus deve ser disabled
        if case .disabled = sync.syncStatus {
            // Sucesso esperado
        } else {
            XCTFail("Status de sincronização deveria ser .disabled para usuário não autenticado")
        }
    }

    // MARK: - Unified Financial KPI Architecture & Card Refactoring Tests

    @MainActor
    func testUnifiedFinancialKPISummaryCalculations() throws {
        let store = FinancialDataStore(customFileURL: tempDatabaseURL)
        store.createAccount(name: "Conta Corrente", initialBalance: 10000.0)
        let accountId = store.accounts.first!.id
        let categoryId = store.categories.first!.id

        let now = Date()

        // 1. Receitas: Habituais e Extraordinárias
        _ = store.createTransaction(
            name: "Salário Mensal",
            amount: 5000.0,
            date: now,
            type: .income,
            isPaid: true,
            categoryId: categoryId,
            accountId: accountId
        )
        _ = store.createTransaction(
            name: "Freelance Previsto",
            amount: 3000.0,
            date: now,
            type: .income,
            isPaid: false,
            categoryId: categoryId,
            accountId: accountId
        )
        _ = store.createTransaction(
            name: "13º Salário",
            amount: 2000.0,
            date: now,
            type: .income,
            isPaid: true,
            categoryId: categoryId,
            accountId: accountId
        )

        // 2. Despesas: Fixas e Variáveis
        _ = store.createTransaction(
            name: "Aluguel Mensal",
            amount: 2500.0,
            date: now,
            type: .expense,
            isPaid: true,
            categoryId: categoryId,
            accountId: accountId
        )
        _ = store.createTransaction(
            name: "Compras Mercado",
            amount: 1500.0,
            date: now,
            type: .expense,
            isPaid: false,
            categoryId: categoryId,
            accountId: accountId
        )

        // 3. Tetos e Cotas
        let cal = store.calendar
        let year = cal.component(.year, from: now)
        let month = cal.component(.month, from: now)
        store.setProvision(categoryId: categoryId, year: year, month: month, amount: 800.0, repeatForFuture: true)
        store.createQuota(categoryId: categoryId, name: "Botijão de Gás", year: year, month: month, quantity: 2, unitPrice: 100.0, repeatForFuture: true)

        let summary = store.buildUnifiedFinancialKPISummary(referenceDate: now, isAnnual: false, referenceNow: now)

        // Validação de Receitas
        XCTAssertEqual(summary.receivedIncome, 7000.0)
        XCTAssertEqual(summary.pendingIncome, 3000.0)
        XCTAssertEqual(summary.projectedIncome, 10000.0)
        XCTAssertEqual(summary.habitualIncome, 8000.0)
        XCTAssertEqual(summary.extraordinaryIncome, 2000.0)

        // Validação de Despesas
        XCTAssertEqual(summary.paidExpense, 2500.0)
        XCTAssertEqual(summary.pendingExpense, 1500.0)
        XCTAssertEqual(summary.recordedExpense, 4000.0)
        XCTAssertEqual(summary.fixedExpenses, 2500.0)
        XCTAssertEqual(summary.variableExpenses, 1500.0)

        // Validação de Orçamentos e Cotas
        XCTAssertEqual(summary.categoryCeilingsRemaining, 800.0)
        XCTAssertEqual(summary.specificQuotasRemaining, 200.0)
        XCTAssertEqual(summary.remainingBudgetsAndQuotas, 1000.0)

        // Validação de Gastos Planejados e Sobra
        XCTAssertEqual(summary.totalPlannedExpenses, 5000.0)
        XCTAssertEqual(summary.surplusAfterPlanning, 5000.0)

        // Validação de Saldo Bancário
        XCTAssertEqual(summary.currentAccountBalanceNow, 10000.0 + 7000.0 - 2500.0)
        XCTAssertEqual(summary.projectedAccountBalance, 10000.0 + 10000.0 - 4000.0)
        XCTAssertEqual(summary.balanceIfAllBudgetsConsumed, summary.projectedAccountBalance - 1000.0)
    }

    @MainActor
    func testForwardDeletionScopeForCategoryProvision() throws {
        let store = FinancialDataStore(customFileURL: tempDatabaseURL)
        let categoryId = store.categories.first!.id
        let cal = store.calendar
        let now = Date()
        let year = cal.component(.year, from: now)
        let month = cal.component(.month, from: now)

        // Cria provisão recorrente no mês M
        store.setProvision(categoryId: categoryId, year: year, month: month, amount: 600.0, repeatForFuture: true)

        let envMonthM = store.provisionEnvelopes(for: now).first { $0.category.id == categoryId }
        XCTAssertNotNil(envMonthM)
        XCTAssertEqual(envMonthM?.estimatedAmount, 600.0)

        // Exclui a partir do mês seguinte M+1 em diante
        let nextMonth = cal.date(byAdding: .month, value: 1, to: now)!
        store.deleteCategoryProvision(categoryId: categoryId, for: nextMonth, scope: .fromThisMonthOnward)

        // No mês M, o teto deve ser preservado intacto
        let envStillM = store.provisionEnvelopes(for: now).first { $0.category.id == categoryId }
        XCTAssertNotNil(envStillM)
        XCTAssertEqual(envStillM?.estimatedAmount, 600.0)

        // No mês M+1 e M+2, o teto deve estar encerrado (0.0 ou ausente)
        let envMonthM1 = store.provisionEnvelopes(for: nextMonth).first { $0.category.id == categoryId }
        XCTAssertTrue(envMonthM1 == nil || envMonthM1?.estimatedAmount == 0.0)

        let monthM2 = cal.date(byAdding: .month, value: 2, to: now)!
        let envMonthM2 = store.provisionEnvelopes(for: monthM2).first { $0.category.id == categoryId }
        XCTAssertTrue(envMonthM2 == nil || envMonthM2?.estimatedAmount == 0.0)
    }

    @MainActor
    func testForwardDeletionScopeForCategoryQuota() throws {
        let store = FinancialDataStore(customFileURL: tempDatabaseURL)
        let categoryId = store.categories.first!.id
        let cal = store.calendar
        let now = Date()
        let year = cal.component(.year, from: now)
        let month = cal.component(.month, from: now)

        store.createQuota(categoryId: categoryId, name: "Água Mineral", year: year, month: month, quantity: 4, unitPrice: 20.0, repeatForFuture: true)

        let initialQuota = store.calculateQuotaEnvelopes(for: now).first { $0.name == "Água Mineral" }
        XCTAssertNotNil(initialQuota)
        let seriesId = initialQuota!.seriesId

        // Exclui deste mês em diante a partir de M+1
        let nextMonth = cal.date(byAdding: .month, value: 1, to: now)!
        store.deleteCategoryQuota(seriesId: seriesId, for: nextMonth, scope: .fromThisMonthOnward)

        // No mês M, a cota deve ser mantida
        let envM = store.calculateQuotaEnvelopes(for: now).first { $0.seriesId == seriesId }
        XCTAssertNotNil(envM)
        XCTAssertEqual(envM?.plannedQuantity, 4)

        // No mês M+1, a cota deve estar encerrada (0 unidades)
        let envM1 = store.calculateQuotaEnvelopes(for: nextMonth).first { $0.seriesId == seriesId }
        XCTAssertTrue(envM1 == nil || envM1?.plannedQuantity == 0)
    }

    @MainActor
    func testPerennialAuthenticationRetention() throws {
        let auth = AuthService()
        // Define tokens e marca sessão ativa
        UserDefaults.standard.set("mock_token_abc", forKey: "finsense_auth_access_token")
        UserDefaults.standard.set("mock_refresh_123", forKey: "finsense_auth_refresh_token")
        UserDefaults.standard.set("mock_token_abc", forKey: "finsense_auth_access_token_backup")
        UserDefaults.standard.set("mock_refresh_123", forKey: "finsense_auth_refresh_token_backup")
        UserDefaults.standard.set(true, forKey: "finsense_auth_session_is_active")

        auth.restoreSession()
        XCTAssertTrue(auth.isAuthenticated)

        // Simula perda da chave primária (ex: falha transitória de keychain ou limpeza de cache)
        UserDefaults.standard.removeObject(forKey: "finsense_auth_access_token")
        auth.restoreSession()

        // Graças ao backup persistente e sessionActiveKey, a sessão permanece PERENE
        XCTAssertTrue(auth.isAuthenticated)

        // Limpeza final de teste
        Task {
            await auth.logout()
        }
    }

    @MainActor
    func testInvestmentTimelineAndStackedPeriodCalculations() throws {
        let store = FinancialDataStore(customFileURL: tempDatabaseURL)
        let currentYear = store.calendar.component(.year, from: Date())
        let currentMonth = store.calendar.component(.month, from: Date())

        store.createAccount(name: "XP Investimentos", initialBalance: 20000.0)
        let accId = store.accounts.first!.id

        store.createInvestment(
            name: "LCI IPCA+",
            groupName: "Renda Fixa",
            investmentAccountId: accId,
            balance: 10000.0,
            colorHex: "#10B981"
        )
        let inv = store.investments.first!

        // 1. Grava aporte
        store.recordInvestmentMovement(
            investmentId: inv.id,
            type: .deposit,
            amount: 2000.0,
            sourceAccountId: accId,
            date: Date(),
            notes: "Aporte programado"
        )

        // 2. Cria cota vinculada
        store.saveCategoryQuota(
            categoryId: store.categories.first!.id,
            name: "Cota LCI",
            iconSymbol: "chart.line.uptrend.xyaxis",
            plannedQuantity: 1,
            estimatedUnitPrice: 1000.0,
            for: Date(),
            repeatForFutureMonths: true,
            editScope: .thisAndFutureMonths,
            quotaType: .investment,
            linkedInvestmentId: inv.id
        )

        // 3. Testa 1 ano
        let yearTimeline = store.investmentTimeline(for: inv.id, year: currentYear, period: .oneYear)
        XCTAssertEqual(yearTimeline.count, 12)
        for pt in yearTimeline {
            let totalBarHeight = pt.baseAccumulated + pt.deposits + pt.projectedDeposits
            XCTAssertEqual(totalBarHeight, pt.endBalance, accuracy: 0.001)
        }

        // 4. Testa 6 meses e 3 meses
        let sixMonths = store.investmentTimeline(for: inv.id, year: currentYear, period: .sixMonths)
        XCTAssertEqual(sixMonths.count, 6)

        let threeMonths = store.investmentTimeline(for: inv.id, year: currentYear, period: .threeMonths)
        XCTAssertEqual(threeMonths.count, 3)

        // 5. Testa ano anterior (somente histórico, projeções zeradas)
        let pastYear = currentYear - 1
        let pastYearTimeline = store.investmentTimeline(for: inv.id, year: pastYear, period: .oneYear)
        XCTAssertEqual(pastYearTimeline.count, 12)
        for pt in pastYearTimeline {
            XCTAssertEqual(pt.projectedDeposits, 0.0)
        }
    }

    @MainActor
    func testInvestmentInceptionTimelineStartingAtCreation() throws {
        let store = FinancialDataStore(customFileURL: tempDatabaseURL)
        let calendar = store.calendar
        let targetYear = 2026

        guard let oct2026 = calendar.date(from: DateComponents(year: targetYear, month: 10, day: 15)) else {
            XCTFail("Failed to create date")
            return
        }

        store.createAccount(name: "Banco Inter", initialBalance: 50000.0)
        let accId = store.accounts.first!.id

        // Caso 1: Investimento incluído em 10/26 com saldo inicial 0
        let invZero = InvestmentItem(
            name: "Fundo Zerado",
            groupName: "Renda Variável",
            investmentAccountId: accId,
            balance: 0.0,
            createdAt: oct2026
        )
        store.investments.append(invZero)

        let timelineZero = store.investmentTimeline(for: invZero.id, year: targetYear, period: .oneYear)
        XCTAssertEqual(timelineZero.count, 12)
        for pt in timelineZero {
            XCTAssertEqual(pt.baseAccumulated, 0.0, "Saldo base deve ser 0 no mês \(pt.month)")
            XCTAssertEqual(pt.deposits, 0.0)
            XCTAssertEqual(pt.withdrawals, 0.0)
            XCTAssertEqual(pt.projectedDeposits, 0.0)
            XCTAssertEqual(pt.projectedWithdrawals, 0.0)
            XCTAssertEqual(pt.endBalance, 0.0, "End balance deve ser 0 no mês \(pt.month)")
        }

        // Caso 2: Investimento incluído em 10/26 com saldo inicial de R$ 5.000,00
        let invValue = InvestmentItem(
            name: "Fundo com Saldo Inicial",
            groupName: "Renda Fixa",
            investmentAccountId: accId,
            balance: 5000.0,
            createdAt: oct2026
        )
        store.investments.append(invValue)

        let timelineValue = store.investmentTimeline(for: invValue.id, year: targetYear, period: .oneYear)
        XCTAssertEqual(timelineValue.count, 12)

        // Meses anteriores a 10/26 (01..09) devem estar completamente vazios/zerados
        for pt in timelineValue where pt.month < 10 {
            XCTAssertEqual(pt.baseAccumulated, 0.0, "Mês anterior à criação (\(pt.month)) deve ter base zerada")
            XCTAssertEqual(pt.deposits, 0.0)
            XCTAssertEqual(pt.withdrawals, 0.0)
            XCTAssertEqual(pt.projectedDeposits, 0.0)
            XCTAssertEqual(pt.projectedWithdrawals, 0.0)
            XCTAssertEqual(pt.endBalance, 0.0, "Mês anterior à criação (\(pt.month)) deve ter saldo final zerado")
        }

        // A partir do mês 10/26 em diante, mantém o mesmo tamanho (5000)
        for pt in timelineValue where pt.month >= 10 {
            XCTAssertEqual(pt.baseAccumulated, 5000.0, "A partir de 10/26 a base acumulada deve ser 5000 no mês \(pt.month)")
            XCTAssertEqual(pt.endBalance, 5000.0, "A partir de 10/26 o saldo final deve se manter 5000 no mês \(pt.month)")
        }

        // Caso 3: Adição de cotas a partir de 11/26
        guard let nov2026 = calendar.date(from: DateComponents(year: targetYear, month: 11, day: 1)) else {
            XCTFail("Failed to create date")
            return
        }
        store.saveCategoryQuota(
            categoryId: store.categories.first!.id,
            name: "Cota Mensal Nov",
            iconSymbol: "dollarsign.circle",
            plannedQuantity: 1,
            estimatedUnitPrice: 1000.0,
            for: nov2026,
            repeatForFutureMonths: true,
            editScope: .thisAndFutureMonths,
            quotaType: .investment,
            linkedInvestmentId: invValue.id
        )

        let timelineWithQuota = store.investmentTimeline(for: invValue.id, year: targetYear, period: .oneYear)
        let m10 = timelineWithQuota.first(where: { $0.month == 10 })!
        XCTAssertEqual(m10.projectedDeposits, 0.0)
        XCTAssertEqual(m10.endBalance, 5000.0)

        let m11 = timelineWithQuota.first(where: { $0.month == 11 })!
        if m11.isFuture || m11.isCurrent {
            XCTAssertEqual(m11.projectedDeposits, 1000.0)
        }
    }

    @MainActor
    func testFutureInvestmentRedemptionPlanningAndConsolidatedRules() throws {
        let store = FinancialDataStore(customFileURL: tempDatabaseURL)
        let calendar = store.calendar
        let today = calendar.startOfDay(for: Date())
        let nextMonth = calendar.date(byAdding: .month, value: 1, to: today)!

        store.createAccount(name: "Nubank", initialBalance: 20000.0)
        let accId = store.accounts.first!.id

        let inv = InvestmentItem(
            name: "Tesouro Selic",
            groupName: "Renda Fixa",
            investmentAccountId: accId,
            balance: 10000.0,
            showInConsolidated: false,
            createdAt: calendar.date(byAdding: .month, value: -2, to: today)!
        )
        store.investments.append(inv)

        // 1. Resgate futuro quando showInConsolidated == false:
        store.contributeToInvestment(
            investmentId: inv.id,
            amount: 2500.0,
            sourceAccountId: accId,
            date: nextMonth,
            movementType: .withdrawal,
            notes: "Previsão de reforma"
        )

        let currentInv = store.investments.first(where: { $0.id == inv.id })!
        XCTAssertEqual(currentInv.balance, 10000.0, "Saldo acumulado não deve subtrair resgate futuro")

        let futureTx = store.transactions.first(where: { $0.linkedInvestmentId == inv.id && $0.type == .income })!
        XCTAssertFalse(futureTx.isPaid, "Transação futura não deve estar paga")
        XCTAssertFalse(futureTx.ignoreInConsolidated, "Se showInConsolidated é false, transação futura NÃO deve ser ignorada no consolidado")

        // 2. Timeline deve exibir o resgate previsto no mês futuro
        let nextYear = calendar.component(.year, from: nextMonth)
        let nextMonthNum = calendar.component(.month, from: nextMonth)
        let timeline = store.investmentTimeline(for: inv.id, year: nextYear, period: .oneYear)
        let nextMonthPoint = timeline.first(where: { $0.month == nextMonthNum })!
        XCTAssertEqual(nextMonthPoint.projectedWithdrawals, 2500.0, "Mês futuro deve conter projectedWithdrawals")
        XCTAssertEqual(nextMonthPoint.endBalance, 7500.0, "Saldo final no mês futuro deve subtrair a previsão de resgate")

        // 3. Alternar showInConsolidated para true:
        store.toggleInvestmentConsolidated(inv.id)
        let updatedInv = store.investments.first(where: { $0.id == inv.id })!
        XCTAssertTrue(updatedInv.showInConsolidated)
        let syncedTx = store.transactions.first(where: { $0.id == futureTx.id })!
        XCTAssertTrue(syncedTx.ignoreInConsolidated, "Quando investimento é consolidado, resgate futuro deve ter ignoreInConsolidated = true")

        // 4. Alternar de volta para false (desativando contabilização nos cálculos):
        store.toggleInvestmentIncludedInCalculations(inv.id)
        let revertedTx = store.transactions.first(where: { $0.id == futureTx.id })!
        XCTAssertFalse(revertedTx.ignoreInConsolidated, "Quando investimento sai do consolidado e dos cálculos, resgate futuro passa a exibir")

        // 5. Excluir a transação de resgate futuro:
        store.deleteTransaction(futureTx.id)
        let finalInv = store.investments.first(where: { $0.id == inv.id })!
        XCTAssertEqual(finalInv.balance, 10000.0, "Deletar resgate futuro não pago não deve alterar o saldo")
        XCTAssertEqual(finalInv.movements.count, 0)
    }

    // MARK: - Cartões de Crédito (Competência vs. Caixa)

    @MainActor
    func testCreditCardInvoiceAllocationClosingAndYearBoundary() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let store = FinancialDataStore(customFileURL: tempDatabaseURL)
        store.createAccount(name: "Conta Nubank", initialBalance: 5000.0)
        let accountId = store.accounts.first!.id

        let card = store.addCreditCard(
            name: "Cartão Principal",
            totalLimit: 6000.0,
            closingDay: 10,
            dueDay: 17,
            defaultPaymentAccountId: accountId
        )

        let onClosing = calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 12))!
        let onBestPurchaseDay = calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 12))!

        let c1 = CreditCardEngine.allocateInvoice(forPurchaseDate: onClosing, card: card, calendar: calendar)
        XCTAssertEqual(c1.year, 2026)
        XCTAssertEqual(c1.month, 12)

        let c2 = CreditCardEngine.allocateInvoice(forPurchaseDate: onBestPurchaseDay, card: card, calendar: calendar)
        XCTAssertEqual(c2.year, 2027)
        XCTAssertEqual(c2.month, 1)
    }

    @MainActor
    func testCreditCardInstallmentsExactCentsCompetenceAndZeroDoubleCounting() async throws {
        let store = FinancialDataStore(customFileURL: tempDatabaseURL)
        store.createAccount(name: "Conta Itaú", initialBalance: 10000.0)
        let accountId = store.accounts.first!.id
        let categoryId = store.categories.first(where: { $0.type == .expense })!.id

        let card = store.addCreditCard(
            name: "Cartão Itaú",
            totalLimit: 5000.0,
            closingDay: 25,
            dueDay: 5,
            defaultPaymentAccountId: accountId
        )

        var comps = Calendar.current.dateComponents([.year, .month], from: store.selectedMonth)
        comps.day = 10
        comps.hour = 12
        let purchaseDate = Calendar.current.date(from: comps)!

        let created = store.createCreditCardInstallments(
            name: "Compra Notebook",
            totalAmount: 100.0,
            purchaseDate: purchaseDate,
            categoryId: categoryId,
            cardId: card.id,
            installmentsCount: 3
        )

        XCTAssertEqual(created.count, 3)
        let sum = created.reduce(0.0) { $0 + $1.amount }
        XCTAssertEqual(sum, 100.0, accuracy: 0.001)

        // Compras no cartão NÃO debitam conta bancária (Regime de Competência entra em despesa/orçamento)
        XCTAssertEqual(store.accountBalance(for: accountId), 10000.0, accuracy: 0.001)
        XCTAssertEqual(store.usedLimit(for: card.id), 100.0, accuracy: 0.001)
        XCTAssertEqual(store.availableLimit(for: card.id), 4900.0, accuracy: 0.001)

        let cycle = CreditCardEngine.allocateInvoice(forPurchaseDate: purchaseDate, card: card, calendar: store.calendar)
        let summaryBefore = store.invoiceSummary(for: card.id, year: cycle.year, month: cycle.month)!
        XCTAssertEqual(summaryBefore.totalAmount, created[0].amount, accuracy: 0.001)

        // Adiciona compra à vista na mesma fatura e verifica atualização dinâmica
        let extraTx = store.createTransaction(
            name: "Uber",
            amount: 50.0,
            date: purchaseDate,
            type: .expense,
            isPaid: false,
            categoryId: categoryId,
            accountId: card.id,
            creditCardId: card.id
        )
        XCTAssertTrue(extraTx.isCreditCardExpense)
        let summaryUpdated = store.invoiceSummary(for: card.id, year: cycle.year, month: cycle.month)!
        XCTAssertEqual(summaryUpdated.totalAmount, created[0].amount + 50.0, accuracy: 0.001)

        // Pagamento da fatura debita conta bancária e restaura limite correspondente sem dobrar despesa de categoria
        let categoryBreakdown = store.categoryBreakdown(for: purchaseDate, type: .expense)
        let paidOk = store.payCreditCardInvoice(
            cardId: card.id,
            year: cycle.year,
            month: cycle.month,
            fromAccountId: accountId,
            amount: summaryUpdated.totalAmount,
            paymentDate: purchaseDate
        )
        XCTAssertTrue(paidOk)
        XCTAssertEqual(store.accountBalance(for: accountId), 10000.0 - summaryUpdated.totalAmount, accuracy: 0.001)
        XCTAssertEqual(store.usedLimit(for: card.id), 100.0 - created[0].amount, accuracy: 0.001)

        let categoryBreakdownAfter = store.categoryBreakdown(for: purchaseDate, type: .expense)
        XCTAssertEqual(
            categoryBreakdown.reduce(0.0) { $0 + $1.total },
            categoryBreakdownAfter.reduce(0.0) { $0 + $1.total },
            accuracy: 0.001,
            "Pagamento da fatura NÃO pode causar contagem dupla nas categorias"
        )

        // Persistência local após aguardar fila de persistência assíncrona e recarregar
        try await Task.sleep(nanoseconds: 300_000_000)
        let reloaded = FinancialDataStore(customFileURL: tempDatabaseURL)
        XCTAssertEqual(reloaded.creditCards.count, 1)
        XCTAssertEqual(reloaded.creditCardInvoices.count, 3)
        XCTAssertTrue(reloaded.creditCardInvoices.first(where: { $0.yearMonthKey == cycle.yearMonthKey })?.isPaid ?? false)
    }

    @MainActor
    func testSyncDeltasContainerDecodesCreditCardsAndInvoices() throws {
        let json = """
        {
          "credit_cards": [
            {
              "id": "11111111-1111-1111-1111-111111111111",
              "name": "Nubank Ultravioleta",
              "total_limit": 12000.0,
              "closing_day": 5,
              "best_purchase_day": 6,
              "due_day": 12,
              "brand": "Mastercard"
            }
          ],
          "credit_card_invoices": [
            {
              "id": "22222222-2222-2222-2222-222222222222",
              "credit_card_id": "11111111-1111-1111-1111-111111111111",
              "year": 2026,
              "month": 11,
              "is_paid": false
            }
          ]
        }
        """.data(using: .utf8)!

        let container = try JSONDecoder().decode(SyncDeltasContainerDTO.self, from: json)
        XCTAssertEqual(container.creditCards?.count, 1)
        XCTAssertEqual(container.creditCards?.first?.name, "Nubank Ultravioleta")
        XCTAssertEqual(container.creditCardInvoices?.count, 1)
        XCTAssertEqual(container.creditCardInvoices?.first?.yearMonthKey, 202611)
    }

    @MainActor
    func testRemoteStatusDetectionUpdatesSyncStatusAndIcon() throws {
        let json = """
        {
          "latest_revision": 88,
          "has_changes": true,
          "server_reset": false
        }
        """.data(using: .utf8)!

        let dto = try JSONDecoder().decode(CloudSyncStatusResponseDTO.self, from: json)
        XCTAssertEqual(dto.latestRevision, 88)
        XCTAssertTrue(dto.hasChanges)
        XCTAssertFalse(dto.serverReset)

        let store = FinancialDataStore(customFileURL: tempDatabaseURL)
        let syncService = CloudSyncService(store: store)
        syncService.isEnabled = true
        syncService.applyRemoteStatusCheckResult(dto)

        XCTAssertTrue(syncService.hasRemoteUpdates)
        XCTAssertEqual(syncService.remoteLatestRevision, 88)
        XCTAssertEqual(SyncStatus.remoteUpdatesAvailable(latestRevision: 88).iconSymbol, "icloud.and.arrow.down.fill")

        syncService.applyRemoteStatusCheckResult(CloudSyncStatusResponseDTO(latestRevision: 88, hasChanges: false, serverReset: false))
        XCTAssertFalse(syncService.hasRemoteUpdates)
    }

    @MainActor
    func testIntraMonthNovDecJanScenariosAndTwoLevelAlerts() throws {
        let store = FinancialDataStore(customFileURL: tempDatabaseURL)
        let cal = store.calendar
        let makeDate: (Int, Int, Int) -> Date = { y, m, d in
            cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
        }

        let refNow = makeDate(2026, 11, 23)
        store.simulatedCurrentDate = refNow

        store.createAccount(name: "Conta Principal", initialBalance: 200.0)
        let accountId = store.accounts.first!.id
        let expCatId = store.categories.first(where: { $0.type == .expense })!.id
        let incCatId = store.categories.first(where: { $0.type == .income })!.id

        let novTx1 = store.createTransaction(name: "Despesa 1", amount: 100, date: makeDate(2026, 11, 1), type: .expense, isPaid: true, categoryId: expCatId, accountId: accountId)
        let novTx2 = store.createTransaction(name: "Despesa 2", amount: 110, date: makeDate(2026, 11, 4), type: .expense, isPaid: true, categoryId: expCatId, accountId: accountId)
        let novRec1 = store.createTransaction(name: "Receita 1", amount: 110, date: makeDate(2026, 11, 5), type: .income, isPaid: true, categoryId: incCatId, accountId: accountId)
        let novTx3 = store.createTransaction(name: "Despesa 3", amount: 90, date: makeDate(2026, 11, 22), type: .expense, isPaid: true, categoryId: expCatId, accountId: accountId)
        let novTx4 = store.createTransaction(name: "Despesa 4", amount: 50, date: makeDate(2026, 11, 25), type: .expense, isPaid: false, categoryId: expCatId, accountId: accountId)
        _ = (novTx1, novTx3)

        let decRec1 = store.createTransaction(name: "Receita Dez", amount: 1000, date: makeDate(2026, 12, 1), type: .income, isPaid: false, categoryId: incCatId, accountId: accountId)
        _ = store.createTransaction(name: "Despesa Dez 1", amount: 100, date: makeDate(2026, 12, 2), type: .expense, isPaid: false, categoryId: expCatId, accountId: accountId)
        _ = store.createTransaction(name: "Despesa Dez 2", amount: 400, date: makeDate(2026, 12, 5), type: .expense, isPaid: false, categoryId: expCatId, accountId: accountId)
        let provCatId = store.categories.last(where: { $0.type == .expense && $0.id != expCatId })!.id
        store.setProvision(categoryId: provCatId, year: 2026, month: 12, amount: 900.0, repeatForFuture: false)

        let janRec1 = store.createTransaction(name: "Receita Jan", amount: 1040, date: makeDate(2027, 1, 1), type: .income, isPaid: false, categoryId: incCatId, accountId: accountId)
        _ = store.createTransaction(name: "Despesa Jan 1", amount: 100, date: makeDate(2027, 1, 2), type: .expense, isPaid: false, categoryId: expCatId, accountId: accountId)
        _ = store.createTransaction(name: "Despesa Jan 2", amount: 400, date: makeDate(2027, 1, 5), type: .expense, isPaid: false, categoryId: expCatId, accountId: accountId)
        let janTx3 = store.createTransaction(name: "Despesa Jan 3", amount: 150, date: makeDate(2027, 1, 6), type: .expense, isPaid: false, categoryId: expCatId, accountId: accountId)
        let janTx4 = store.createTransaction(name: "Despesa Jan 4", amount: 200, date: makeDate(2027, 1, 25), type: .expense, isPaid: false, categoryId: expCatId, accountId: accountId)

        let nov = store.buildIntraMonthCashFlowAnalysis(for: makeDate(2026, 11, 1), referenceNow: refNow)
        XCTAssertEqual(nov.openingBalance, 200.0, accuracy: 0.01)
        XCTAssertEqual(nov.closingBalance, -40.0, accuracy: 0.01)
        XCTAssertEqual(nov.cutoffTransactionIds, Set([novTx2.id, novTx4.id]))
        XCTAssertEqual(nov.recoveryTransactionIds, Set([novRec1.id]))
        XCTAssertEqual(nov.alertLevel, .confirmedDeficit)
        XCTAssertEqual(nov.alertSummaryText, "Faltarão \(AppFormatters.currency(40.0)) no dia 25/11")

        let dec = store.buildIntraMonthCashFlowAnalysis(for: makeDate(2026, 12, 1), referenceNow: refNow)
        XCTAssertEqual(dec.openingBalance, -40.0, accuracy: 0.01)
        XCTAssertEqual(dec.recoveryTransactionIds, Set([decRec1.id]))
        XCTAssertEqual(dec.closingBalance, 460.0, accuracy: 0.01)
        XCTAssertEqual(dec.closingBalanceWithProvisions, -440.0, accuracy: 0.01)
        XCTAssertEqual(dec.alertLevel, .possibleRisk)
        XCTAssertTrue(dec.cutoffTransactionIds.isEmpty)

        let jan = store.buildIntraMonthCashFlowAnalysis(for: makeDate(2027, 1, 1), referenceNow: refNow)
        XCTAssertEqual(jan.openingBalance, -440.0, accuracy: 0.01)
        XCTAssertEqual(jan.recoveryTransactionIds, Set([janRec1.id]))
        XCTAssertEqual(jan.cutoffTransactionIds, Set([janTx3.id]))
        XCTAssertEqual(jan.deepeningDeficitTransactionIds, Set([janTx4.id]))
        XCTAssertEqual(jan.alertLevel, .confirmedDeficit)
        XCTAssertEqual(
            jan.alertSummaryText,
            "Faltarão \(AppFormatters.currency(50.0)) no dia 06/01 e \(AppFormatters.currency(200.0)) no dia 25/01"
        )
    }

    @MainActor
    func testApplePayCardMatchingAndTransactionRecording() async throws {
        let store = FinancialDataStore(customFileURL: tempDatabaseURL)
        store.createAccount(name: "Conta Itaú", initialBalance: 2000.0)
        let accId = store.accounts.first!.id

        let card = store.addCreditCard(
            name: "Nubank Ultravioleta",
            totalLimit: 10000,
            closingDay: 25,
            dueDay: 5,
            defaultPaymentAccountId: accId,
            lastFourDigits: "8842"
        )

        let coordinator = ApplePayAutomationCoordinator()
        coordinator.configure(store: store, syncService: CloudSyncService(store: store))
        coordinator.addOrUpdateAlias(walletCardName: "Apple Card Pessoal", targetCreditCardId: card.id, targetAccountId: nil)

        // 1. Match por apelido configurável
        let targetAlias = coordinator.resolveTarget(forWalletCardName: "apple card pessoal", in: store)
        XCTAssertEqual(targetAlias.creditCardId, card.id)
        XCTAssertFalse(targetAlias.usedFallback)

        // 2. Match inteligente pelos últimos 4 dígitos
        let targetDigits = coordinator.resolveTarget(forWalletCardName: "Mastercard 8842", in: store)
        XCTAssertEqual(targetDigits.creditCardId, card.id)
        XCTAssertFalse(targetDigits.usedFallback)

        // 3. Registro automático com needsReview = true e sourceApp = "apple_pay"
        let recorded = await coordinator.recordApplePayTransaction(
            amount: 149.90,
            merchant: "Supermercado Zona Sul",
            cardName: "Nubank",
            date: Date(),
            triggerBackgroundSync: false
        )
        XCTAssertNotNil(recorded)
        XCTAssertEqual(recorded?.needsReview, true)
        XCTAssertEqual(recorded?.sourceApp, "apple_pay")
        XCTAssertEqual(recorded?.creditCardId, card.id)
    }

    @MainActor
    func testIsolatedProfilesAndBidirectionalTransfer() {
        let store = FinancialDataStore(customFileURL: tempDatabaseURL)
        let mainId = store.mainProfile?.id
        XCTAssertNotNil(mainId)
        XCTAssertTrue(store.isActiveProfileMain)

        store.createAccount(name: "Conta Global", initialBalance: 2000.0)
        guard let globalAcc = store.activeAccounts.first else {
            return XCTFail("Expected global account")
        }

        let secondary = store.createSecondaryProfile(name: "Clovis", icon: "person.crop.circle.fill", accentColorHex: "#8B5CF6")
        XCTAssertNotNil(secondary.internalAccountId)
        XCTAssertEqual(store.activeAccounts.count, 1) // Isolated from secondary wallet

        let expenseCatId = store.categories.first(where: { $0.type == .expense })?.id ?? UUID()

        // 1. Repasse Global -> Perfil (pendente primeiro)
        guard let pair = store.createProfileTransfer(
            name: "Mesada Clovis",
            amount: 500.0,
            date: Date(),
            isPaid: false,
            categoryId: expenseCatId,
            sourceAccountId: globalAcc.id,
            targetProfileId: secondary.id
        ) else {
            return XCTFail("Expected transfer pair")
        }
        XCTAssertEqual(pair.source.linkedProfileTransactionId, pair.mirror.id)
        XCTAssertEqual(pair.mirror.linkedProfileTransactionId, pair.source.id)

        // Saldo atual global não debitou ainda (previsto)
        XCTAssertEqual(store.totalCheckingBalanceNow, 2000.0, accuracy: 0.01)

        // Alterna para o perfil secundário: saldo atual 0, previsto 500
        store.switchActiveProfile(to: secondary.id)
        XCTAssertFalse(store.isActiveProfileMain)
        XCTAssertEqual(store.totalCheckingBalanceNow, 0.0, accuracy: 0.01)
        let secondarySummaryPending = store.buildUnifiedFinancialKPISummary(referenceDate: Date(), isAnnual: false)
        XCTAssertEqual(secondarySummaryPending.projectedAccountBalance, 500.0, accuracy: 0.01)

        // Volta ao Global e liquida o repasse -> reflete atomicamente na carteira do secundário
        store.switchActiveProfile(to: mainId!)
        XCTAssertTrue(store.toggleTransactionPaid(transactionId: pair.source.id))
        XCTAssertEqual(store.totalCheckingBalanceNow, 1500.0, accuracy: 0.01)

        store.switchActiveProfile(to: secondary.id)
        XCTAssertEqual(store.totalCheckingBalanceNow, 500.0, accuracy: 0.01)

        // 2. Devolução Perfil -> Global
        guard let returnPair = store.createReturnToGlobalTransfer(
            name: "Devolução",
            amount: 150.0,
            date: Date(),
            isPaid: true,
            categoryId: expenseCatId,
            sourceProfileId: secondary.id,
            targetGlobalAccountId: globalAcc.id
        ) else {
            return XCTFail("Expected return transfer pair")
        }
        XCTAssertEqual(store.totalCheckingBalanceNow, 350.0, accuracy: 0.01)

        store.switchActiveProfile(to: mainId!)
        XCTAssertEqual(store.totalCheckingBalanceNow, 1650.0, accuracy: 0.01)

        // 3. Exclusão propaga atomicamente
        store.deleteTransaction(returnPair.source.id)
        XCTAssertEqual(store.totalCheckingBalanceNow, 1500.0, accuracy: 0.01)
    }

    @MainActor
    func testInvestmentIncludeInCalculationsDecoupledFromConsolidated() {
        let store = FinancialDataStore(customFileURL: tempDatabaseURL)
        store.createAccount(name: "Conta Corrente", initialBalance: 1000.0)
        guard let acc = store.activeAccounts.first else {
            return XCTFail("Expected account")
        }

        store.createInvestment(
            name: "Reserva Oculta",
            groupName: "Renda Fixa",
            investmentAccountId: acc.id,
            balance: 5000.0,
            showInConsolidated: false,
            includeInCalculations: true
        )

        // Oculto do saldo consolidado atual, mas contabilizado nos cálculos/projeções
        XCTAssertEqual(store.consolidatedInvestmentsBalance, 0.0, accuracy: 0.01)
        XCTAssertEqual(store.totalConsolidatedPatrimonyNow, 1000.0, accuracy: 0.01)
        XCTAssertEqual(store.accumulatedConsolidatedBalance(throughMonth: Date(), includeProjectedUnpaid: true), 6000.0, accuracy: 0.01)

        let summary = store.buildUnifiedFinancialKPISummary(referenceDate: Date(), isAnnual: false)
        XCTAssertEqual(summary.projectedAccountBalance, 6000.0, accuracy: 0.01)

        // Ao desativar "Contabilizar nos cálculos", deixa de entrar até nas projeções
        if let invId = store.investments.first?.id {
            store.toggleInvestmentIncludedInCalculations(invId)
            XCTAssertEqual(store.accumulatedConsolidatedBalance(throughMonth: Date(), includeProjectedUnpaid: true), 1000.0, accuracy: 0.01)
        } else {
            XCTFail("Expected investment")
        }
    }

    @MainActor
    func testDesktopQuotaSyncOverridesAndLinkedEntityFallbackUpdatesQuotaCard() throws {
        let store = FinancialDataStore(customFileURL: tempDatabaseURL)
        store.createAccount(name: "Itaú", initialBalance: 1000.0)
        guard let acc = store.activeAccounts.first,
              let cat = store.categories.first(where: { $0.type == .expense }) else {
            return XCTFail("Expected account and expense category")
        }

        let cal = store.calendar
        let dec2026 = cal.date(from: DateComponents(year: 2026, month: 12, day: 10))!
        store.selectedMonth = dec2026

        let rule = CategoryQuotaRule(
            categoryId: cat.id,
            name: "Galão de Água",
            year: 2026,
            month: 12,
            plannedQuantity: 4,
            estimatedUnitPrice: 25.0,
            repeatForFutureMonths: true,
            monthlyOverrides: [202612: CategoryQuotaMonthlyOverride(name: "Galão 20L", plannedQuantity: 5, estimatedUnitPrice: 28.0)],
            profileId: store.activeProfileId
        )

        let enc = JSONEncoder()
        enc.keyEncodingStrategy = .convertToSnakeCase
        enc.dateEncodingStrategy = .iso8601
        let ruleData = try enc.encode(rule)
        let ruleObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: ruleData) as? [String: Any])
        let overridesObj = try XCTUnwrap(ruleObj["monthly_overrides"] as? [String: Any], "monthly_overrides deve ser objeto JSON string-keyed")
        XCTAssertNotNil(overridesObj["202612"])

        let decodedRule = try BackendAPIClient.makeFlexibleDateDecoder().decode(CategoryQuotaRule.self, from: ruleData)
        XCTAssertEqual(decodedRule.monthlyOverrides?[202612]?.plannedQuantity, 5)
        store.categoryQuotas.append(decodedRule)

        // Simula delta vindo do Postgres com timestamp ISO com fração de segundos, e também fallback sem linked_quota_id
        let txJsonWithFraction = """
        {
          "financial_transactions": [
            {
              "id": "\(UUID().uuidString)",
              "account_id": "\(acc.id.uuidString)",
              "category_id": "\(cat.id.uuidString)",
              "name": "Galão 20L (2 un.)",
              "details": "Baixa desktop",
              "amount": 56.0,
              "date": "2026-12-10T15:30:45.123456+00:00",
              "type": "expense",
              "is_paid": true,
              "ignore_in_consolidated": false,
              "recurrence_mode": "single",
              "statement_occurrence_index": 1,
              "linked_quota_id": "\(decodedRule.seriesId.uuidString)",
              "linked_quota_units": 2,
              "linked_quota_year_month_key": 202612,
              "transaction_origin": "quotaAllocation",
              "linked_entity_id": "\(decodedRule.seriesId.uuidString)",
              "profile_id": "\(store.activeProfileId.uuidString)",
              "created_at": "2026-12-10T15:30:45.123456+00:00"
            },
            {
              "id": "\(UUID().uuidString)",
              "account_id": "\(acc.id.uuidString)",
              "category_id": "\(cat.id.uuidString)",
              "name": "Galão 20L (1 un.)",
              "details": "Baixa legada sem linked_quota_id",
              "amount": 28.0,
              "date": "2026-12-11T10:00:00.000000+00:00",
              "type": "expense",
              "is_paid": true,
              "ignore_in_consolidated": false,
              "recurrence_mode": "single",
              "statement_occurrence_index": 1,
              "linked_quota_id": null,
              "linked_quota_units": 1,
              "linked_quota_year_month_key": 202612,
              "transaction_origin": "quotaAllocation",
              "linked_entity_id": "\(decodedRule.seriesId.uuidString)",
              "profile_id": "\(store.activeProfileId.uuidString)",
              "created_at": "2026-12-11T10:00:00.000000+00:00"
            }
          ]
        }
        """.data(using: .utf8)!

        let deltas = try BackendAPIClient.makeFlexibleDateDecoder().decode(SyncDeltasContainerDTO.self, from: txJsonWithFraction)
        XCTAssertEqual(deltas.financialTransactions?.count, 2)
        store.transactions.append(contentsOf: deltas.financialTransactions ?? [])

        // Simula baixa antiga/órfã vinda do Desktop cujo linked_quota_id e linked_entity_id vieram nulos ou com UUID divergente do servidor,
        // preservando apenas título + metadados de baixa ("Baixa de cota específica...")
        let orphanSyncedTx = FinancialTransaction(
            name: "Galão 20L (2 un.)",
            details: "Baixa de cota específica: 2 un. × R$ 28,00",
            amount: 56.0,
            date: dec2026,
            type: .expense,
            isPaid: true,
            categoryId: cat.id,
            accountId: acc.id,
            linkedQuotaId: nil,
            linkedQuotaUnits: nil,
            linkedQuotaYearMonthKey: 202612,
            transactionOrigin: .standard,
            linkedEntityID: nil,
            profileId: store.activeProfileId
        )
        // Despesa comum com mesmo nome mas SEM metadados de cota não deve ser contabilizada no card
        let regularExpenseSameName = FinancialTransaction(
            name: "Galão 20L",
            details: "Compra avulsa",
            amount: 28.0,
            date: dec2026,
            type: .expense,
            isPaid: true,
            categoryId: cat.id,
            accountId: acc.id,
            linkedQuotaId: nil,
            linkedQuotaUnits: nil,
            linkedQuotaYearMonthKey: nil,
            transactionOrigin: .standard,
            linkedEntityID: nil,
            profileId: store.activeProfileId
        )
        store.transactions.append(contentsOf: [orphanSyncedTx, regularExpenseSameName])

        let envelopes = store.categoryQuotaEnvelopes(for: dec2026)
        let env = try XCTUnwrap(envelopes.first(where: { $0.seriesId == decodedRule.seriesId }))
        XCTAssertEqual(env.consumedUnits, 5)
        XCTAssertEqual(env.realizedExpense, 140.0, accuracy: 0.01)
        XCTAssertEqual(store.totalConsolidatedPatrimonyNow, 832.0, accuracy: 0.01)
    }

    @MainActor
    func testSeriesEditAndDeleteScopesForInstallmentsAndRecurring() throws {
        let store = FinancialDataStore(customFileURL: tempDatabaseURL)
        store.createAccount(name: "Conta Série", initialBalance: 5000.0)
        guard let acc = store.accounts.first,
              let cat = store.categories.first(where: { $0.type == .expense })?.id else {
            return XCTFail("Expected account and category")
        }
        let card = store.addCreditCard(
            name: "Cartão Série",
            totalLimit: 5000.0,
            closingDay: 25,
            bestPurchaseDay: 26,
            dueDay: 5,
            defaultPaymentAccountId: acc.id
        )

        let cal = store.calendar
        let jan10 = cal.date(from: DateComponents(year: 2026, month: 1, day: 10))!
        let jun30 = cal.date(from: DateComponents(year: 2026, month: 6, day: 30))!
        let dec31 = cal.date(from: DateComponents(year: 2026, month: 12, day: 31))!

        // 1. Validar nomenclatura padronizada + série parcelada em conta (4x)
        XCTAssertEqual(SeriesEditScope.allInSeries.title, "Editar todas")
        XCTAssertEqual(SeriesEditScope.onlyThis.title, "Editar somente esta")
        XCTAssertEqual(SeriesEditScope.thisAndFuture.title, "Editar desta em diante")
        XCTAssertEqual(SeriesDeleteScope.allInSeries.title, "Remover todas")
        XCTAssertEqual(SeriesDeleteScope.onlyThis.title, "Remover somente esta")
        XCTAssertEqual(SeriesDeleteScope.thisAndPending.title, "Remover desta em diante")

        let bankSeriesId = UUID()
        var bankTxs: [FinancialTransaction] = []
        for i in 1...4 {
            let d = cal.date(byAdding: .month, value: i - 1, to: jan10)!
            let tx = store.createTransaction(
                name: "Curso Swift (\(i)/4)",
                amount: 100.0,
                date: d,
                type: .expense,
                isPaid: i == 4,
                categoryId: cat,
                accountId: acc.id,
                recurrenceMode: .installment,
                installmentIndex: i,
                installmentTotal: 4,
                seriesGroupId: bankSeriesId
            )
            bankTxs.append(tx)
        }

        // Editar parcela 2 com .thisAndFuture (altera 2, 3 e 4; mantém 1 intacta)
        var editP2 = bankTxs[1]
        editP2.name = "Curso iOS (2/4)"
        editP2.amount = 150.0
        store.updateTransaction(editP2, scope: .thisAndFuture, referenceNow: jan10)

        let updatedBankSeries = store.transactions
            .filter { $0.seriesGroupId == bankSeriesId }
            .sorted { ($0.installmentIndex ?? 0) < ($1.installmentIndex ?? 0) }
        XCTAssertEqual(updatedBankSeries.count, 4)
        XCTAssertEqual(updatedBankSeries[0].name, "Curso Swift (1/4)")
        XCTAssertEqual(updatedBankSeries[0].amount, 100.0, accuracy: 0.01)
        XCTAssertEqual(updatedBankSeries[1].name, "Curso iOS (2/4)")
        XCTAssertEqual(updatedBankSeries[2].name, "Curso iOS (3/4)")
        XCTAssertEqual(updatedBankSeries[3].name, "Curso iOS (4/4)")
        XCTAssertEqual(updatedBankSeries[1].amount, 150.0, accuracy: 0.01)
        XCTAssertEqual(updatedBankSeries[2].amount, 150.0, accuracy: 0.01)
        XCTAssertEqual(updatedBankSeries[3].amount, 150.0, accuracy: 0.01)

        // Editar parcela 1 com .onlyThis não altera irmãs
        var editP1 = updatedBankSeries[0]
        editP1.amount = 120.0
        store.updateTransaction(editP1, scope: .onlyThis, referenceNow: jan10)
        XCTAssertEqual(store.transactions.first(where: { $0.id == bankTxs[0].id })?.amount ?? 0.0, 120.0, accuracy: 0.01)
        XCTAssertEqual(store.transactions.first(where: { $0.id == bankTxs[1].id })?.amount ?? 0.0, 150.0, accuracy: 0.01)

        // Editar parcela 1 com .allInSeries altera todas
        var editAll = store.transactions.first(where: { $0.id == bankTxs[0].id })!
        editAll.name = "Curso Completo (1/4)"
        editAll.amount = 200.0
        store.updateTransaction(editAll, scope: .allInSeries, referenceNow: jan10)
        for idx in 1...4 {
            let item = try XCTUnwrap(store.transactions.first(where: { $0.seriesGroupId == bankSeriesId && $0.installmentIndex == idx }))
            XCTAssertEqual(item.name, "Curso Completo (\(idx)/4)")
            XCTAssertEqual(item.amount, 200.0, accuracy: 0.01)
        }

        // Remover desta em diante em parcela 3 mantém pendentes anteriores (1 e 2) e remove 3 e 4 (mesmo paga)
        store.deleteTransaction(bankTxs[2].id, scope: .thisAndPending)
        let afterFromThird = store.transactions
            .filter { $0.seriesGroupId == bankSeriesId }
            .sorted { ($0.installmentIndex ?? 0) < ($1.installmentIndex ?? 0) }
        XCTAssertEqual(afterFromThird.map { $0.installmentIndex ?? 0 }, [1, 2])

        // 2. Recorrente: apagar .thisAndPending a partir da 2ª ocorrência mantém 1ª (mesmo se pendente) e cancela geração futura
        let recFirst = store.createTransaction(
            name: "Academia",
            amount: 99.0,
            date: jan10,
            type: .expense,
            isPaid: false,
            categoryId: cat,
            accountId: acc.id,
            recurrenceMode: .recurring
        )
        let recSeriesId = try XCTUnwrap(recFirst.seriesGroupId)
        store.ensureRecurringTransactionsMaterialized(upTo: jun30)
        let recItems = store.transactions
            .filter { $0.seriesGroupId == recSeriesId }
            .sorted { $0.date < $1.date }
        XCTAssertGreaterThanOrEqual(recItems.count, 3)

        store.deleteTransaction(recItems[1].id, scope: .thisAndPending)
        let remainingRec = store.transactions.filter { $0.seriesGroupId == recSeriesId }
        XCTAssertEqual(remainingRec.count, 1)
        XCTAssertEqual(remainingRec.first?.id, recFirst.id)
        XCTAssertEqual(remainingRec.first?.isCanceledRecurringSeries, true)

        // Materialização futura não deve recriar parcelas canceladas
        store.ensureRecurringTransactionsMaterialized(upTo: dec31)
        XCTAssertEqual(store.transactions.filter { $0.seriesGroupId == recSeriesId }.count, 1)

        // 3. Cartão parcelado: editar todas e excluir todas
        let cardInstallments = store.createCreditCardInstallments(
            name: "Fone Bluetooth",
            totalAmount: 300.0,
            purchaseDate: jan10,
            categoryId: cat,
            cardId: card.id,
            installmentsCount: 3
        )
        var cardFirst = cardInstallments[0]
        cardFirst.name = "Headset Pro (1/3)"
        cardFirst.amount = 120.0
        store.updateTransaction(cardFirst, scope: .allInSeries, referenceNow: jan10)
        XCTAssertEqual(store.usedLimit(for: card.id), 360.0, accuracy: 0.01)

        store.deleteTransaction(cardInstallments[1].id, scope: .allInSeries)
        let cardGroupId = try XCTUnwrap(cardFirst.seriesGroupId)
        XCTAssertTrue(store.transactions.filter { $0.seriesGroupId == cardGroupId }.isEmpty)
        XCTAssertEqual(store.usedLimit(for: card.id), 0.0, accuracy: 0.01)
    }
}
