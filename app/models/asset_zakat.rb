module AssetZakat
  ACCOUNT_TYPES = %w[Property Vehicle].freeze
  PURPOSES = %w[personal rental business resale].freeze
  ACQUISITIONS = %w[exchange gift inheritance].freeze
  TRADE_STATES = %w[held changed sold].freeze
  RATE = BigDecimal("0.025")

  Decision = Data.define(:status, :wealth) do
    def potential
      wealth && wealth * RATE
    end
  end

  # Keep previously confirmed anniversaries for existing assessments.
  def self.hawl_due_on(answer, date:)
    start = parse_date(answer["hawl_started_on"])
    return Zakat::HijriCalendar.anniversary(start) if start && start <= date && start >= Entry.min_supported_date

    parse_date(answer["hawl_due_on"]) unless start
  end

  def self.decide(answer, date:, market_value:, profile: "shafii")
    return Decision.new(:unsupported_profile, nil) unless profile == "shafii"
    purpose = answer["purpose"]
    return Decision.new(:purpose_required, nil) unless PURPOSES.include?(purpose)
    return Decision.new(purpose.to_sym, 0.to_d) unless purpose == "resale"

    acquisition = answer["acquisition"]
    return Decision.new(:acquisition_required, nil) unless ACQUISITIONS.include?(acquisition)
    return Decision.new(:non_exchange, 0.to_d) unless acquisition == "exchange"

    state = answer["trade_state"]
    return Decision.new(:trade_state_required, nil) unless TRADE_STATES.include?(state)
    return Decision.new(state.to_sym, 0.to_d) unless state == "held"

    due_on = hawl_due_on(answer, date: date)
    return Decision.new(:hawl_required, nil) unless due_on
    return Decision.new(:hawl_incomplete, 0.to_d) if due_on > date

    share = decimal(answer["ownership_percent"])
    return Decision.new(:ownership_required, nil) unless share&.positive? && share <= 100
    return Decision.new(:valuation_required, nil) unless market_value&.positive?

    Decision.new(:provisional, market_value * share / 100)
  end

  def self.parse_date(value)
    Date.iso8601(value) if value.is_a?(String) && value.match?(/\A\d{4}-\d{2}-\d{2}\z/)
  rescue Date::Error
    nil
  end

  def self.decimal(value)
    number = BigDecimal(value.to_s, exception: false)
    number if number&.finite?
  end
end
