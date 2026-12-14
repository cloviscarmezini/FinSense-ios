// Sources/FinSense/Services/CloudSyncService.swift
import Foundation
import Combine
import CryptoKit
import Network
import SwiftUI
import UIKit

@MainActor
public final class CloudSyncService: ObservableObject {
    @Published public var syncStatus: SyncStatus = .disabled
    @Published public var isSyncing: Bool = false
    @Published public var pendingMutationsCount: Int = 0
    @Published public var lastSyncDate: Date? = nil
    @Published public var hasRemoteUpdates: Bool = false
    @Published public var remoteLatestRevision: Int64 = 0

    @AppStorage("cloud_sync_enabled") public var isEnabled: Bool = false {
        didSet {
            if !isEnabled {
                hasRemoteUpdates = false
                lastStatusETag = nil
            }
            evaluateInitialStatus()
            updateRemoteStatusPollingSchedule()
            if isEnabled {
                checkRemoteUpdatesIfNeeded(force: true)
            }
        }
    }
    public var baseURLString: String {
        AppConfiguration.shared.apiBaseURL
    }
    @AppStorage("cloud_sync_client_id") public var clientId: String = UUID().uuidString
    @AppStorage("cloud_sync_last_revision") public var lastServerRevision: Int = 0 {
        didSet {
            if oldValue != lastServerRevision {
                lastStatusETag = nil
            }
        }
    }
    @AppStorage("cloud_sync_last_user_id") public var lastSyncedUserId: String = ""
    @AppStorage("cloud_sync_initial_seeded") private var hasSeededInitialData: Bool = false

    public var canSync: Bool {
        isEnabled && (authService?.isAuthenticated ?? false)
    }

    private var outboxQueue: [LocalSyncMutation] = []
    private let outboxFileURL: URL
    private let fingerprintsFileURL: URL
    private var lastSyncedFingerprints: [String: String] = [:]
    private let outboxPersistenceQueue = DispatchQueue(label: "br.com.finsense.ios.outboxPersistence", qos: .utility)
    private static let payloadEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
    private static let isoFormatter = ISO8601DateFormatter()
    private var debounceTimer: AnyCancellable? = nil
    private var statusPollingTimer: AnyCancellable? = nil
    private var isCheckingRemoteStatus: Bool = false
    private var lastRemoteCheckAt: Date = .distantPast
    private var lastStatusETag: String? = nil
    private var consecutiveStatusCheckFailures: Int = 0
    private var isAppForeground: Bool = true
    private let networkMonitor = NWPathMonitor()
    private var isNetworkAvailable: Bool = true
    private var authCancellable: AnyCancellable? = nil

    public weak var store: FinancialDataStore?
    public weak var authService: AuthService? {
        didSet {
            guard authService !== oldValue else { return }
            authCancellable?.cancel()
            authCancellable = authService?.$isAuthenticated
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] isAuth in
                    guard let self else { return }
                    self.handleAuthChange(isAuth: isAuth)
                }
            evaluateInitialStatus()
        }
    }

    private func handleAuthChange(isAuth: Bool) {
        if isAuth {
            let currentUserId = authService?.currentUser?.id.uuidString ?? ""
            if !currentUserId.isEmpty && currentUserId != lastSyncedUserId {
                lastSyncedUserId = currentUserId
                lastServerRevision = 0
                hasRemoteUpdates = false
                remoteLatestRevision = 0
                lastStatusETag = nil
                outboxQueue.removeAll()
                saveOutboxQueue()
            }
            evaluateInitialStatus()
            updateRemoteStatusPollingSchedule()
            checkRemoteUpdatesIfNeeded(force: true)
        } else {
            lastSyncedUserId = ""
            hasRemoteUpdates = false
            remoteLatestRevision = 0
            lastStatusETag = nil
            evaluateInitialStatus()
            updateRemoteStatusPollingSchedule()
        }
    }

    public func resetSyncState() {
        lastServerRevision = 0
        lastSyncDate = nil
        hasRemoteUpdates = false
        remoteLatestRevision = 0
        lastStatusETag = nil
        outboxQueue.removeAll()
        saveOutboxQueue()
        lastSyncedFingerprints.removeAll()
        saveFingerprints()
        pendingMutationsCount = 0
        evaluateInitialStatus()
    }

    private func fingerprintKey(_ entityName: String, _ entityId: UUID) -> String {
        "\(entityName):\(entityId.uuidString.lowercased())"
    }

    private func canonicalPayloadFingerprint(_ payloadJSON: String) -> String? {
        guard let data = payloadJSON.data(using: .utf8),
              var obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        obj.removeValue(forKey: "updated_at")
        obj.removeValue(forKey: "updatedAt")
        obj.removeValue(forKey: "created_at")
        obj.removeValue(forKey: "createdAt")
        let keysToStripNull = obj.keys.filter { obj[$0] is NSNull }
        for k in keysToStripNull { obj.removeValue(forKey: k) }

        guard let canonicalData = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else {
            return nil
        }
        let digest = SHA256.hash(data: canonicalData)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func loadFingerprints() {
        guard let data = try? Data(contentsOf: fingerprintsFileURL),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else { return }
        lastSyncedFingerprints = dict
    }

    private func saveFingerprints() {
        let targetURL = fingerprintsFileURL
        let snapshot = lastSyncedFingerprints
        outboxPersistenceQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: targetURL, options: .atomic)
        }
    }

    private func entityDependencyPriority(_ entityName: String, operation: SyncOperation) -> Int {
        if operation == .delete {
            switch entityName {
            case "financial_transactions", "amortization_plans", "reconciliation_rules", "asset_items": return 1
            case "credit_card_invoices", "category_provisions", "category_quota_rules", "sinking_funds": return 2
            case "credit_cards", "credit_contracts", "investment_items", "debt_items": return 3
            default: return 4
            }
        }
        switch entityName {
        case "financial_profiles": return 0
        case "bank_accounts", "categories": return 1
        case "credit_cards": return 2
        case "credit_contracts", "investment_items", "debt_items": return 3
        case "credit_card_invoices", "amortization_plans", "category_provisions", "category_quota_rules", "sinking_funds": return 4
        case "financial_transactions": return 6
        default: return 5
        }
    }

    private func sortOutboxByDependency() {
        outboxQueue.sort { a, b in
            let pa = entityDependencyPriority(a.entityName, operation: a.operation)
            let pb = entityDependencyPriority(b.entityName, operation: b.operation)
            if pa != pb { return pa < pb }
            return a.updatedAt < b.updatedAt
        }
    }

    public func resetCloudData(targets: [String]? = nil) async throws {
        let token = authService?.accessToken ?? BackendAPIClient.shared.bearerToken
        try await BackendAPIClient.shared.resetCloudData(baseURL: baseURLString, targets: targets, token: token)
        await MainActor.run {
            self.resetSyncState()
        }
    }

    private func enqueueMutation(_ mutation: LocalSyncMutation) {
        if let existingIndex = outboxQueue.firstIndex(where: { $0.entityName == mutation.entityName && $0.entityId == mutation.entityId }) {
            outboxQueue[existingIndex] = mutation
        } else {
            outboxQueue.append(mutation)
        }
    }

    public init(store: FinancialDataStore? = nil, authService: AuthService? = nil) {
        self.store = store
        self.authService = authService
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.outboxFileURL = docs.appendingPathComponent("sync_outbox_queue.json")
        self.fingerprintsFileURL = docs.appendingPathComponent("sync_fingerprints.json")
        
        loadFingerprints()
        loadOutboxQueue()
        startNetworkMonitoring()
        evaluateInitialStatus()
    }

    public func evaluateInitialStatus() {
        if !isEnabled || !(authService?.isAuthenticated ?? false) {
            if syncStatus != .disabled { syncStatus = .disabled }
        } else if !outboxQueue.isEmpty {
            let reason = hasRemoteUpdates ? "Alterações locais e na nuvem" : "Alterações pendentes"
            let next: SyncStatus = .outOfSync(pendingCount: outboxQueue.count, reason: reason)
            if syncStatus != next { syncStatus = next }
        } else if hasRemoteUpdates {
            let next: SyncStatus = .remoteUpdatesAvailable(latestRevision: max(remoteLatestRevision, Int64(lastServerRevision)))
            if syncStatus != next { syncStatus = next }
        } else if let last = lastSyncDate {
            let next: SyncStatus = .synced(lastSync: last)
            if syncStatus != next { syncStatus = next }
        } else {
            syncStatus = .synced(lastSync: Date())
        }
    }

    public func setAppActive(_ isActive: Bool) {
        guard isAppForeground != isActive else {
            if isActive {
                checkRemoteUpdatesIfNeeded(force: false)
            }
            return
        }
        isAppForeground = isActive
        updateRemoteStatusPollingSchedule()
        if isActive {
            // Pequeno atraso para não competir com a animação inicial da UI ao voltar ao primeiro plano
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 400_000_000)
                await MainActor.run {
                    self?.checkRemoteUpdatesIfNeeded(force: false)
                }
            }
        }
    }

    private func currentPollingInterval() -> TimeInterval {
        let exponent = min(2, consecutiveStatusCheckFailures)
        return min(180.0, 45.0 * pow(2.0, Double(exponent)))
    }

    private func updateRemoteStatusPollingSchedule() {
        statusPollingTimer?.cancel()
        statusPollingTimer = nil

        guard canSync, isAppForeground, isNetworkAvailable else { return }
        let interval = currentPollingInterval()
        statusPollingTimer = Timer.publish(every: interval, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                self?.checkRemoteUpdatesIfNeeded(force: false)
            }
    }

    public func checkRemoteUpdatesIfNeeded(force: Bool = false) {
        guard canSync, isNetworkAvailable, !isSyncing, !isCheckingRemoteStatus else { return }
        if !force && Date().timeIntervalSince(lastRemoteCheckAt) < 12.0 {
            return
        }

        isCheckingRemoteStatus = true
        lastRemoteCheckAt = Date()
        let baseURL = baseURLString
        let currentClientId = clientId
        let sinceRev = Int64(lastServerRevision)
        let currentETag = lastStatusETag

        Task { [weak self] in
            guard let self else { return }
            let token = await self.authService?.ensureFreshToken(baseURL: baseURL) ?? self.authService?.accessToken
            do {
                let result = try await BackendAPIClient.shared.fetchSyncStatus(
                    baseURL: baseURL,
                    clientId: currentClientId,
                    sinceRevision: sinceRev,
                    ifNoneMatch: currentETag,
                    token: token
                )
                await MainActor.run {
                    self.isCheckingRemoteStatus = false
                    let hadFailures = self.consecutiveStatusCheckFailures > 0
                    self.consecutiveStatusCheckFailures = 0
                    if let etag = result.etag {
                        self.lastStatusETag = etag
                    }
                    if !result.notModified, let status = result.status {
                        self.applyRemoteStatusCheckResult(status)
                    }
                    if hadFailures {
                        self.updateRemoteStatusPollingSchedule()
                    }
                }
            } catch let err as URLError where err.code == .userAuthenticationRequired {
                await MainActor.run {
                    self.isCheckingRemoteStatus = false
                    self.syncStatus = .authError(message: "Sessão expirada. Faça login novamente.")
                }
            } catch {
                await MainActor.run {
                    self.isCheckingRemoteStatus = false
                    self.consecutiveStatusCheckFailures = min(self.consecutiveStatusCheckFailures + 1, 4)
                    self.updateRemoteStatusPollingSchedule()
                }
            }
        }
    }

    public func applyRemoteStatusCheckResult(_ result: CloudSyncStatusResponseDTO) {
        let remoteDetected = result.hasChanges || result.serverReset
        if remoteLatestRevision != result.latestRevision {
            remoteLatestRevision = result.latestRevision
        }
        if hasRemoteUpdates != remoteDetected {
            hasRemoteUpdates = remoteDetected
        }
        guard !isSyncing else { return }
        evaluateInitialStatus()
    }

    private func startNetworkMonitoring() {
        networkMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                self.isNetworkAvailable = (path.status == .satisfied)
                self.updateRemoteStatusPollingSchedule()
                let isAuth = self.authService?.isAuthenticated ?? false
                if self.isNetworkAvailable && self.isEnabled && isAuth {
                    self.checkRemoteUpdatesIfNeeded(force: false)
                } else if !self.isNetworkAvailable && self.isEnabled && isAuth {
                    self.syncStatus = .outOfSync(
                        pendingCount: self.outboxQueue.count,
                        reason: "Sem conexão com a internet"
                    )
                }
            }
        }
        let queue = DispatchQueue(label: "br.com.finsense.ios.syncNetworkMonitor")
        networkMonitor.start(queue: queue)
    }

    /// Verifica apenas metadados leves na nuvem ao abrir o app para atualizar o indicador visual,
    /// mantendo a sincronização completa sob demanda do usuário.
    public func syncOnAppEntry() {
        evaluateInitialStatus()
        checkRemoteUpdatesIfNeeded(force: false)
    }

    public func recordLocalMutation<T: Codable>(
        entityName: String,
        entityId: UUID,
        operation: SyncOperation,
        entity: T? = nil
    ) {
        guard isEnabled else { return }

        let key = fingerprintKey(entityName, entityId)

        if operation == .delete {
            if let existing = outboxQueue.first(where: { $0.entityName == entityName && $0.entityId == entityId }),
               existing.isLocalOnlyCreation == true {
                outboxQueue.removeAll { $0.entityName == entityName && $0.entityId == entityId }
                saveOutboxQueue()
                pendingMutationsCount = outboxQueue.count
                evaluateInitialStatus()
                return
            }
        }

        let payloadJSON: String? = {
            guard let entity, operation != .delete else { return nil }
            guard let data = try? Self.payloadEncoder.encode(entity),
                  let str = String(data: data, encoding: .utf8) else { return nil }
            return str
        }()

        if operation != .delete,
           let payloadJSON,
           let newFP = canonicalPayloadFingerprint(payloadJSON),
           let syncedFP = lastSyncedFingerprints[key],
           newFP == syncedFP {
            outboxQueue.removeAll { $0.entityName == entityName && $0.entityId == entityId }
            saveOutboxQueue()
            pendingMutationsCount = outboxQueue.count
            evaluateInitialStatus()
            return
        }

        let existingLocalOnly = outboxQueue.first(where: { $0.entityName == entityName && $0.entityId == entityId })?.isLocalOnlyCreation ?? false
        let isLocalOnly = operation != .delete && (operation == .insert || existingLocalOnly)

        let mutation = LocalSyncMutation(
            entityName: entityName,
            entityId: entityId,
            operation: operation,
            updatedAt: Date(),
            payloadJSON: payloadJSON,
            isLocalOnlyCreation: isLocalOnly ? true : nil
        )

        enqueueMutation(mutation)
        saveOutboxQueue()
        pendingMutationsCount = outboxQueue.count
        syncStatus = .outOfSync(pendingCount: outboxQueue.count, reason: "Alterações pendentes")
    }

    public func recordLocalMutation(
        entityName: String,
        entityId: UUID,
        operation: SyncOperation
    ) {
        recordLocalMutation(entityName: entityName, entityId: entityId, operation: operation, entity: Optional<String>.none)
    }

    public func scheduleSync(delaySeconds: Double) {
        // Sincronização automática desativada: apenas manual pelas Configurações ou pull-to-refresh no Dashboard.
    }

    public func performSync() {
        Task {
            await performManualSync()
        }
    }

    public func performManualSync() async {
        let isAuth = authService?.isAuthenticated ?? false
        guard isEnabled, isAuth else {
            syncStatus = .disabled
            return
        }
        guard isNetworkAvailable else {
            syncStatus = .outOfSync(pendingCount: outboxQueue.count, reason: "Sem internet")
            return
        }
        guard !isSyncing else { return }

        isSyncing = true
        syncStatus = .syncing
        await executeSyncPushPull()
        isSyncing = false
    }

    private func executeSyncPushPull(hasRetriedAuth: Bool = false) async {
        guard let store else { return }

        var currentBatchSize = 250
        var consecutiveShrinkRetries = 0
        var remainingBatches = max(120, (outboxQueue.count / 50) + 20)
        while remainingBatches > 0 {
            remainingBatches -= 1

            let isLocalEmpty = store.transactions.isEmpty && store.accounts.isEmpty && store.categories.isEmpty && store.contracts.isEmpty && store.investments.isEmpty && store.debts.isEmpty
            let effectiveSinceRevision: Int64 = isLocalEmpty ? 0 : Int64(lastServerRevision)

            sortOutboxByDependency()
            let batchToSend = Array(outboxQueue.prefix(currentBatchSize))
            let currentBatchCount = batchToSend.count
            let payload = SyncPushPullRequest(
                clientId: clientId,
                sinceRevision: effectiveSinceRevision,
                mutations: batchToSend.map { mut in
                    SyncMutationDTO(
                        mutationId: mut.id,
                        entityName: mut.entityName,
                        entityId: mut.entityId,
                        operation: mut.operation.rawValue,
                        updatedAt: Self.isoFormatter.string(from: mut.updatedAt),
                        payload: mut.payloadJSON.flatMap { try? JSONDecoder().decode([String: AnyCodableValue].self, from: Data($0.utf8)) }
                    )
                }
            )

            // Garante token renovado antes da sincronização
            let currentToken = await authService?.ensureFreshToken(baseURL: baseURLString) ?? authService?.accessToken

            do {
                let response = try await BackendAPIClient.shared.pushPull(
                    baseURL: baseURLString,
                    requestPayload: payload,
                    token: currentToken
                )

                let ackIds = response.acknowledgedMutationIds
                let processedSet: Set<UUID> = Set(ackIds)
                for mut in batchToSend where processedSet.contains(mut.id) {
                    let key = fingerprintKey(mut.entityName, mut.entityId)
                    if mut.operation == .delete {
                        lastSyncedFingerprints.removeValue(forKey: key)
                    } else if let json = mut.payloadJSON, let fp = canonicalPayloadFingerprint(json) {
                        lastSyncedFingerprints[key] = fp
                    }
                }
                saveFingerprints()

                let previousOutboxCount = outboxQueue.count
                outboxQueue.removeAll { (item: LocalSyncMutation) in processedSet.contains(item.id) }
                saveOutboxQueue()
                pendingMutationsCount = outboxQueue.count

                if let deltas = response.deltas {
                    applyDeltasToStore(deltas, tombstones: response.tombstones ?? [], into: store)
                }
                if let changes = response.serverChanges, !changes.isEmpty {
                    applyServerChanges(changes, into: store)
                }
                reconcileCanceledRecurringSeries(in: store)

                let serverIsEmpty = response.latestRevision == 0 && (response.serverChanges?.isEmpty ?? true) && (response.deltas?.isEmpty ?? true)
                let hasLocalData = !store.transactions.isEmpty || !store.accounts.isEmpty || !store.categories.isEmpty || !store.contracts.isEmpty || !store.investments.isEmpty || !store.debts.isEmpty || !store.provisions.isEmpty || !store.categoryQuotas.isEmpty

                if serverIsEmpty && hasLocalData && outboxQueue.isEmpty && lastServerRevision == 0 && !hasSeededInitialData {
                    print("⚡️ [FinSense-iOS] Servidor vazio detectado com dados locais: realizando auto-seed de envio inicial...")
                    hasSeededInitialData = true
                    enqueueAllLocalData()
                }

                lastServerRevision = Int(response.latestRevision)
                consecutiveShrinkRetries = 0
                let now = Date()
                lastSyncDate = now
                hasRemoteUpdates = false
                remoteLatestRevision = response.latestRevision
                lastStatusETag = nil

                if outboxQueue.isEmpty && !(response.hasMore ?? false) {
                    syncStatus = .synced(lastSync: now)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    break
                } else if outboxQueue.count < previousOutboxCount || (response.hasMore ?? false) {
                    // Houve redução na fila ou há mais páginas no servidor: continua
                    continue
                } else {
                    syncStatus = .outOfSync(pendingCount: outboxQueue.count, reason: "Alterações pendentes")
                    break
                }
            } catch let err as URLError where err.code == .userAuthenticationRequired {
                if !hasRetriedAuth, let auth = authService, await auth.renewTokens(baseURL: baseURLString) {
                    print("⚡️ [CloudSyncService] Token renovado após 401. Tentando novamente...")
                    await executeSyncPushPull(hasRetriedAuth: true)
                    return
                } else {
                    syncStatus = .authError(message: "Sessão expirada. Faça login novamente.")
                    break
                }
            } catch {
                let nsErr = error as NSError
                let isBatchReducible = currentBatchCount > 50 && consecutiveShrinkRetries < 3 && (
                    (error as? URLError)?.code == .timedOut ||
                    (error as? URLError)?.code == .networkConnectionLost ||
                    nsErr.code == 413 || nsErr.code == 502 || nsErr.code == 503 || nsErr.code == 504
                )
                if isBatchReducible {
                    currentBatchSize = max(50, currentBatchSize / 2)
                    consecutiveShrinkRetries += 1
                    continue
                }
                syncStatus = .outOfSync(pendingCount: outboxQueue.count, reason: "Servidor indisponível")
                break
            }
        }
    }

    public func enqueueAllLocalData() {
        guard let store else { return }

        let accounts = store.accounts
        let profiles = store.profiles
        let creditCards = store.creditCards
        let creditCardInvoices = store.creditCardInvoices
        let categories = store.categories
        let contracts = store.contracts
        let plans = store.amortizationPlans
        let investments = store.investments
        let debts = store.debts
        let provisions = store.provisions
        let quotas = store.categoryQuotas
        let transactions = store.transactions

        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601

        var allMutations: [LocalSyncMutation] = []

        func addItems<T: Codable>(items: [T], entityName: String, idKeyPath: KeyPath<T, UUID>) {
            for item in items {
                let entityId = item[keyPath: idKeyPath]
                let payloadJSON: String? = {
                    guard let data = try? encoder.encode(item) else { return nil }
                    return String(data: data, encoding: .utf8)
                }()
                let mutation = LocalSyncMutation(
                    entityName: entityName,
                    entityId: entityId,
                    operation: .upsert,
                    updatedAt: Date(),
                    payloadJSON: payloadJSON
                )
                allMutations.append(mutation)
            }
        }

        // Enqueue in strict dependency order:
        addItems(items: profiles, entityName: "financial_profiles", idKeyPath: \.id)
        addItems(items: accounts, entityName: "bank_accounts", idKeyPath: \.id)
        addItems(items: creditCards, entityName: "credit_cards", idKeyPath: \.id)
        addItems(items: creditCardInvoices, entityName: "credit_card_invoices", idKeyPath: \.id)
        addItems(items: categories, entityName: "categories", idKeyPath: \.id)
        addItems(items: contracts, entityName: "credit_contracts", idKeyPath: \.id)
        addItems(items: plans, entityName: "amortization_plans", idKeyPath: \.id)
        addItems(items: investments, entityName: "investment_items", idKeyPath: \.id)
        addItems(items: debts, entityName: "debt_items", idKeyPath: \.id)
        addItems(items: provisions, entityName: "category_provisions", idKeyPath: \.id)
        addItems(items: quotas, entityName: "category_quota_rules", idKeyPath: \.id)
        addItems(items: transactions, entityName: "financial_transactions", idKeyPath: \.id)

        for mutation in allMutations {
            enqueueMutation(mutation)
        }
        saveOutboxQueue()
        pendingMutationsCount = outboxQueue.count
    }

    private func applyServerChanges(_ changes: [SyncMutationDTO], into store: FinancialDataStore) {
        let decoder = BackendAPIClient.makeFlexibleDateDecoder()

        for change in changes {
            let changeDate: Date = {
                let f = ISO8601DateFormatter()
                if let d = f.date(from: change.updatedAt) { return d }
                return Date.distantPast
            }()

            // LWW: If local outbox has a pending mutation for this entity that is newer, retain local state
            if let pending = outboxQueue.first(where: { $0.entityId == change.entityId }) {
                if pending.updatedAt >= changeDate {
                    continue
                }
            }

            if change.operation == "DELETE" {
                switch change.entityName {
                case "financial_profiles": store.profiles.removeAll { $0.id == change.entityId }
                case "financial_transactions": store.transactions.removeAll { $0.id == change.entityId }
                case "bank_accounts": store.accounts.removeAll { $0.id == change.entityId }
                case "credit_cards": store.creditCards.removeAll { $0.id == change.entityId }
                case "credit_card_invoices": store.creditCardInvoices.removeAll { $0.id == change.entityId }
                case "categories": store.categories.removeAll { $0.id == change.entityId }
                case "investment_items": store.investments.removeAll { $0.id == change.entityId }
                case "debt_items": store.debts.removeAll { $0.id == change.entityId }
                case "credit_contracts": store.contracts.removeAll { $0.id == change.entityId }
                case "amortization_plans": store.amortizationPlans.removeAll { $0.id == change.entityId }
                case "category_provisions": store.provisions.removeAll { $0.id == change.entityId }
                case "category_quota_rules": store.categoryQuotas.removeAll { $0.id == change.entityId }
                default: break
                }
            } else if let dataMap = change.data ?? change.payload,
                      let rawData = try? JSONEncoder().encode(dataMap) {
                switch change.entityName {
                case "financial_profiles":
                    if let item = try? decoder.decode(FinancialProfile.self, from: rawData) {
                        mergeSyncedProfile(item, into: store)
                    }
                case "financial_transactions":
                    if let item = try? decoder.decode(FinancialTransaction.self, from: rawData) {
                        if let idx = store.transactions.firstIndex(where: { $0.id == item.id }) { store.transactions[idx] = item }
                        else { store.transactions.append(item) }
                    }
                case "bank_accounts":
                    if let item = try? decoder.decode(BankAccount.self, from: rawData) {
                        if let idx = store.accounts.firstIndex(where: { $0.id == item.id }) { store.accounts[idx] = item }
                        else { store.accounts.append(item) }
                    }
                case "credit_cards":
                    if let item = try? decoder.decode(CreditCard.self, from: rawData) {
                        if let idx = store.creditCards.firstIndex(where: { $0.id == item.id }) { store.creditCards[idx] = item }
                        else { store.creditCards.append(item) }
                    }
                case "credit_card_invoices":
                    if let item = try? decoder.decode(CreditCardInvoice.self, from: rawData) {
                        if let idx = store.creditCardInvoices.firstIndex(where: { $0.id == item.id }) { store.creditCardInvoices[idx] = item }
                        else { store.creditCardInvoices.append(item) }
                    }
                case "categories":
                    if let item = try? decoder.decode(CategoryItem.self, from: rawData) {
                        if let idx = store.categories.firstIndex(where: { $0.id == item.id }) { store.categories[idx] = item }
                        else { store.categories.append(item) }
                    }
                case "investment_items":
                    if let item = try? decoder.decode(InvestmentItem.self, from: rawData) {
                        if let idx = store.investments.firstIndex(where: { $0.id == item.id }) { store.investments[idx] = item }
                        else { store.investments.append(item) }
                    }
                case "debt_items":
                    if let item = try? decoder.decode(DebtItem.self, from: rawData) {
                        if let idx = store.debts.firstIndex(where: { $0.id == item.id }) { store.debts[idx] = item }
                        else { store.debts.append(item) }
                    }
                case "credit_contracts":
                    if let item = try? decoder.decode(CreditContract.self, from: rawData) {
                        if let idx = store.contracts.firstIndex(where: { $0.id == item.id }) { store.contracts[idx] = item }
                        else { store.contracts.append(item) }
                    }
                case "amortization_plans":
                    if let item = try? decoder.decode(AmortizationPlan.self, from: rawData) {
                        if let idx = store.amortizationPlans.firstIndex(where: { $0.id == item.id }) { store.amortizationPlans[idx] = item }
                        else { store.amortizationPlans.append(item) }
                        store.syncPlannedAmortizationTransactions(for: item.contractId, saveAfter: false)
                    }
                case "category_provisions":
                    if let item = try? decoder.decode(CategoryProvision.self, from: rawData) {
                        if let idx = store.provisions.firstIndex(where: { $0.id == item.id }) { store.provisions[idx] = item }
                        else { store.provisions.append(item) }
                    }
                case "category_quota_rules":
                    if let item = try? decoder.decode(CategoryQuotaRule.self, from: rawData) {
                        if let idx = store.categoryQuotas.firstIndex(where: { $0.id == item.id }) { store.categoryQuotas[idx] = item }
                        else { store.categoryQuotas.append(item) }
                    }
                default: break
                }
            }
        }
        _ = store.migrateLegacyDataToMainProfileIfNeeded()
        store.saveToDisk()
        store.objectWillChange.send()
    }

    private func reconcileCanceledRecurringSeries(in store: FinancialDataStore) {
        let canceledByGroup = Dictionary(grouping: store.transactions.filter { $0.seriesGroupId != nil && $0.isCanceledRecurringSeries == true }) { $0.seriesGroupId! }
        guard !canceledByGroup.isEmpty else { return }

        var maxCanceledDateByGroup: [UUID: Date] = [:]
        for (groupId, items) in canceledByGroup {
            if let maxD = items.map(\.date).max() {
                maxCanceledDateByGroup[groupId] = maxD
            }
        }

        let prevCount = store.transactions.count
        store.transactions.removeAll { tx in
            guard let groupId = tx.seriesGroupId,
                  let maxDate = maxCanceledDateByGroup[groupId] else { return false }
            return !tx.isPaid && tx.isCanceledRecurringSeries != true && tx.date > maxDate
        }
        for idx in store.transactions.indices {
            if let groupId = store.transactions[idx].seriesGroupId, maxCanceledDateByGroup[groupId] != nil {
                store.transactions[idx].isCanceledRecurringSeries = true
            }
        }
        if store.transactions.count != prevCount {
            store.saveToDisk()
        }
    }

    private func applyDeltasToStore(
        _ deltas: SyncDeltasContainerDTO,
        tombstones: [SyncTombstoneDTO],
        into store: FinancialDataStore
    ) {
        for tomb in tombstones {
            let tombDate = ISO8601DateFormatter().date(from: tomb.deletedAt) ?? Date.distantPast
            if let pending = outboxQueue.first(where: { $0.entityId == tomb.entityId }) {
                if pending.updatedAt >= tombDate && pending.operation != .delete {
                    continue
                }
            }

            switch tomb.entityName {
            case "financial_profiles": store.profiles.removeAll { $0.id == tomb.entityId }
            case "financial_transactions": store.transactions.removeAll { $0.id == tomb.entityId }
            case "bank_accounts": store.accounts.removeAll { $0.id == tomb.entityId }
            case "credit_cards": store.creditCards.removeAll { $0.id == tomb.entityId }
            case "credit_card_invoices": store.creditCardInvoices.removeAll { $0.id == tomb.entityId }
            case "categories": store.categories.removeAll { $0.id == tomb.entityId }
            case "investment_items": store.investments.removeAll { $0.id == tomb.entityId }
            case "debt_items": store.debts.removeAll { $0.id == tomb.entityId }
            case "credit_contracts": store.contracts.removeAll { $0.id == tomb.entityId }
            case "amortization_plans": store.amortizationPlans.removeAll { $0.id == tomb.entityId }
            case "category_provisions": store.provisions.removeAll { $0.id == tomb.entityId }
            case "category_quota_rules": store.categoryQuotas.removeAll { $0.id == tomb.entityId }
            default: break
            }
        }

        if let profiles = deltas.financialProfiles {
            for item in profiles {
                if outboxQueue.contains(where: { $0.entityId == item.id }) { continue }
                mergeSyncedProfile(item, into: store)
            }
        }
        if let txs = deltas.financialTransactions {
            for item in txs {
                if outboxQueue.contains(where: { $0.entityId == item.id }) { continue }
                if let idx = store.transactions.firstIndex(where: { $0.id == item.id }) {
                    store.transactions[idx] = item
                } else {
                    store.transactions.append(item)
                }
            }
        }
        if let accs = deltas.bankAccounts {
            for item in accs {
                if outboxQueue.contains(where: { $0.entityId == item.id }) { continue }
                if let idx = store.accounts.firstIndex(where: { $0.id == item.id }) {
                    store.accounts[idx] = item
                } else {
                    store.accounts.append(item)
                }
            }
        }
        if let cards = deltas.creditCards {
            for item in cards {
                if outboxQueue.contains(where: { $0.entityId == item.id }) { continue }
                if let idx = store.creditCards.firstIndex(where: { $0.id == item.id }) {
                    store.creditCards[idx] = item
                } else {
                    store.creditCards.append(item)
                }
            }
        }
        if let invoices = deltas.creditCardInvoices {
            for item in invoices {
                if outboxQueue.contains(where: { $0.entityId == item.id }) { continue }
                if let idx = store.creditCardInvoices.firstIndex(where: { $0.id == item.id }) {
                    store.creditCardInvoices[idx] = item
                } else {
                    store.creditCardInvoices.append(item)
                }
            }
        }
        if let cats = deltas.categories {
            for item in cats {
                if outboxQueue.contains(where: { $0.entityId == item.id }) { continue }
                if let idx = store.categories.firstIndex(where: { $0.id == item.id }) {
                    store.categories[idx] = item
                } else {
                    store.categories.append(item)
                }
            }
        }
        if let invs = deltas.investmentItems {
            for item in invs {
                if outboxQueue.contains(where: { $0.entityId == item.id }) { continue }
                if let idx = store.investments.firstIndex(where: { $0.id == item.id }) {
                    store.investments[idx] = item
                } else {
                    store.investments.append(item)
                }
            }
        }
        if let debts = deltas.debtItems {
            for item in debts {
                if outboxQueue.contains(where: { $0.entityId == item.id }) { continue }
                if let idx = store.debts.firstIndex(where: { $0.id == item.id }) {
                    store.debts[idx] = item
                } else {
                    store.debts.append(item)
                }
            }
        }
        if let contracts = deltas.creditContracts {
            for item in contracts {
                if outboxQueue.contains(where: { $0.entityId == item.id }) { continue }
                if let idx = store.contracts.firstIndex(where: { $0.id == item.id }) {
                    store.contracts[idx] = item
                } else {
                    store.contracts.append(item)
                }
            }
        }
        if let plans = deltas.amortizationPlans {
            for item in plans {
                if outboxQueue.contains(where: { $0.entityId == item.id }) { continue }
                if let idx = store.amortizationPlans.firstIndex(where: { $0.id == item.id }) {
                    store.amortizationPlans[idx] = item
                } else {
                    store.amortizationPlans.append(item)
                }
                store.syncPlannedAmortizationTransactions(for: item.contractId, saveAfter: false)
            }
        }
        if let provisions = deltas.categoryProvisions {
            for item in provisions {
                if outboxQueue.contains(where: { $0.entityId == item.id }) { continue }
                if let idx = store.provisions.firstIndex(where: { $0.id == item.id }) {
                    store.provisions[idx] = item
                } else {
                    store.provisions.append(item)
                }
            }
        }
        if let quotas = deltas.categoryQuotaRules {
            for item in quotas {
                if outboxQueue.contains(where: { $0.entityId == item.id }) { continue }
                if let idx = store.categoryQuotas.firstIndex(where: { $0.id == item.id }) {
                    store.categoryQuotas[idx] = item
                } else {
                    store.categoryQuotas.append(item)
                }
            }
        }

        _ = store.migrateLegacyDataToMainProfileIfNeeded()
        store.saveToDisk()
        store.objectWillChange.send()
    }

    private func mergeSyncedProfile(_ item: FinancialProfile, into store: FinancialDataStore) {
        if let idx = store.profiles.firstIndex(where: { $0.id == item.id }) {
            store.profiles[idx] = item
            return
        }
        if item.isMain, let localMainIdx = store.profiles.firstIndex(where: { $0.isMain }) {
            let oldMainId = store.profiles[localMainIdx].id
            store.profiles[localMainIdx] = item
            for i in store.accounts.indices where store.accounts[i].profileId == oldMainId {
                store.accounts[i].profileId = item.id
            }
            for i in store.transactions.indices {
                if store.transactions[i].profileId == oldMainId { store.transactions[i].profileId = item.id }
                if store.transactions[i].targetProfileId == oldMainId { store.transactions[i].targetProfileId = item.id }
            }
            for i in store.provisions.indices where store.provisions[i].profileId == oldMainId {
                store.provisions[i].profileId = item.id
            }
            for i in store.categoryQuotas.indices where store.categoryQuotas[i].profileId == oldMainId {
                store.categoryQuotas[i].profileId = item.id
            }
            if store.activeProfileId == oldMainId {
                store.activeProfileId = item.id
            }
            return
        }
        store.profiles.append(item)
    }

    private func saveOutboxQueue() {
        let snapshot = outboxQueue
        let targetURL = outboxFileURL
        outboxPersistenceQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: targetURL, options: .atomic)
        }
    }

    private func loadOutboxQueue() {
        guard let data = try? Data(contentsOf: outboxFileURL),
              let decoded = try? JSONDecoder().decode([LocalSyncMutation].self, from: data) else {
            self.outboxQueue = []
            return
        }
        self.outboxQueue = decoded
        self.pendingMutationsCount = decoded.count
    }

    public func queueEntireDatabaseForUpload(store: FinancialDataStore) {
        for profile in store.profiles {
            recordLocalMutation(entityName: "financial_profiles", entityId: profile.id, operation: .upsert, entity: profile)
        }
        for acc in store.accounts {
            recordLocalMutation(entityName: "bank_accounts", entityId: acc.id, operation: .upsert, entity: acc)
        }
        for cat in store.categories {
            recordLocalMutation(entityName: "categories", entityId: cat.id, operation: .upsert, entity: cat)
        }
        for inv in store.investments {
            recordLocalMutation(entityName: "investment_items", entityId: inv.id, operation: .upsert, entity: inv)
        }
        for debt in store.debts {
            recordLocalMutation(entityName: "debt_items", entityId: debt.id, operation: .upsert, entity: debt)
        }
        for contract in store.contracts {
            recordLocalMutation(entityName: "credit_contracts", entityId: contract.id, operation: .upsert, entity: contract)
        }
        for plan in store.amortizationPlans {
            recordLocalMutation(entityName: "amortization_plans", entityId: plan.id, operation: .upsert, entity: plan)
        }
        for prov in store.provisions {
            recordLocalMutation(entityName: "category_provisions", entityId: prov.id, operation: .upsert, entity: prov)
        }
        for quota in store.categoryQuotas {
            recordLocalMutation(entityName: "category_quota_rules", entityId: quota.id, operation: .upsert, entity: quota)
        }
        for tx in store.transactions {
            recordLocalMutation(entityName: "financial_transactions", entityId: tx.id, operation: .upsert, entity: tx)
        }
    }
}
