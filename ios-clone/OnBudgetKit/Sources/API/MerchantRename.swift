import Foundation

/// Rename a merchant's display name (owner, Dec 1, 2026 — the
/// expense editor's Name field IS the merchant's name, not just a
/// label on the expense row): saving the editor renames the
/// merchant and the expense takes that name. One merchant, one
/// entry — the rename is keyed on the BANK name, applies
/// everywhere at once (every old row and every new one), and the
/// bank name itself never changes.
public enum MerchantRename {
    /// Set the merchant's display name for one bank name. Reuses
    /// the merchant's existing rule when it has one (same
    /// rule-reuse as the Merchants editor — a re-rename edits the
    /// same rule, never spawns a second) and keeps that rule's
    /// kind and payment method; with no rule yet, teaches it from
    /// the transaction. No-op when the merchant already shows as
    /// `displayName`, and when the name IS the bank name with no
    /// rule to change. Throws when the rename cannot be saved, so
    /// the caller fails the whole save (red toast, never a green
    /// success toast). `bankName` is the transaction's stored
    /// merchant string; when the caller did not have it loaded it
    /// is resolved from the transaction row itself (a single-row
    /// fetch, not the whole history).
    public static func applyMerchantDisplayName(
        client: SupabaseClient,
        householdId: UUID,
        bankName: String?,
        transactionId: UUID,
        displayName: String
    ) async throws {
        let display = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !display.isEmpty else {
            throw OnBudgetError.validationFailed("Enter a name.")
        }
        let bank: String
        if let bankName, !bankName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            bank = bankName
        } else {
            let page = try await client.postgrest.transactionsPage(
                householdId: householdId, pageSize: 1,
                serverFilters: [.equal("id", transactionId.uuidString)])
            guard let row = page.rows.first else {
                throw OnBudgetError.notFound("Couldn't find that transaction. Try again.")
            }
            bank = row.merchant
        }
        let bankKey = MerchantDisplayName.key(bank)
        let rules = try await client.postgrest.merchantRules(householdId: householdId)
        let aliases = (try? await client.postgrest.merchantAliases(householdId: householdId)) ?? []
        // The rule that governs this merchant: the rule keyed on
        // the bank name first, then the one the matcher itself
        // would pick — the same tiers as the Merchants editor's
        // backing rule, through the alias tier too (Dec 3, 2026
        // — M-N3): a COMCAST row whose rule was taught from
        // COMCAST XFINITY finds that rule via the alias instead
        // of falling through to a second rule.
        let backing = rules.first(where: { MerchantDisplayName.key($0.patternText) == bankKey })
            ?? MerchantDisplayName.matchingRule(for: bank, rules: rules, aliases: aliases)
        if let rule = backing {
            // Already showing as this name — nothing to do.
            guard MerchantDisplayName.key(rule.displayName) != MerchantDisplayName.key(display) else { return }
            // Re-rename edits the SAME rule, keeping its kind and
            // payment method. The 6-arg update clears the method
            // on null, so the method-less form is used when the
            // rule has none — same as the Merchants editor.
            if let method = rule.p2pMethod {
                try await client.rpcs.updateMerchantRule(
                    pRuleId: rule.id, pDisplayName: display, pFixedKind: rule.fixedKind,
                    pMatchType: rule.matchType, pPattern: rule.patternText, pP2PMethod: method)
            } else {
                try await client.rpcs.updateMerchantRule(
                    pRuleId: rule.id, pDisplayName: display, pFixedKind: rule.fixedKind,
                    pMatchType: rule.matchType, pPattern: rule.patternText)
            }
            return
        }
        // No rule yet: nothing to rename when the name IS the bank
        // name — it already shows as that.
        guard MerchantDisplayName.key(display) != bankKey else { return }
        // Teach the rule from the transaction and rename every
        // matching row (the RPC upserts by pattern key, so a rule
        // taught in the meantime just gets updated). 0 rows
        // renamed is a failed save, not a success — same as the
        // Merchants editor.
        let result = try await client.rpcs.renameTransactionAndApplyRule(
            pTransactionId: transactionId, pDisplayName: display,
            pFixedKind: nil, pMatchType: "exact", pPattern: nil)
        guard result.renamedCount > 0 else {
            throw OnBudgetError.validationFailed("Nothing matched — check the name and try again.")
        }
    }
}
