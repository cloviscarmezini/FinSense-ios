// Sources/FinSense/Views/Settings/SettingsMainView.swift
import SwiftUI

public struct SettingsMainView: View {
    @ObservedObject var store: FinancialDataStore
    @ObservedObject var syncService: CloudSyncService
    @ObservedObject var authService: AuthService

    @State private var isAuthSheetPresented: Bool = false
    @State private var isLogoutConfirmationPresented: Bool = false
    @State private var isResetSheetPresented: Bool = false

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

                ScrollView {
                    VStack(spacing: 16) {
                        LiquidNavigationBar(
                            syncService: syncService,
                            title: "Ajustes",
                            subtitle: "Configurações e conectividade"
                        )

                        // MARK: - Seção de Conta / Autenticação
                        if authService.isAuthenticated {
                            authenticatedAccountCard
                        } else {
                            unauthenticatedAccountCard
                        }

                        // MARK: - Sincronização em Nuvem (Apenas visível se autenticado)
                        if authService.isAuthenticated {
                            NavigationLink {
                                CloudSyncSettingsView(syncService: syncService, store: store)
                            } label: {
                                LiquidGlassCard(cornerRadius: 18, padding: 16) {
                                    HStack(spacing: 14) {
                                        ZStack {
                                            Circle()
                                                .fill(Color(hex: "#0284C7").opacity(0.18))
                                                .frame(width: 42, height: 42)
                                            Image(systemName: "icloud.and.arrow.up.fill")
                                                .font(.system(size: 18, weight: .bold))
                                                .foregroundStyle(Color(hex: "#0284C7"))
                                        }

                                        VStack(alignment: .leading, spacing: 3) {
                                            Text("Sincronização em Nuvem")
                                                .font(.system(size: 15, weight: .bold))
                                                .foregroundStyle(Color.primary)
                                            Text(syncService.isEnabled ? "Sincronização ativa • Two-Way Push/Pull" : "Desativada (100% Offline)")
                                                .font(.system(size: 11))
                                                .foregroundStyle(Color.secondary)
                                        }

                                        Spacer()

                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(Color.secondary.opacity(0.7))
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 20)
                        }

                        // MARK: - Perfis Financeiros (Workspaces)
                        NavigationLink {
                            ProfilesManagerView(store: store)
                        } label: {
                            LiquidGlassCard(cornerRadius: 18, padding: 16) {
                                HStack(spacing: 14) {
                                    ZStack {
                                        Circle()
                                            .fill(Color(hex: store.activeProfile?.accentColorHex ?? "#3B82F6").opacity(0.18))
                                            .frame(width: 42, height: 42)
                                        Image(systemName: "person.2.circle.fill")
                                            .font(.system(size: 18, weight: .bold))
                                            .foregroundStyle(Color(hex: store.activeProfile?.accentColorHex ?? "#3B82F6"))
                                    }

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("Perfis Financeiros")
                                            .font(.system(size: 15, weight: .bold))
                                            .foregroundStyle(Color.primary)
                                        Text("\(store.selectableProfiles.count) workspaces • Ativo: \(store.activeProfile?.name ?? "Casa")")
                                            .font(.system(size: 11))
                                            .foregroundStyle(Color.secondary)
                                    }

                                    Spacer()

                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(Color.secondary.opacity(0.7))
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 20)

                        // MARK: - Automação Apple Pay (Atalhos)
                        NavigationLink {
                            ApplePaySetupView(store: store)
                        } label: {
                            LiquidGlassCard(cornerRadius: 18, padding: 16) {
                                HStack(spacing: 14) {
                                    ZStack {
                                        Circle()
                                            .fill(Color(hex: "#10B981").opacity(0.18))
                                            .frame(width: 42, height: 42)
                                        Image(systemName: "wave.3.right.circle.fill")
                                            .font(.system(size: 18, weight: .bold))
                                            .foregroundStyle(Color(hex: "#10B981"))
                                    }

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("Automação Apple Pay")
                                            .font(.system(size: 15, weight: .bold))
                                            .foregroundStyle(Color.primary)
                                        Text("Mapeamento de cartões Wallet e guia App Atalhos")
                                            .font(.system(size: 11))
                                            .foregroundStyle(Color.secondary)
                                    }

                                    Spacer()

                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(Color.secondary.opacity(0.7))
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 20)

                        // MARK: - Privacidade & Visual
                        LiquidGlassCard(cornerRadius: 18, padding: 16) {
                            VStack(spacing: 12) {
                                Toggle(isOn: $store.isHideBalancesEnabled) {
                                    HStack(spacing: 10) {
                                        Image(systemName: "eye.slash.fill")
                                            .foregroundStyle(Color.secondary)
                                        Text("Ocultar Saldos por Padrão")
                                            .font(.system(size: 14, weight: .semibold))
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 20)

                        // MARK: - Gestão da Base de Dados (Recomeçar do Zero)
                        LiquidGlassCard(cornerRadius: 18, padding: 16) {
                            Button {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                isResetSheetPresented = true
                            } label: {
                                HStack(spacing: 14) {
                                    ZStack {
                                        Circle()
                                            .fill(Color(hex: "#EF4444").opacity(0.18))
                                            .frame(width: 42, height: 42)
                                        Image(systemName: "arrow.counterclockwise.circle.fill")
                                            .font(.system(size: 18, weight: .bold))
                                            .foregroundStyle(Color(hex: "#EF4444"))
                                    }

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("Recomeçar do Zero")
                                            .font(.system(size: 15, weight: .bold))
                                            .foregroundStyle(Color(hex: "#EF4444"))
                                        Text("Limpar transações, contas e categorias")
                                            .font(.system(size: 11))
                                            .foregroundStyle(Color.secondary)
                                    }

                                    Spacer()

                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(Color.secondary.opacity(0.7))
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 20)

                        // MARK: - Informações do Aplicativo
                        LiquidGlassCard(cornerRadius: 18, padding: 16) {
                            VStack(spacing: 10) {
                                HStack {
                                    Text("Versão")
                                        .font(.system(size: 13))
                                        .foregroundStyle(Color.secondary)
                                    Spacer()
                                    Text("1.0.0 (Build 1)")
                                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                }

                                Divider().opacity(0.4)

                                HStack {
                                    Text("Status da Aplicação")
                                        .font(.system(size: 13))
                                        .foregroundStyle(Color.secondary)
                                    Spacer()
                                    Text(authService.isAuthenticated ? "Nuvem & IA Ativos" : "100% Local (Offline)")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(authService.isAuthenticated ? Color(hex: "#10B981") : Color(hex: "#F59E0B"))
                                }

                                Divider().opacity(0.4)

                                HStack {
                                    Text("Design System")
                                        .font(.system(size: 13))
                                        .foregroundStyle(Color.secondary)
                                    Spacer()
                                    Text("Modern Liquid Glass")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(Color(hex: "#0284C7"))
                                }

                                Divider().opacity(0.4)

                                HStack {
                                    Text("Arquitetura")
                                        .font(.system(size: 13))
                                        .foregroundStyle(Color.secondary)
                                    Spacer()
                                    Text("Offline-First Snapshot")
                                        .font(.system(size: 13, weight: .semibold))
                                }
                            }
                        }
                        .padding(.horizontal, 20)

                        Color.clear.frame(height: 70)
                    }
                }
            }
            .sheet(isPresented: $isAuthSheetPresented) {
                AuthSheetView(authService: authService, baseURL: syncService.baseURLString) {
                    syncService.evaluateInitialStatus()
                }
            }
            .sheet(isPresented: $isResetSheetPresented) {
                ResetFromScratchIOSSheet(store: store, syncService: syncService, authService: authService)
            }
            .confirmationDialog(
                "Deseja realmente sair da sua conta?",
                isPresented: $isLogoutConfirmationPresented,
                titleVisibility: .visible
            ) {
                Button("Encerrar Sessão", role: .destructive) {
                    Task {
                        await authService.logout(baseURL: syncService.baseURLString)
                    }
                }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("Ao desconectar, o acesso à IA será pausado e os dados permanecerão salvos localmente no seu dispositivo.")
            }
        }
    }

    // MARK: - Cartão para Usuário Não Autenticado
    private var unauthenticatedAccountCard: some View {
        Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            isAuthSheetPresented = true
        } label: {
            LiquidGlassCard(cornerRadius: 18, padding: 16) {
                HStack(spacing: 14) {
                    ZStack {
                        Circle()
                            .fill(LinearGradient(
                                colors: [Color(hex: "#0284C7"), Color(hex: "#38BDF8")],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ))
                            .frame(width: 46, height: 46)

                        Image(systemName: "person.badge.key.fill")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(.white)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Entrar ou Criar Conta")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Color.primary)
                        Text("Conecte sua conta para habilitar IA e Sincronização")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.secondary.opacity(0.7))
                }
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
    }

    // MARK: - Cartão de Perfil Autenticado
    private var authenticatedAccountCard: some View {
        LiquidGlassCard(cornerRadius: 18, padding: 16) {
            VStack(spacing: 14) {
                HStack(spacing: 14) {
                    ZStack {
                        Circle()
                            .fill(Color(hex: "#10B981").opacity(0.18))
                            .frame(width: 46, height: 46)

                        Text(userInitials)
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                            .foregroundStyle(Color(hex: "#10B981"))
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(authService.currentUser?.fullName ?? "Usuário FinSense")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(Color.primary)

                            HStack(spacing: 3) {
                                Circle()
                                    .fill(Color(hex: "#10B981"))
                                    .frame(width: 6, height: 6)
                                Text("Online")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(Color(hex: "#10B981"))
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color(hex: "#10B981").opacity(0.15)))
                        }

                        Text(authService.currentUser?.email ?? "")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.secondary)
                    }

                    Spacer()
                }

                Divider().opacity(0.4)

                HStack {
                    Button(role: .destructive) {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        isLogoutConfirmationPresented = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "rectangle.portrait.and.arrow.right")
                                .font(.system(size: 13, weight: .semibold))
                            Text("Encerrar Sessão")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .foregroundStyle(Color(hex: "#EF4444"))
                    }
                    .buttonStyle(.plain)

                    Spacer()
                }
            }
        }
        .padding(.horizontal, 20)
    }

    private var userInitials: String {
        guard let name = authService.currentUser?.fullName, !name.isEmpty else {
            return "FS"
        }
        let parts = name.split(separator: " ")
        if parts.count >= 2 {
            return "\(parts[0].prefix(1))\(parts[1].prefix(1))".uppercased()
        } else {
            return String(name.prefix(2)).uppercased()
        }
    }
}

// MARK: - Sheet: Recomeçar do Zero no iOS
struct ResetFromScratchIOSSheet: View {
    @ObservedObject var store: FinancialDataStore
    @ObservedObject var syncService: CloudSyncService
    @ObservedObject var authService: AuthService
    @Environment(\.dismiss) var dismiss

    @State private var resetCloudData: Bool = false
    @State private var isResetting: Bool = false
    @State private var errorMessage: String? = nil

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 26))
                                .foregroundStyle(Color(hex: "#EF4444"))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Atenção")
                                    .font(.headline)
                                Text("Esta ação limpará os dados da sua base no dispositivo.")
                                    .font(.caption)
                                    .foregroundStyle(Color.secondary)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Opções") {
                    Toggle(isOn: $resetCloudData) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Zerar dados na nuvem também")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(resetCloudData ? Color(hex: "#EF4444") : Color.primary)
                            Text(authService.isAuthenticated
                                ? "Remove os dados persistidos no servidor da sua conta conectada."
                                : "Disponível apenas quando conectado a uma conta FinSense.")
                                .font(.system(size: 11))
                                .foregroundStyle(Color.secondary)
                        }
                    }
                    .disabled(!authService.isAuthenticated || isResetting)
                }

                if let err = errorMessage {
                    Section {
                        Text(err)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.red)
                    }
                }

                Section {
                    Button(role: .destructive) {
                        executeReset()
                    } label: {
                        HStack {
                            Spacer()
                            if isResetting {
                                ProgressView()
                                    .progressViewStyle(CircularProgressViewStyle())
                            } else {
                                Text(resetCloudData ? "Confirmar e Zerar Base Local e Nuvem" : "Confirmar e Recomeçar do Zero")
                                    .font(.system(size: 15, weight: .bold))
                            }
                            Spacer()
                        }
                    }
                    .disabled(isResetting)
                }
            }
            .navigationTitle("Recomeçar do Zero")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") {
                        dismiss()
                    }
                    .disabled(isResetting)
                }
            }
        }
    }

    private func executeReset() {
        if resetCloudData && authService.isAuthenticated {
            isResetting = true
            errorMessage = nil
            Task {
                do {
                    try await syncService.resetCloudData()
                    await MainActor.run {
                        store.resetAllData()
                        isResetting = false
                        dismiss()
                    }
                } catch {
                    await MainActor.run {
                        isResetting = false
                        errorMessage = "Falha ao zerar dados na nuvem: \(error.localizedDescription)"
                    }
                }
            }
        } else {
            store.resetAllData()
            dismiss()
        }
    }
}

// MARK: - Gerenciador de Perfis Financeiros (Workspaces)

public struct ProfilesManagerView: View {
    @ObservedObject var store: FinancialDataStore
    @State private var isCreateSheetPresented: Bool = false
    @State private var editingProfile: FinancialProfile? = nil

    public init(store: FinancialDataStore) {
        self.store = store
    }

    public var body: some View {
        ZStack {
            LiquidColors.background(for: .dark)
                .ignoresSafeArea()

            List {
                Section {
                    ForEach(store.selectableProfiles) { profile in
                        let isActive = profile.id == store.activeProfileId
                        HStack(spacing: 12) {
                            ZStack {
                                Circle()
                                    .fill(Color(hex: profile.accentColorHex).opacity(0.18))
                                    .frame(width: 40, height: 40)
                                Image(systemName: profile.icon)
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundStyle(Color(hex: profile.accentColorHex))
                            }

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(profile.name)
                                        .font(.system(size: 15, weight: .bold))
                                    if profile.isMain {
                                        Text("GLOBAL")
                                            .font(.system(size: 9, weight: .bold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(Color(hex: "#3B82F6").opacity(0.18)))
                                            .foregroundStyle(Color(hex: "#3B82F6"))
                                    }
                                    if isActive {
                                        Text("ATIVO")
                                            .font(.system(size: 9, weight: .bold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(Color(hex: "#10B981").opacity(0.18)))
                                            .foregroundStyle(Color(hex: "#10B981"))
                                    }
                                }

                                if !profile.isMain, let wallet = store.internalWalletAccount(for: profile.id) {
                                    Text("Carteira: \(AppFormatters.currency(store.currentBalance(forAccount: wallet.id)))")
                                        .font(.system(size: 11))
                                        .foregroundStyle(Color.secondary)
                                } else {
                                    Text("Ledger principal e patrimônio consolidado")
                                        .font(.system(size: 11))
                                        .foregroundStyle(Color.secondary)
                                }
                            }

                            Spacer()

                            if !isActive {
                                Button("Ativar") {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    store.switchActiveProfile(to: profile.id)
                                }
                                .font(.system(size: 12, weight: .semibold))
                                .buttonStyle(.bordered)
                            }
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            editingProfile = profile
                        }
                        .swipeActions(edge: .trailing) {
                            if !profile.isMain {
                                Button(role: .destructive) {
                                    store.archiveProfile(profile.id)
                                } label: {
                                    Label("Arquivar", systemImage: "archivebox.fill")
                                }
                            }
                        }
                    }
                } header: {
                    Text("Workspaces Ativos (\(store.selectableProfiles.count))")
                } footer: {
                    Text("Perfis secundários operam de forma isolada com Carteira Interna própria e suportam repasses bidirecionais com o perfil Global.")
                }

                let archived = store.profiles.filter(\.isArchived)
                if !archived.isEmpty {
                    Section("Arquivados") {
                        ForEach(archived) { profile in
                            HStack {
                                Label(profile.name, systemImage: profile.icon)
                                Spacer()
                                Button("Restaurar") {
                                    store.unarchiveProfile(profile.id)
                                }
                                .font(.system(size: 12, weight: .semibold))
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
        }
        .navigationTitle("Perfis Financeiros")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    isCreateSheetPresented = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $isCreateSheetPresented) {
            ProfileEditorSheet(store: store, editingProfile: nil)
        }
        .sheet(item: $editingProfile) { profile in
            ProfileEditorSheet(store: store, editingProfile: profile)
        }
    }
}

private struct ProfileEditorSheet: View {
    @ObservedObject var store: FinancialDataStore
    let editingProfile: FinancialProfile?
    @Environment(\.dismiss) var dismiss

    @State private var name: String = ""
    @State private var icon: String = "person.crop.circle.fill"
    @State private var accentColorHex: String = "#8B5CF6"

    private let icons = [
        "person.crop.circle.fill",
        "house.fill",
        "briefcase.fill",
        "heart.fill",
        "graduationcap.fill",
        "car.fill"
    ]

    private let colors = ["#3B82F6", "#8B5CF6", "#10B981", "#F59E0B", "#EC4899", "#06B6D4"]

    init(store: FinancialDataStore, editingProfile: FinancialProfile?) {
        self.store = store
        self.editingProfile = editingProfile
        _name = State(initialValue: editingProfile?.name ?? "")
        _icon = State(initialValue: editingProfile?.icon ?? (editingProfile?.isMain == true ? "house.fill" : "person.crop.circle.fill"))
        _accentColorHex = State(initialValue: editingProfile?.accentColorHex ?? "#8B5CF6")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Identidade do Perfil") {
                    TextField("Nome (ex: Clovis, Brenda, Empresa)", text: $name)
                }

                Section("Ícone") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 12) {
                        ForEach(icons, id: \.self) { sym in
                            Button {
                                icon = sym
                            } label: {
                                Image(systemName: sym)
                                    .font(.system(size: 18, weight: .semibold))
                                    .frame(width: 40, height: 40)
                                    .background(Circle().fill(icon == sym ? Color(hex: accentColorHex).opacity(0.25) : Color.primary.opacity(0.06)))
                                    .foregroundStyle(icon == sym ? Color(hex: accentColorHex) : Color.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Cor de Destaque") {
                    HStack(spacing: 12) {
                        ForEach(colors, id: \.self) { hex in
                            Button {
                                accentColorHex = hex
                            } label: {
                                Circle()
                                    .fill(Color(hex: hex))
                                    .frame(width: 30, height: 30)
                                    .overlay(
                                        Circle().stroke(Color.white, lineWidth: accentColorHex == hex ? 3 : 0)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle(editingProfile == nil ? "Novo Perfil" : "Editar Perfil")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Salvar") {
                        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !clean.isEmpty else { return }
                        if var existing = editingProfile {
                            existing.name = clean
                            existing.icon = icon
                            existing.accentColorHex = accentColorHex
                            store.updateProfile(existing)
                        } else {
                            _ = store.createSecondaryProfile(name: clean, icon: icon, accentColorHex: accentColorHex)
                        }
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
