class Zakat::CombinedAssessment
  CategorySummary = Data.define(:wealth, :zakat, :status)

  attr_reader :date, :currency, :nisab, :confirmed_wealth, :estimated_wealth, :unresolved,
    :categories, :assets, :investment, :hawl, :final_payable

  def initialize(user:, cash:, hawl:, preview_enabled:, synthetic: false)
    @hawl = hawl
    @date, @currency = cash.form.assessment_date, cash.form.currency
    currency_matches = currency == user.family.currency
    @nisab = cash.nisab if currency_matches
    @confirmed_wealth = @estimated_wealth = 0.to_d
    @unresolved = []
    @unresolved << :currency unless currency_matches

    preferences = user.preferences.to_h
    assessment_date = date.iso8601
    if currency_matches && cash.complete? && hawl.completed?
      @confirmed_wealth += cash.total
    elsif !cash.rows.all? { |row| row.status == :excluded }
      @unresolved << :cash
    end
    @categories = {
      cash: cash_summary(cash, hawl, currency_matches),
      investments: investment_summary(user, preferences, assessment_date, preview_enabled)
    }

    asset_answers = AssetZakat::Assessment.applicable_answers(preferences.fetch("asset_zakat", {}), date)
    @assets = AssetZakat::Assessment.new(user: user, date: date, answers: asset_answers)
    contributions = assets.contributions.uniq(&:contribution_key)
    @confirmed_wealth += contributions.sum(&:wealth)
    resolved_assets = AssetZakat::Assessment::EXEMPT_STATUSES + %i[provisional]
    @unresolved << :assets if assets.rows.any? { |row| !resolved_assets.include?(row.decision.status) }
    included_cash = cash.rows.select { |row| row.status == :included }.index_by { |row| row.account.id }
    unresolved_receipts = assets.cash_evidence.reject do |receipt|
      row = included_cash[receipt.account_id]
      row && row.balance_date >= receipt.date && row.percentage == receipt.ownership_percent
    end
    @unresolved << :receipts if unresolved_receipts.any? || assets.unmatched_receipt_claims?
    @categories[:property] = asset_summary("Property", assets, contributions, unresolved_receipts)
    @categories[:vehicle] = asset_summary("Vehicle", assets, contributions, unresolved_receipts)

    scopes = user.accessible_accounts.historical.group(:accountable_type).count
    @categories[:crypto] = unsupported_summary(:crypto, scopes.key?("Crypto"))
    @categories[:other_assets] = unsupported_summary(:other_assets, scopes.key?("OtherAsset"))
    @categories[:metals] = CategorySummary.new(nil, nil, :unavailable)
    liability_types = %w[CreditCard Loan OtherLiability]
    @categories[:debts] = unsupported_summary(:debts, liability_types.any? { |type| scopes.key?(type) })
    @unresolved << :transfers if overlapping_transfer?(user)
    @unresolved << :gold if nisab.nil?
    @unresolved << :synthetic if synthetic

    # A current snapshot cannot establish continuous owner-level Nisab across
    # trade assets and brokerage positions, or validate a net-of-debt Hawl.
    @unresolved << :combined_hawl if confirmed_wealth.positive? || estimated_wealth.positive?
    @unresolved = unresolved.uniq.freeze
    @final_payable = 0.to_d if unresolved.empty?
  end

  def estimated_zakat
    return final_payable unless final_payable.nil?
    return unless nisab && !unresolved.include?(:transfers)
    wealth = confirmed_wealth + estimated_wealth
    categories.values.sum { |category| category.zakat || 0.to_d } if wealth >= nisab
  end

  private
    def overlapping_transfer?(user)
      scope = user.accessible_accounts.historical.where(accountable_type: %w[Depository Investment]).select(:id)
      inflows = Entry.where(account_id: scope, entryable_type: "Transaction", date: ..date).select(:entryable_id)
      outflows = Entry.where(account_id: scope, entryable_type: "Transaction", date: (date + 1)..).select(:entryable_id)
      Transfer.where(status: "confirmed", inflow_transaction_id: inflows, outflow_transaction_id: outflows).exists?
    end

    def unsupported_summary(key, present)
      @unresolved << key if present
      CategorySummary.new(nil, nil, present ? :unavailable : :not_assessed)
    end

    def cash_summary(cash, hawl, currency_matches)
      return CategorySummary.new(0.to_d, 0.to_d, :not_due) if cash.rows.all? { |row| row.status == :excluded }
      unless currency_matches && cash.complete? && hawl.completed?
        return CategorySummary.new(nil, nil, :review)
      end

      CategorySummary.new(cash.total, Zakat::Policies::CashPreview.estimate(cash.total), :assessed)
    end

    def asset_summary(type, assets, contributions, unresolved_receipts)
      rows = assets.rows.select { |row| row.account.accountable_type == type }
      return CategorySummary.new(nil, nil, :not_assessed) if rows.empty?

      account_ids = rows.map { |row| row.account.id }
      selected = contributions.select { |contribution| account_ids.include?(contribution.account_id) }
      review = rows.any? do |row|
        ! (AssetZakat::Assessment::EXEMPT_STATUSES + %i[provisional]).include?(row.decision.status)
      end || unresolved_receipts.any? { |receipt| account_ids.include?(receipt.asset_account_id) }
      status = if review
        :review
      elsif selected.any?
        :provisional
      else
        :not_due
      end
      CategorySummary.new(selected.sum(&:wealth), selected.sum(&:potential), status)
    end

    def investment_summary(user, preferences, assessment_date, preview_enabled)
      unless preview_enabled
        return CategorySummary.new(nil, nil, :not_assessed) unless InvestmentZakat::Assessment.accounts_for(user).exists?

        @unresolved << :investments
        return CategorySummary.new(nil, nil, :unavailable)
      end

      answers = preferences.dig("investment_zakat", assessment_date) || {}
      @investment = InvestmentZakat::Assessment.new(user: user, date: date, profile: "shafii",
        estimate: answers["estimate"] == true, ownership: answers.fetch("ownership", {}).transform_values(&:to_d),
        purposes: answers.fetch("purposes", {}), confirmed_equities: answers.fetch("equities", []),
        reported_evidence: answers.fetch("reported_evidence", {}))
      return CategorySummary.new(nil, nil, :not_assessed) if investment.accounts.empty?

      wealth = estimated_wealth = zakat = 0.to_d
      review = false
      investment.rows.group_by(&:contribution_key).each_value do |rows|
        decision = rows.first.decision
        if rows.size > 1
          review = true
        elsif decision.status == :calculated && decision.methodology != :income_only
          @confirmed_wealth += decision.wealth || 0
          wealth += decision.wealth || 0
          zakat += decision.potential_zakat || 0
        elsif decision.status == :estimated && decision.methodology != :income_only
          @estimated_wealth += decision.wealth || 0
          estimated_wealth += decision.wealth || 0
          zakat += decision.potential_zakat || 0
        elsif decision.status != :not_due
          review = true
        end
      end
      # Brokerage cash and dividends need their own Hawl evidence and
      # reconciliation to the enclosing balance. Never add receipt inflows.
      receipt_review = investment.cash_contributions.any? || investment.income_receipts.any?
      @unresolved << :receipts if receipt_review
      @unresolved << :investments if review || estimated_wealth.positive?
      status = if review || receipt_review
        :review
      elsif estimated_wealth.positive?
        :estimated
      elsif wealth.positive?
        :assessed
      else
        :not_due
      end
      CategorySummary.new(wealth + estimated_wealth, zakat, status)
    end
end
