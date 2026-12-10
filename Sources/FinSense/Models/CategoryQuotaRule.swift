// Sources/FinSense/Models/CategoryQuotaRule.swift
import Foundation

public enum QuotaType: String, Codable, CaseIterable, Identifiable, Hashable {
    case expense = "expense"
    case investment = "investment"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .expense: return "Cota de Despesa"
        case .investment: return "Planejamento de Investimento"
        }
    }
}

public struct CategoryQuotaMonthlyOverride: Codable, Hashable {
    public var name: String?
    public var plannedQuantity: Int
    public var estimatedUnitPrice: Double

    public init(
        name: String? = nil,
        plannedQuantity: Int,
        estimatedUnitPrice: Double
    ) {
        self.name = name
        self.plannedQuantity = max(0, plannedQuantity)
        self.estimatedUnitPrice = max(0, estimatedUnitPrice)
    }

    enum CodingKeys: String, CodingKey {
        case name, plannedQuantity, estimatedUnitPrice
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        self.name = try? c.decodeIfPresent(String.self, forKey: AnyKey("name"))
        self.plannedQuantity = max(0, (try? c.decodeIfPresent(Int.self, forKey: AnyKey("plannedQuantity")))
            ?? (try? c.decodeIfPresent(Int.self, forKey: AnyKey("planned_quantity"))) ?? 0)
        self.estimatedUnitPrice = max(0, (try? c.decodeIfPresent(Double.self, forKey: AnyKey("estimatedUnitPrice")))
            ?? (try? c.decodeIfPresent(Double.self, forKey: AnyKey("estimated_unit_price"))) ?? 0.0)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encode(plannedQuantity, forKey: .plannedQuantity)
        try c.encode(estimatedUnitPrice, forKey: .estimatedUnitPrice)
    }
}

public struct CategoryQuotaRule: Identifiable, Codable, Hashable {
    public var id: UUID
    public var seriesId: UUID
    public var categoryId: UUID
    public var name: String
    public var iconSymbol: String
    public var year: Int
    public var month: Int
    public var plannedQuantity: Int
    public var estimatedUnitPrice: Double
    public var repeatForFutureMonths: Bool
    public var monthlyOverrides: [Int: CategoryQuotaMonthlyOverride]?
    public var excludedYearMonthKeys: Set<Int>?
    public var quotaType: QuotaType
    public var linkedInvestmentId: UUID?
    public var profileId: UUID?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        seriesId: UUID? = nil,
        categoryId: UUID,
        name: String,
        iconSymbol: String = "shippingbox.fill",
        year: Int,
        month: Int,
        plannedQuantity: Int,
        estimatedUnitPrice: Double,
        repeatForFutureMonths: Bool = true,
        monthlyOverrides: [Int: CategoryQuotaMonthlyOverride]? = nil,
        excludedYearMonthKeys: Set<Int>? = nil,
        quotaType: QuotaType = .expense,
        linkedInvestmentId: UUID? = nil,
        profileId: UUID? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.seriesId = seriesId ?? id
        self.categoryId = categoryId
        self.name = name
        self.iconSymbol = iconSymbol
        self.year = year
        self.month = min(max(month, 1), 12)
        self.plannedQuantity = max(0, plannedQuantity)
        self.estimatedUnitPrice = max(0, estimatedUnitPrice)
        self.repeatForFutureMonths = repeatForFutureMonths
        self.monthlyOverrides = monthlyOverrides
        self.excludedYearMonthKeys = excludedYearMonthKeys
        self.quotaType = quotaType
        self.linkedInvestmentId = linkedInvestmentId
        self.profileId = profileId
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id, seriesId, categoryId, name, iconSymbol, year, month, plannedQuantity, estimatedUnitPrice
        case repeatForFutureMonths, monthlyOverrides, excludedYearMonthKeys, quotaType, linkedInvestmentId, profileId, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        self.id = (try? c.decode(UUID.self, forKey: AnyKey("id"))) ?? UUID()
        self.seriesId = (try? c.decodeIfPresent(UUID.self, forKey: AnyKey("seriesId")))
            ?? (try? c.decodeIfPresent(UUID.self, forKey: AnyKey("series_id"))) ?? id

        if let cat = try? c.decode(UUID.self, forKey: AnyKey("categoryId")) { self.categoryId = cat }
        else if let cat = try? c.decode(UUID.self, forKey: AnyKey("category_id")) { self.categoryId = cat }
        else { self.categoryId = UUID() }

        self.name = (try? c.decodeIfPresent(String.self, forKey: AnyKey("name"))) ?? ""
        self.iconSymbol = (try? c.decodeIfPresent(String.self, forKey: AnyKey("iconSymbol")))
            ?? (try? c.decodeIfPresent(String.self, forKey: AnyKey("icon_symbol"))) ?? "shippingbox.fill"
        self.year = (try? c.decodeIfPresent(Int.self, forKey: AnyKey("year"))) ?? 2026
        self.month = (try? c.decodeIfPresent(Int.self, forKey: AnyKey("month"))) ?? 1
        self.plannedQuantity = max(0, (try? c.decodeIfPresent(Int.self, forKey: AnyKey("plannedQuantity")))
            ?? (try? c.decodeIfPresent(Int.self, forKey: AnyKey("planned_quantity"))) ?? 0)
        self.estimatedUnitPrice = max(0, (try? c.decodeIfPresent(Double.self, forKey: AnyKey("estimatedUnitPrice")))
            ?? (try? c.decodeIfPresent(Double.self, forKey: AnyKey("estimated_unit_price"))) ?? 0.0)
        self.repeatForFutureMonths = (try? c.decodeIfPresent(Bool.self, forKey: AnyKey("repeatForFutureMonths")))
            ?? (try? c.decodeIfPresent(Bool.self, forKey: AnyKey("repeat_for_future_months"))) ?? true
        if let strMap = (try? c.decodeIfPresent([String: CategoryQuotaMonthlyOverride].self, forKey: AnyKey("monthlyOverrides")))
            ?? (try? c.decodeIfPresent([String: CategoryQuotaMonthlyOverride].self, forKey: AnyKey("monthly_overrides"))) {
            var converted: [Int: CategoryQuotaMonthlyOverride] = [:]
            for (k, v) in strMap {
                if let intKey = Int(k) { converted[intKey] = v }
            }
            self.monthlyOverrides = converted.isEmpty ? nil : converted
        } else {
            self.monthlyOverrides = (try? c.decodeIfPresent([Int: CategoryQuotaMonthlyOverride].self, forKey: AnyKey("monthlyOverrides")))
                ?? (try? c.decodeIfPresent([Int: CategoryQuotaMonthlyOverride].self, forKey: AnyKey("monthly_overrides")))
        }
        self.excludedYearMonthKeys = (try? c.decodeIfPresent(Set<Int>.self, forKey: AnyKey("excludedYearMonthKeys")))
            ?? (try? c.decodeIfPresent(Set<Int>.self, forKey: AnyKey("excluded_year_month_keys")))

        let rawQuotaType = (try? c.decodeIfPresent(String.self, forKey: AnyKey("quotaType")))
            ?? (try? c.decodeIfPresent(String.self, forKey: AnyKey("quota_type")))
        self.quotaType = QuotaType(rawValue: rawQuotaType ?? "expense") ?? .expense

        self.linkedInvestmentId = (try? c.decodeIfPresent(UUID.self, forKey: AnyKey("linkedInvestmentId")))
            ?? (try? c.decodeIfPresent(UUID.self, forKey: AnyKey("linked_investment_id")))
        self.profileId = (try? c.decodeIfPresent(UUID.self, forKey: AnyKey("profileId")))
            ?? (try? c.decodeIfPresent(UUID.self, forKey: AnyKey("profile_id")))

        self.createdAt = (try? c.decodeIfPresent(Date.self, forKey: AnyKey("createdAt")))
            ?? (try? c.decodeIfPresent(Date.self, forKey: AnyKey("created_at"))) ?? Date()
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(seriesId, forKey: .seriesId)
        try c.encode(categoryId, forKey: .categoryId)
        try c.encode(name, forKey: .name)
        try c.encode(iconSymbol, forKey: .iconSymbol)
        try c.encode(year, forKey: .year)
        try c.encode(month, forKey: .month)
        try c.encode(plannedQuantity, forKey: .plannedQuantity)
        try c.encode(estimatedUnitPrice, forKey: .estimatedUnitPrice)
        try c.encode(repeatForFutureMonths, forKey: .repeatForFutureMonths)
        if let overrides = monthlyOverrides {
            let stringKeyed = Dictionary(uniqueKeysWithValues: overrides.map { (String($0.key), $0.value) })
            try c.encode(stringKeyed, forKey: .monthlyOverrides)
        }
        try c.encodeIfPresent(excludedYearMonthKeys, forKey: .excludedYearMonthKeys)
        try c.encode(quotaType.rawValue, forKey: .quotaType)
        try c.encodeIfPresent(linkedInvestmentId, forKey: .linkedInvestmentId)
        try c.encodeIfPresent(profileId, forKey: .profileId)
        try c.encode(createdAt, forKey: .createdAt)
    }

    public var yearMonthKey: Int {
        year * 100 + month
    }
}

public struct CategoryQuotaEnvelope: Identifiable, Hashable {
    public var id: UUID { rule.seriesId }
    public let rule: CategoryQuotaRule
    public var seriesId: UUID { rule.seriesId }
    public var categoryId: UUID { rule.categoryId }
    public var quotaType: QuotaType { rule.quotaType }
    public var linkedInvestmentId: UUID? { rule.linkedInvestmentId }
    public let name: String
    public let iconSymbol: String
    public let plannedQuantity: Int
    public let consumedUnits: Int
    public let pendingUnits: Int
    public let estimatedUnitPrice: Double
    public let totalEstimatedAmount: Double
    public let remainingProvision: Double
    public let realizedExpense: Double
    public let repeatForFutureMonths: Bool
    public let isInheritedFromPreviousMonth: Bool
    public let isLocalMonthOverride: Bool

    public var progressRatio: Double {
        if quotaType == .investment && totalEstimatedAmount > 0 {
            return min(1.0, max(0.0, realizedExpense / totalEstimatedAmount))
        }
        guard plannedQuantity > 0 else { return 0.0 }
        return min(1.0, max(0.0, Double(consumedUnits) / Double(plannedQuantity)))
    }

    public var status: ProvisionStatusLevel {
        if quotaType == .investment {
            return .normal
        }
        if consumedUnits > plannedQuantity {
            return .exceeded
        } else if plannedQuantity > 0 && Double(consumedUnits) / Double(plannedQuantity) >= 0.8 - 0.001 {
            return .warning
        } else {
            return .normal
        }
    }

    public var statusTitle: String {
        if quotaType == .investment {
            let target = totalEstimatedAmount > 0 ? totalEstimatedAmount : Double(plannedQuantity) * estimatedUnitPrice
            guard target > 0 else { return "Pendente" }
            let ratio = realizedExpense / target
            if ratio > 1.0 + 0.001 {
                return "Superado"
            } else if ratio >= 1.0 - 0.001 {
                return "Meta Atingida"
            } else if ratio >= 0.8 - 0.001 {
                return "Quase lá"
            } else if realizedExpense > 0 {
                return "Em andamento"
            } else {
                return "Pendente"
            }
        }
        return status.title
    }

    public var statusColorHex: String {
        if quotaType == .investment {
            let target = totalEstimatedAmount > 0 ? totalEstimatedAmount : Double(plannedQuantity) * estimatedUnitPrice
            guard target > 0 else { return "#94A3B8" }
            let ratio = realizedExpense / target
            if ratio >= 1.0 - 0.001 {
                return "#10B981"
            } else if ratio >= 0.8 - 0.001 {
                return "#0284C7"
            } else if realizedExpense > 0 {
                return "#0284C7"
            } else {
                return "#94A3B8"
            }
        }
        return status.colorHex
    }

    public var statusIconSymbol: String {
        if quotaType == .investment {
            let target = totalEstimatedAmount > 0 ? totalEstimatedAmount : Double(plannedQuantity) * estimatedUnitPrice
            guard target > 0 else { return "circle" }
            let ratio = realizedExpense / target
            if ratio > 1.0 + 0.001 {
                return "star.fill"
            } else if ratio >= 1.0 - 0.001 {
                return "checkmark.circle.fill"
            } else if ratio >= 0.8 - 0.001 {
                return "chart.line.uptrend.xyaxis"
            } else if realizedExpense > 0 {
                return "arrow.triangle.2.circlepath"
            } else {
                return "circle"
            }
        }
        return status.iconSymbol
    }

    public init(
        rule: CategoryQuotaRule,
        name: String,
        iconSymbol: String,
        plannedQuantity: Int,
        consumedUnits: Int,
        estimatedUnitPrice: Double,
        realizedExpense: Double,
        repeatForFutureMonths: Bool,
        isInheritedFromPreviousMonth: Bool,
        isLocalMonthOverride: Bool = false
    ) {
        self.rule = rule
        self.name = name
        self.iconSymbol = iconSymbol
        let cleanPlanned = max(0, plannedQuantity)
        let cleanConsumed = max(0, consumedUnits)
        let cleanUnit = max(0.0, estimatedUnitPrice)
        self.plannedQuantity = cleanPlanned
        self.consumedUnits = cleanConsumed
        self.pendingUnits = max(0, cleanPlanned - cleanConsumed)
        self.estimatedUnitPrice = cleanUnit
        self.totalEstimatedAmount = Double(cleanPlanned) * cleanUnit
        self.remainingProvision = Double(max(0, cleanPlanned - cleanConsumed)) * cleanUnit
        self.realizedExpense = max(0.0, realizedExpense)
        self.repeatForFutureMonths = repeatForFutureMonths
        self.isInheritedFromPreviousMonth = isInheritedFromPreviousMonth
        self.isLocalMonthOverride = isLocalMonthOverride
    }
}
