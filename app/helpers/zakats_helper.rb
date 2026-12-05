module ZakatsHelper
  def zakat_nisab_percent
    return unless @assessment.nisab&.positive? && @assessment.rows.none? { |row| row.status == :review }
    [ (@assessment.total * 100 / @assessment.nisab).to_i, 100 ].min
  end

  def zakat_recorded_balance(account)
    @zakat_rows_by_account ||= @assessment.rows.index_by { |row| row.account.id }
    balance = @zakat_rows_by_account[account.id]&.balance
    balance.nil? ? "—" : Money.new(balance, account.currency).format
  end

  def zakat_disclosure_options(key)
    { id: "zakat-#{key}", data: { controller: "persisted-disclosure", persisted_disclosure_key_value: "zakat-#{Current.user.id}-#{key}" } }
  end

  def zakat_fx_results
    @market_data.results.filter_map do |key, result|
      parts = key.split("/")
      { from: parts[-3], to: parts[-2], result: result } if parts[1] == "fx"
    end
  end

  def zakat_policy_options
    [ [ t("zakat.preview_policy"), "cash_preview" ] ] +
      Zakat::Policies::CashPreview::SCHOOLS.map { |id| [ t("zakat.schools.#{id}") + " — " + t("zakat.coming_soon"), id ] }
  end

  def zakat_money(amount)
    amount.nil? ? "—" : Money.new(amount, @form.currency).format
  end

  def zakat_ownership_options
    [ [ t("zakat.not_sure"), "" ], [ t("zakat.all_mine"), "100" ],
      [ t("zakat.half_mine"), "50" ], [ t("zakat.not_mine"), "0" ] ]
  end
end
