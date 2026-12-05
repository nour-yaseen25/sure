class Assistant::Function::UpdateZakatAnswer < Assistant::Function
  def self.name
    "update_zakat_answer"
  end

  def self.description
    "Save one explicitly supplied assessment answer. Supports ownership for all categories, cash eligibility, investment purpose with position_key, and asset purpose/acquisition/trade_state/hawl_due_on. Never infer facts. Other evidence must be entered on the linked assessment page. Does not change financial records."
  end

  def strict_mode?
    false
  end

  def params_schema
    build_schema(properties: { account_id: { type: "string" }, date: { type: "string" },
      field: { type: "string", enum: %w[ownership_percent eligibility purpose acquisition trade_state hawl_due_on] },
      value: { type: "string" }, position_key: { type: "string" }, confirmed: { type: "boolean" } }, required: %w[account_id date field value confirmed])
  end

  def call(params = {})
    return { error: "forbidden" } if user.guest?
    date = Date.iso8601(params.fetch("date"))
    return { error: "invalid_date" } unless date.between?(Entry.min_supported_date, Date.current)
    account = user.accessible_accounts.historical.find(params["account_id"])
    field, value = params.values_at("field", "value")
    type = account.accountable_type
    return { error: "unsupported_account" } unless %w[Depository Investment Property Vehicle].include?(type)
    return { error: "preview_disabled" } if type == "Investment" && !user.preview_features_enabled?
    valid = case field
    when "ownership_percent"
      share = Zakat::AssessmentForm.decimal(value)
      share && share.between?(0, 100) && (type == "Depository" || share.positive?)
    when "eligibility" then type == "Depository" && %w[include exclude review].include?(value)
    when "purpose"
      if type == "Investment"
        saved = user.preferences&.dig("investment_zakat", date.iso8601) || {}
        assessment = InvestmentZakat::Assessment.new(user: user, date: date,
          purposes: saved.fetch("purposes", {}), ownership: saved.fetch("ownership", {}).transform_values(&:to_d),
          confirmed_equities: saved.fetch("equities", []))
        %w[trading long_term].include?(value) && assessment.purpose_positions.any? { |r| r.account.id == account.id && r.position_key == params["position_key"] }
      else
        AssetZakat::ACCOUNT_TYPES.include?(type) && AssetZakat::PURPOSES.include?(value)
      end
    when "acquisition" then AssetZakat::ACCOUNT_TYPES.include?(type) && AssetZakat::ACQUISITIONS.include?(value)
    when "trade_state" then AssetZakat::ACCOUNT_TYPES.include?(type) && AssetZakat::TRADE_STATES.include?(value)
    when "hawl_due_on" then AssetZakat::ACCOUNT_TYPES.include?(type) && AssetZakat.parse_date(value)
    end
    return { error: "invalid_answer" } unless valid
    return { error: "confirmation_required" } unless params["confirmed"] == true
    user.with_locked_preferences do |prefs|
      if type == "Depository"
        saved = Zakat::AssessmentForm.saved_settings(prefs, date).deep_dup
        saved["history_confirmed"] = false
        saved["assessment_date"] = date.iso8601
        key = field == "ownership_percent" ? "ownership" : field
        (saved[key] ||= {})[account.id] = value
        Zakat::AssessmentForm.save_settings(prefs, saved)
      elsif type == "Investment"
        dates = prefs["investment_zakat"] ||= {}
        saved = dates[date.iso8601] ||= {}
        if field == "ownership_percent"
          (saved["ownership"] ||= {})[account.id] = (share / 100).to_s("F")
        else
          (saved["purposes"] ||= {})[params["position_key"]] = value
        end
      else
        dates = prefs["asset_zakat"] ||= {}
        saved = dates[date.iso8601] ||= {}
        (saved[account.id] ||= {})[field] = value
      end
    end
    { status: "saved", account_id: account.id, date: date, field: field, value: value,
      next_step: "Re-fetch the report. An answer does not verify evidence or establish final liability." }
  rescue Date::Error, TypeError, KeyError
    { error: "invalid_date" }
  rescue ActiveRecord::RecordNotFound
    { error: "account_not_found" }
  end
end
