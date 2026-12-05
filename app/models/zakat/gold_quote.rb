class Zakat::GoldQuote
  TROY_OUNCE_GRAMS = BigDecimal("31.1034768")
  Quote = Data.define(:price_per_gram, :currency, :date, :source, :retrieved_at, :kind)
  Result = Data.define(:data, :error)

  def self.manual(form)
    price = Zakat::AssessmentForm.decimal(form.gold_price)
    return unless price&.positive? && form.gold_date && form.gold_source.present?
    price /= TROY_OUNCE_GRAMS if form.gold_unit == "troy_ounce"
    Quote.new(price_per_gram: price, currency: form.currency, date: form.gold_date,
      source: form.gold_source, retrieved_at: nil, kind: :manual)
  end

  def self.fetch(date, currency: "USD")
    key = ENV["METALS_DEV_API_KEY"]
    return Result.new(data: nil, error: :missing_key) if key.blank?
    current = date == Date.current
    params = { api_key: key }
    params.merge!(current ? { currency: currency, unit: "g" } : { start_date: (date - 5).iso8601, end_date: date.iso8601 })
    response = Faraday.new(url: "https://api.metals.dev") do |f|
      f.options.timeout = 15
      f.options.open_timeout = 5
    end.get(current ? "/v1/latest" : "/v1/timeseries", params)

    return Result.new(data: nil, error: :rate_limited) if response.status == 429
    return Result.new(data: nil, error: :invalid_key) if [ 401, 403 ].include?(response.status)
    return Result.new(data: nil, error: :unavailable) if response.status >= 500
    body = JSON.parse(response.body, decimal_class: BigDecimal)
    return Result.new(data: nil, error: :rate_limited) if body.is_a?(Hash) && body["error_code"] == 1203
    return Result.new(data: nil, error: :unsupported_currency) if body.is_a?(Hash) && body["error_code"] == 2103
    return Result.new(data: nil, error: :invalid_key) if response.status == 401 || body.is_a?(Hash) && body["error_code"] == 1101
    return Result.new(data: nil, error: :unavailable) unless response.success? && body.is_a?(Hash) && body["status"] == "success"
    return Result.new(data: nil, error: :malformed) unless body["currency"] == (current ? currency : "USD") && body["unit"] == (current ? "g" : "toz")

    if current
      # Latest separates metal and currency observation times. Older payloads
      # used a single timestamp; never date gold using the currency timestamp.
      timestamp = body.key?("timestamps") ? body.fetch("timestamps").fetch("metal") : body.fetch("timestamp")
      quoted_at = Time.iso8601(timestamp)
      quote_date = quoted_at.utc.to_date
      return Result.new(data: nil, error: :stale) if quoted_at < Time.current - 5.days || quoted_at > Time.current + 5.minutes
      price = Zakat::AssessmentForm.decimal(body.dig("metals", "gold"))
    else
      rates = body.fetch("rates")
      raise TypeError unless rates.is_a?(Hash)
      eligible = rates.filter_map do |day, row|
        parsed = Date.iso8601(day)
        [ parsed, row ] if parsed.between?(date - 5, date)
      end
      quote_date, row = eligible.max_by(&:first)
      return Result.new(data: nil, error: :missing_history) unless row
      raise TypeError unless row.is_a?(Hash) && Date.iso8601(row.fetch("date")) == quote_date
      price = Zakat::AssessmentForm.decimal(row.dig("metals", "gold"))
      price /= TROY_OUNCE_GRAMS if price
    end
    return Result.new(data: nil, error: :malformed) unless price&.positive?
    assessment_day = current ? quoted_at.in_time_zone.to_date : quote_date
    return Result.new(data: nil, error: :stale) unless assessment_day.between?(date - 5, date)

    Result.new(data: {
      "price_per_gram" => price.to_s("F"), "currency" => current ? currency : "USD",
      "date" => quote_date.iso8601, "quoted_at" => quoted_at&.iso8601,
      "retrieved_at" => Time.current.iso8601, "provider" => "Metals.Dev",
      "source" => "https://metals.dev/docs", "method" => "spot"
    }, error: nil)
  rescue Faraday::TimeoutError
    Result.new(data: nil, error: :timeout)
  rescue Faraday::Error => error
    timed_out = error.cause.is_a?(Timeout::Error) || error.wrapped_exception.is_a?(Timeout::Error)
    Result.new(data: nil, error: timed_out ? :timeout : :unavailable)
  rescue JSON::ParserError, KeyError, ArgumentError, TypeError, NoMethodError
    # Never log an exception/URL from an authenticated outbound request.
    Result.new(data: nil, error: :malformed)
  end
end
