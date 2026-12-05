class Zakat::CombinedAssessment
  CategorySummary = Data.define(:wealth, :zakat, :status)

  attr_reader :date, :currency, :nisab, :confirmed_wealth, :estimated_wealth, :unresolved,
    :confirmed_preview, :categories

  def initialize(user:, cash:, hawl:, preview_enabled:)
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
    else
      @unresolved << :cash
    end
    @categories = {
      cash: cash_summary(cash, hawl, currency_matches),
      investments: investment_summary(user, preferences, assessment_date, preview_enabled)
    }

    asset_answers = AssetZakat::Assessment.applicable_answers(preferences.fetch("asset_zakat", {}), date)
    assets = AssetZakat::Assessment.new(user: user, date: date, answers: asset_answers)
    contributions = assets.contributions.uniq(&:contribution_key)
    @confirmed_wealth += contributions.sum(&:wealth)
    resolved_assets = AssetZakat::Assessment::EXEMPT_STATUSES + %i[provisional hawl_incomplete]
    @unresolved << :assets if assets.rows.any? { |row| !resolved_assets.include?(row.decision.status) }
    unresolved_receipts = assets.cash_evidence.select do |receipt|
      cash.rows.none? { |row| row.status == :included && row.account.id == receipt.account_id }
    end
    @unresolved << :receipts if unresolved_receipts.any?
    @categories[:property] = asset_summary("Property", assets, contributions, unresolved_receipts)
    @categories[:vehicle] = asset_summary("Vehicle", assets, contributions, unresolved_receipts)

    account_scope = user.family.accounts.accessible_by(user)
    @unresolved << :crypto if account_scope.where(accountable_type: "Crypto").exists?
    @unresolved << :other_assets if account_scope.where(accountable_type: "OtherAsset").exists?

    # Cash has continuous historical evidence. Other positions use their
    # module-specific Hawl evidence. No combined historical position series
    # or final payable result is inferred from this point-in-time snapshot.
    @confirmed_preview = confirmed_wealth * Zakat::Policies::CashPreview::RATE if nisab && confirmed_wealth >= nisab
    @unresolved.uniq!
  end

  def estimated_zakat
    return confirmed_preview if confirmed_preview
    0.to_d if unresolved.empty? && nisab && confirmed_wealth < nisab
  end

  private
    def cash_summary(cash, hawl, currency_matches)
      unless currency_matches && cash.complete? && hawl.completed?
        return CategorySummary.new(nil, nil, :review)
      end

      if cash.total < nisab
        CategorySummary.new(cash.total, 0.to_d, :below_nisab)
      else
        CategorySummary.new(cash.total, cash.estimate, :assessed)
      end
    end

    def asset_summary(type, assets, contributions, unresolved_receipts)
      rows = assets.rows.select { |row| row.account.accountable_type == type }
      return CategorySummary.new(nil, nil, :not_assessed) if rows.empty?

      account_ids = rows.map { |row| row.account.id }
      selected = contributions.select { |contribution| account_ids.include?(contribution.account_id) }
      review = rows.any? do |row|
        ! (AssetZakat::Assessment::EXEMPT_STATUSES + %i[provisional hawl_incomplete]).include?(row.decision.status)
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
        @unresolved << :investments
        return CategorySummary.new(nil, nil, :unavailable)
      end

      answers = preferences.dig("investment_zakat", assessment_date) || {}
      investment = InvestmentZakat::Assessment.new(user: user, date: date, profile: "shafii",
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
        elsif decision.status == :estimated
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
      @unresolved << :investments if review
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
