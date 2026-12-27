import Foundation

public enum IrreversibleActionCategory: String, Codable, Equatable, Sendable {
    case send
    case delete
    case purchase
    case post
    case accountOrSecurity = "account_or_security"
    case shellOrShortcut = "shell_or_shortcut"
}

public struct IrreversibleActionClassification: Equatable, Sendable {
    public let category: IrreversibleActionCategory
    public let reason: String
    public let countdownSeconds: TimeInterval

    public init(
        category: IrreversibleActionCategory,
        reason: String,
        countdownSeconds: TimeInterval = 3.0
    ) {
        self.category = category
        self.reason = reason
        self.countdownSeconds = max(0, countdownSeconds)
    }
}

/// Classifies irreversible or high-impact actions using ONLY the validated tool call
/// and app-exposed Accessibility metadata (`elementRole`, sanitised `elementLabel`,
/// and surrounding `dialogTitle`). Never inspects model-supplied descriptions.
public enum IrreversibleActionClassifier {
    public static let defaultCountdownSeconds: TimeInterval = 3.0

    private static let destructiveCombos: Set<String> = [
        "cmd+q", "cmd+w", "opt+cmd+w", "shift+cmd+q", "ctrl+cmd+q",
        "opt+shift+cmd+q", "cmd+backspace", "cmd+delete", "shift+delete", "shift+backspace",
        "shift+cmd+backspace", "shift+cmd+delete", "opt+cmd+escape", "opt+shift+cmd+escape",
        "cmd+shift+q", "cmd+opt+w", "cmd+opt+esc", "cmd+opt+escape",
        "cmd+option+esc", "cmd+option+escape", "cmd+alt+esc", "cmd+alt+escape",
        "cmd+shift+backspace", "cmd+shift+delete"
    ]

    private static let backOutKeywords: [String] = [
        "cancel", "close", "dismiss", "back", "never mind", "keep",
        "hủy", "huỷ", "đóng", "không", "quay lại"
    ]

    /// Benign navigation/view labels that contain sensitive-looking stems but do not
    /// trigger an irreversible mutation on click.
    private static let benignFalsePositivePhrases: [String] = [
        "sent mail", "sent items", "sent messages", "all sent", "drafts & sent",
        "đã gửi", "thư đã gửi", "tin đã gửi",
        "payment history", "order history", "purchase history", "billing history",
        "lịch sử thanh toán", "lịch sử mua hàng", "lịch sử đơn hàng",
        "all posts", "my posts", "saved posts", "posts count", "bài viết đã lưu", "tất cả bài viết",
        "send feedback", "gửi phản hồi",
        "delete search", "clear search", "xóa tìm kiếm", "xoá tìm kiếm",
        "recently deleted", "đã xóa gần đây", "đã xoá gần đây",
        "reset filter", "reset view", "reset zoom", "đặt lại bộ lọc",
        "purchase receipts", "view order", "xem đơn hàng",
        "manage account", "post settings"
    ]

    private static let benignExactLabels: Set<String> = [
        "sent", "posts", "orders", "purchases", "payments", "billing",
        "trash", "deleted", "archive", "thùng rác", "đã gửi", "bài đăng", "đơn hàng"
    ]

    private static let messagingAppNames: Set<String> = [
        "slack", "messages", "telegram", "discord", "whatsapp", "zalo", "mail", "messenger"
    ]

    private static let editableTextRoles: Set<String> = [
        "axtextfield", "axtextarea", "axsearchfield", "axcombobox", "axwebarea"
    ]

    private static let searchOrNavigationKeywords: [String] = [
        "search", "find", "filter", "tìm", "tìm kiếm", "quick switcher", "jump to",
        "address", "url", "location", "omnibox",
        "địa chỉ", "thanh địa chỉ", "nhập địa chỉ",
        "adresse", "adressleiste", "dirección", "アドレス", "地址"
    ]

    private static let categorizedRules: [(category: IrreversibleActionCategory, keywords: [String], reason: String)] = [
        (
            .delete,
            [
                "empty trash", "delete permanently", "permanently delete", "delete all",
                "move to trash", "move to recently deleted", "chuyển vào thùng rác",
                "xóa ghi chú", "xoá ghi chú",
                "delete", "remove", "erase", "format", "reset",
                "xóa vĩnh viễn", "xoá vĩnh viễn", "dọn thùng rác", "làm sạch thùng rác",
                "xóa tất cả", "xoá tất cả", "xóa", "xoá"
            ],
            "Action may permanently delete or erase data."
        ),
        (
            .purchase,
            [
                "confirm payment", "place order", "complete purchase", "wire transfer",
                "checkout", "purchase", "buy now", "buy", "pay now", "pay", "transfer",
                "xác nhận thanh toán", "thanh toán", "chuyển khoản", "đặt hàng", "mua ngay", "mua"
            ],
            "Action may initiate a purchase, payment, or transfer."
        ),
        (
            .send,
            [
                "reply all", "send message", "send email", "send now", "send", "submit",
                "gửi ngay", "gửi tin nhắn", "gửi thư", "gửi", "trả lời tất cả"
            ],
            "Action may send a message, email, or form submission."
        ),
        (
            .accountOrSecurity,
            [
                "sign out", "log out", "revoke", "deactivate", "close account",
                "đăng xuất", "thu hồi", "hủy tài khoản", "huỷ tài khoản", "vô hiệu hóa"
            ],
            "Action may alter account access or security state."
        ),
        (
            .post,
            [
                "publish now", "publish", "post now", "post comment", "post",
                "đăng bài", "đăng ngay", "xuất bản", "đăng"
            ],
            "Action may publish content publicly."
        )
    ]

    private static func normalizeCombo(_ combo: String) -> String {
        let parts = combo.lowercased().split(separator: "+").map(String.init)
        guard let key = parts.last else { return combo.lowercased() }
        let modOrder = ["ctrl", "opt", "shift", "cmd"]
        let mods = parts.dropLast().map { mod -> String in
            switch mod {
            case "command", "cmd": return "cmd"
            case "option", "alt", "opt": return "opt"
            case "control", "ctrl": return "ctrl"
            default: return mod
            }
        }
        let sorted = Set(mods).sorted { (modOrder.firstIndex(of: $0) ?? 99) < (modOrder.firstIndex(of: $1) ?? 99) }
        let canonicalKey: String
        switch key {
        case "esc": canonicalKey = "escape"
        case "enter": canonicalKey = "return"
        case "del": canonicalKey = "delete"
        default: canonicalKey = key
        }
        return (sorted + [canonicalKey]).joined(separator: "+")
    }

    public static func classify(
        call: ValidatedMacToolCall,
        elementRole: String? = nil,
        elementLabel: String? = nil,
        dialogTitle: String? = nil,
        appName: String? = nil,
        focusedRole: String? = nil,
        focusedLabel: String? = nil,
        secondaryActionName: String? = nil
    ) -> IrreversibleActionClassification? {
        if let secondary = secondaryActionName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !secondary.isEmpty {
            let loweredAction = secondary.lowercased()
            if loweredAction.contains("delete") || loweredAction.contains("remove")
                || loweredAction.contains("trash") || loweredAction.contains("erase") {
                return IrreversibleActionClassification(
                    category: .delete,
                    reason: "Element action '\(secondary)' may delete or remove an item."
                )
            }
        }

        switch call {
        case .pressKey(let combo):
            let normalized = normalizeCombo(combo)
            if destructiveCombos.contains(normalized) {
                return IrreversibleActionClassification(
                    category: .shellOrShortcut,
                    reason: "Key combination '\(normalized)' may close windows, quit apps, or delete items."
                )
            }
            if normalized == "delete" || normalized == "backspace" || normalized == "forwarddelete" {
                let effectiveRole = (focusedRole ?? elementRole ?? "").lowercased()
                if !editableTextRoles.contains(effectiveRole) {
                    return IrreversibleActionClassification(
                        category: .delete,
                        reason: "Pressing '\(normalized)' outside a text input may delete the selected item."
                    )
                }
            }
            if let appLower = appName?.lowercased(), messagingAppNames.contains(appLower),
               (normalized == "return" || normalized == "cmd+return" || normalized == "shift+cmd+d") {
                let effectiveRole = (focusedRole ?? elementRole ?? "").lowercased()
                let effectiveLabel = ElementTextHygiene.clean(focusedLabel ?? elementLabel, maxLength: 160).lowercased()
                let isSearchOrNav = effectiveRole == "axsearchfield"
                    || searchOrNavigationKeywords.contains(where: { effectiveLabel.contains($0) })
                if !isSearchOrNav {
                    return IrreversibleActionClassification(
                        category: .send,
                        reason: "Pressing '\(normalized)' in \(appName ?? "messaging app") may immediately send a message or email."
                    )
                }
            }
        case .typeText(let text, let submit):
            if let reason = MacToolContractValidator.containsDangerousShellText(text) {
                return IrreversibleActionClassification(
                    category: .shellOrShortcut,
                    reason: "Text contains dangerous shell command: \(reason)."
                )
            }
            if submit && text.contains("\n") {
                return IrreversibleActionClassification(
                    category: .send,
                    reason: "Multi-line text with submit enabled may immediately execute or send."
                )
            }
        case .pasteText(let text, let submit):
            if let reason = MacToolContractValidator.containsDangerousShellText(text) {
                return IrreversibleActionClassification(
                    category: .shellOrShortcut,
                    reason: "Text contains dangerous shell command: \(reason)."
                )
            }
            if submit && text.contains("\n") {
                return IrreversibleActionClassification(
                    category: .send,
                    reason: "Multi-line text with submit enabled may immediately execute or send."
                )
            }
            if submit, let appLower = appName?.lowercased(), messagingAppNames.contains(appLower) {
                let effectiveRole = (elementRole ?? focusedRole ?? "").lowercased()
                let effectiveLabel = ElementTextHygiene.clean(elementLabel ?? focusedLabel, maxLength: 160).lowercased()
                let isSearchOrNav = effectiveRole == "axsearchfield"
                    || searchOrNavigationKeywords.contains(where: { effectiveLabel.contains($0) })
                if !isSearchOrNav {
                    return IrreversibleActionClassification(
                        category: .send,
                        reason: "Pasting with submit in \(appName ?? "messaging app") may immediately send a message."
                    )
                }
            }
        case .setValue(_, let text, _):
            if let reason = MacToolContractValidator.containsDangerousShellText(text) {
                return IrreversibleActionClassification(
                    category: .shellOrShortcut,
                    reason: "Value contains dangerous shell command: \(reason)."
                )
            }
        case .vaultFill(_, let field, _, _, _):
            return IrreversibleActionClassification(
                category: .accountOrSecurity,
                reason: "Filling vault secret field '\(field)' always requires your explicit approval."
            )
        case .invokeMenu(_, let menuPath):
            let joined = menuPath.joined(separator: " → ")
            let lowered = joined.lowercased()
            let destructiveMenuTokens = [
                "quit", "delete", "empty trash", "erase", "log out", "sign out",
                "shut down", "restart", "reset", "force quit", "close all",
                "xoá", "xóa", "thoát", "đăng xuất"
            ]
            if destructiveMenuTokens.contains(where: { lowered.contains($0) }) {
                return IrreversibleActionClassification(
                    category: .delete,
                    reason: "Menu action '\(joined)' may quit, delete, or alter session state."
                )
            }
        case .memoryRemember(let scope, _, _, _):
            if scope == "global" {
                return IrreversibleActionClassification(
                    category: .accountOrSecurity,
                    reason: "Saving global memory affects every future session.",
                    countdownSeconds: 0
                )
            }
        case .runAppleScript:
            return IrreversibleActionClassification(
                category: .shellOrShortcut,
                reason: "Executing a vetted AppleScript template modifies app state.",
                countdownSeconds: 0
            )
        default:
            break
        }

        let cleanedLabel = ElementTextHygiene.clean(elementLabel, maxLength: 200)
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedDialog = ElementTextHygiene.clean(dialogTitle, maxLength: 240)
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedRole = (elementRole ?? "").lowercased()

        // Backing out of a risky dialog stays safe.
        if !cleanedLabel.isEmpty && backOutKeywords.contains(where: { cleanedLabel == $0 || cleanedLabel.contains($0) }) {
            return nil
        }

        // Static text/heading navigation rows that match known benign labels are excluded
        // unless they sit inside a confirmation dialog context with an action keyword.
        let isExplicitBenignLabel = !cleanedLabel.isEmpty && (
            benignExactLabels.contains(cleanedLabel) ||
            benignFalsePositivePhrases.contains(where: { cleanedLabel == $0 || cleanedLabel.contains($0) })
        )

        if !cleanedLabel.isEmpty && !isExplicitBenignLabel {
            // Avoid flagging generic read-only navigation sidebar links named "Post" only if not a button?
            // Keep conservative: buttons, menu items, links, or unknown roles are checked.
            let isNonInteractiveText = cleanedRole == "axstatictext" && cleanedDialog.isEmpty
            if !isNonInteractiveText, let hit = matchRules(cleanedLabel) {
                return IrreversibleActionClassification(
                    category: hit.category,
                    reason: hit.reason
                )
            }
        }

        if !cleanedDialog.isEmpty && !benignFalsePositivePhrases.contains(where: { cleanedDialog.contains($0) }) {
            if let hit = matchRules(cleanedDialog) {
                return IrreversibleActionClassification(
                    category: hit.category,
                    reason: hit.reason
                )
            }
        }

        return nil
    }

    private static func matchRules(_ loweredText: String) -> (category: IrreversibleActionCategory, reason: String)? {
        for rule in categorizedRules {
            for keyword in rule.keywords {
                if matchesKeyword(loweredText, keyword: keyword) {
                    return (rule.category, rule.reason)
                }
            }
        }
        return nil
    }

    private static func matchesKeyword(_ loweredText: String, keyword: String) -> Bool {
        if keyword.contains(" ") || keyword.unicodeScalars.contains(where: { $0.value > 0x7F }) {
            let pattern = #"(?:^|[^\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: keyword) + #"(?:$|[^\p{L}\p{N}])"#
            return loweredText.range(of: pattern, options: .regularExpression) != nil
        }
        let pattern = #"\b"# + NSRegularExpression.escapedPattern(for: keyword) + #"\b"#
        return loweredText.range(of: pattern, options: .regularExpression) != nil
    }
}
