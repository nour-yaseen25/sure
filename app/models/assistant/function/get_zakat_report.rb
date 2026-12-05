class Assistant::Function::GetZakatReport < Assistant::Function
  def self.name
    "get_zakat_report"
  end

  def self.description
    "Read dated Zakat category decisions, missing evidence and page links. Returns the same total, contributions and unresolved evidence shown in Overview. Optional cash scenario modifies no records."
  end

  def strict_mode?
    false
  end

  def params_schema
    build_schema(properties: { date: { type: "string" }, scenario_cash: { type: "string" } })
  end

  def call(params = {})
    prefs = user.preferences.to_h
    requested = params["date"].presence || Zakat::AssessmentForm.saved_settings(prefs)["assessment_date"]
    date = requested.present? ? Date.iso8601(requested) : Date.current
    return { error: "invalid_date" } unless date.between?(Entry.min_supported_date, Date.current)
    saved = Zakat::AssessmentForm.saved_settings(prefs, date)
    choices = saved.slice("ownership", "eligibility", "history_confirmed")
    choices["history_confirmed"] = false if saved["assessment_date"] != date.iso8601 || saved["history_start_date"].present?
    form = Zakat::AssessmentForm.new(choices.merge("assessment_date" => date, "currency" => family.currency))
    snapshot = Zakat::CashSnapshot.new(user: user, form: form, historical_market: Zakat::HistoricalMarketData.new(refresh: false))
    cash, hawl = snapshot.assessment, snapshot.hawl
    quote = cash.gold_quote
    combined = Zakat::CombinedAssessment.new(user: user, cash: cash, hawl: hawl,
      preview_enabled: user.preview_features_enabled?, synthetic: snapshot.synthetic_market.present?)
    assets = combined.assets
    report = {
      date: combined.date, currency: combined.currency, status: combined.final_payable.nil? ? "provisional" : "resolved",
      final_payable: combined.final_payable, estimated_zakat: combined.estimated_zakat, nisab: combined.nisab,
      confirmed_wealth: combined.confirmed_wealth, estimated_wealth: combined.estimated_wealth,
      unresolved: combined.unresolved, hawl_status: combined.hawl.status, categories: combined.categories.transform_values(&:to_h),
      synthetic: snapshot.synthetic_market.present?,
      methodology: { cash: "cash_preview: 85 grams gold, 2.5%; not a finalized Shafii ruling",
        investments_and_assets: "Documented shafii profile; engine decisions and dated evidence govern eligibility",
        sources: [ "docs/asset-zakat.md", "docs/investment-zakat.md" ] },
      cash: { status: cash.complete? ? "complete_cash_preview" : "incomplete", wealth: cash.total,
        nisab: cash.nisab, estimate: cash.estimate, issues: cash.issues, hawl_status: hawl.status,
        hawl_reason: hawl.reason, gold_source: quote&.source, gold_date: quote&.date,
        rows: cash.rows.map { |r| { account_id: r.account.id, name: r.account.name, currency: r.account.currency,
          balance: r.balance, balance_date: r.balance_date, ownership_percent: r.percentage,
          status: r.status, reason: r.reason } } },
      assets: assets.rows.map { |r| { account_id: r.account.id, name: r.account.name, category: r.account.accountable_type,
        status: r.decision.status, wealth: r.decision.wealth, potential: r.decision.potential,
        answers: r.answer, valuation_date: r.observation&.date, valuation_source: r.observation&.source,
        valuation_review: r.observation.nil? || r.observation.date.nil? || r.observation.date < date } },
      links: { overview: "/zakat?date=#{date}", cash: "/zakat/cash?date=#{date}", debts: "/zakat_debts?date=#{date}", timeline: "/zakat/cash?date=#{date}#zakat-time-machine", investments: "/investment_zakat?date=#{date}", assets: "/asset_zakat?date=#{date}", planning: "/zakat_pocket" }
    }
    if (investment = combined.investment)
      report[:investments] = { status: "provisional", potential: investment.provisional_zakat,
        outstanding_count: investment.outstanding_count, brokerage_cash: investment.cash_contributions.map(&:to_h),
        rows: investment.rows.map { |r| { account_id: r.account.id, name: r.account.name,
          position_key: r.evidence_key, category: r.category, ownership: r.ownership,
          decision: r.decision.to_h, potential: r.decision.potential_zakat } } }
    else
      report[:investments] = { status: "preview_disabled" }
    end
    if params.key?("scenario_cash")
      amount = Zakat::AssessmentForm.decimal(params["scenario_cash"])
      return { error: "invalid_scenario" } unless amount && amount.between?(0, 10**14)
      report[:scenario] = { status: "hypothetical", wealth: amount, nisab: cash.nisab,
        potential: cash.nisab ? (amount >= cash.nisab ? Zakat::Policies::CashPreview.estimate(amount) : 0.to_d) : nil,
        missing: cash.nisab ? [] : [ "verified_nisab" ], records_modified: false }
    end
    report
  rescue Date::Error, TypeError
    { error: "invalid_date" }
  end
end
