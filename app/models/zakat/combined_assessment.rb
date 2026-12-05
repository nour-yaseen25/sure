class Zakat::CombinedAssessment
  attr_reader :date, :currency, :nisab, :confirmed_wealth, :estimated_wealth, :unresolved, :confirmed_preview

  def initialize(user:, cash:, hawl:, preview_enabled:)
    @date, @currency, @nisab = cash.form.assessment_date, cash.form.currency, cash.nisab
    @confirmed_wealth = @estimated_wealth = 0.to_d
    @unresolved = []
    return @unresolved << :currency unless currency == user.family.currency

    preferences = user.preferences.to_h
    assessment_date = date.iso8601
    if cash.complete? && hawl.completed?
      @confirmed_wealth += cash.total
    else
      @unresolved << :cash
    end

    asset_answers = AssetZakat::Assessment.applicable_answers(preferences.fetch("asset_zakat", {}), date)
    assets = AssetZakat::Assessment.new(user: user, date: date, answers: asset_answers)
    @confirmed_wealth += assets.contributions.uniq(&:contribution_key).sum(&:wealth)
    resolved_assets = AssetZakat::Assessment::EXEMPT_STATUSES + %i[provisional hawl_incomplete]
    @unresolved << :assets if assets.rows.any? { |row| !resolved_assets.include?(row.decision.status) }
    @unresolved << :receipts if assets.cash_evidence.any? { |receipt| cash.rows.none? { |row| row.status == :included && row.account.id == receipt.account_id } }

    if preview_enabled
      add_investments(user, preferences.dig("investment_zakat", assessment_date) || {})
    else
      @unresolved << :investments
    end

    # Cash has continuous historical evidence. Other positions use their
    # module-specific Hawl evidence. No combined historical position series
    # or final payable result is inferred from this point-in-time snapshot.
    @confirmed_preview = confirmed_wealth * Zakat::Policies::CashPreview::RATE if nisab && confirmed_wealth >= nisab
  end

  private
    def add_investments(user, answers)
      investment = InvestmentZakat::Assessment.new(user: user, date: date, profile: "shafii",
        estimate: answers["estimate"] == true, ownership: answers.fetch("ownership", {}).transform_values(&:to_d),
        purposes: answers.fetch("purposes", {}), confirmed_equities: answers.fetch("equities", []),
        reported_evidence: answers.fetch("reported_evidence", {}))
      investment.rows.group_by(&:contribution_key).each_value do |rows|
        decision = rows.first.decision
        if rows.size > 1
          @unresolved << :investments
        elsif decision.status == :calculated && decision.methodology != :income_only
          @confirmed_wealth += decision.wealth || 0
        elsif decision.status == :estimated
          @estimated_wealth += decision.wealth || 0
        elsif decision.status != :not_due
          @unresolved << :investments
        end
      end
      # Brokerage cash and dividends need their own Hawl evidence and
      # reconciliation to the enclosing balance. Never add receipt inflows.
      @unresolved << :receipts if investment.cash_contributions.any? || investment.income_receipts.any?
      @unresolved.uniq!
    end
end
