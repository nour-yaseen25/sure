class Zakat::HistoricalMarketData
  BLOCK_DAYS = 30
  ANCHOR = Date.new(1970, 1, 1)
  MAX_ENQUEUES = 2
  attr_reader :pending, :errors

  def initialize(refresh: true)
    @refresh = refresh
    @pending = false
    @errors = []
    @enqueued = 0
  end

  def self.blocks(from, through)
    first = ANCHOR + ((from - ANCHOR).to_i / BLOCK_DAYS) * BLOCK_DAYS
    result = []
    while first <= through
      result << [ first, [ first + BLOCK_DAYS - 1, Date.current - 1 ].min ]
      first += BLOCK_DAYS
    end
    result.select { |a, b| a <= b }
  end

  def self.key(kind, currency, from, through)
    provider = kind == "gold" ? Digest::SHA256.hexdigest(ENV["METALS_DEV_API_KEY"].to_s).first(12) : ExchangeRate.provider_name
    [ "hawl_history_v1", kind, provider, currency, from.iso8601, through.iso8601 ].join("/")
  end

  def series(kind, currency, from:, through:, known: {})
    dates = (from..through).to_a
    # Reuse existing per-date quotes before requesting any historical blocks.
    keys = dates.map { |date| Zakat::MarketData.cache_key(kind, kind == "gold" ? "XAU" : currency, "USD", date) }
    cached = Zakat::MarketData.store.read_multi(*keys)
    values = known.dup
    keys.zip(dates).each do |key, date|
      entry = cached[key]
      next unless entry && Time.iso8601(entry.fetch("expires_at")) > Time.current
      row = entry["data"]
      observed = Date.iso8601(row.fetch("date"))
      number = Zakat::AssessmentForm.decimal(row[kind == "gold" ? "price_per_gram" : "rate"])
      values[observed] = number if number&.positive? && observed <= date
    end
    self.class.blocks(from, through).each do |first, last|
      requested = [ first, from ].max..[ last, through ].min
      next if requested.all? { |date| ((date - 5)..date).any? { |day| values.key?(day) } }
      key = self.class.key(kind, currency, first, last)
      block = Zakat::MarketData.store.read(key)
      if block
        block.fetch("values").each { |day, value| values[Date.iso8601(day)] = BigDecimal(value) }
      else
        queue_block(key, kind, currency, first, last)
      end
    end
    if @refresh && through == Date.current && !values.key?(through)
      result = kind == "gold" ? Zakat::MarketData.new.gold(date: through, currency: "USD") : Zakat::MarketData.new.fx(from: currency, to: "USD", date: through)
      if result&.status == :ready
        row = result.data
        number = Zakat::AssessmentForm.decimal(row[kind == "gold" ? "price_per_gram" : "rate"])
        observed = Date.iso8601(row["date"])
        values[observed] = number if number&.positive? && observed <= through
      else
        @pending ||= result&.status == :pending
        errors << result.error if result&.error
      end
    end
    values
  end

  def self.refresh(kind, currency, from, through)
    return unless %w[gold fx].include?(kind) && through < Date.current && through >= from && (through - from).to_i < BLOCK_DAYS
    return unless Money::Currency.all_instances.any? { |c| c.iso_code == currency }
    return if kind == "gold" && currency != "USD"
    key = self.key(kind, currency, from, through)
    return if Zakat::MarketData.store.read(key) || Zakat::MarketData.store.read("#{key}/error")
    working = Zakat::MarketData.store.write("#{key}/working", true, expires_in: 2.minutes, unless_exist: true)
    return unless working
    values = kind == "gold" ? fetch_gold(from, through) : fetch_fx(currency, from, through)
    Zakat::MarketData.store.write(key, { "values" => values, "retrieved_at" => Time.current.iso8601 }, expires_in: 30.days)
  rescue StandardError => error
    # Provider URLs and exception payloads can include credentials.
    code = error.is_a?(Zakat::HistoricalMarketData::Unavailable) ? error.code : :unavailable
    Zakat::MarketData.store.write("#{key}/error", code.to_s, expires_in: 1.hour) if key
  ensure
    if key && working
      Zakat::MarketData.store.delete("#{key}/pending")
      Zakat::MarketData.store.delete("#{key}/working")
    end
  end

  class Unavailable < StandardError
    attr_reader :code
    def initialize(code)
      @code = code
      super(code.to_s)
    end
  end

  def self.fetch_gold(from, through)
    raise Unavailable.new(:missing_key) if ENV["METALS_DEV_API_KEY"].blank?
    raise Unavailable.new(:rate_limited) unless Zakat::MarketData.consume_gold_budget?
    response = Faraday.new(url: "https://api.metals.dev") do |f|
      f.options.timeout = 15
      f.options.open_timeout = 5
    end.get("/v1/timeseries", api_key: ENV["METALS_DEV_API_KEY"], start_date: from.iso8601, end_date: through.iso8601)
    raise Unavailable.new(:rate_limited) if response.status == 429
    raise Unavailable.new(:invalid_key) if [ 401, 403 ].include?(response.status)
    raise Unavailable.new(:unavailable) unless response.success?
    body = JSON.parse(response.body, decimal_class: BigDecimal)
    raise Unavailable.new(:rate_limited) if body["error_code"] == 1203
    raise Unavailable.new(:malformed) unless body["status"] == "success" && body["currency"] == "USD" && body["unit"] == "toz" && body["rates"].is_a?(Hash)
    body["rates"].each_with_object({}) do |(day, row), values|
      date = Date.iso8601(day)
      next unless date.between?(from, through)
      price = Zakat::AssessmentForm.decimal(row.dig("metals", "gold"))
      next unless row["date"] == day && price&.positive?
      values[day] = (price / Zakat::GoldQuote::TROY_OUNCE_GRAMS).to_s("F")
    end
  end

  def self.fetch_fx(currency, from, through)
    provider = ExchangeRate.provider
    raise Unavailable.new(:unavailable) unless provider
    response = provider.fetch_exchange_rates(from: currency, to: "USD", start_date: from, end_date: through)
    raise Unavailable.new(:unavailable) unless response.success?
    Array(response.data).each_with_object({}) do |row, values|
      rate = Zakat::AssessmentForm.decimal(row.rate)
      next unless row.from == currency && row.to == "USD" && row.date.between?(from, through) && rate&.positive?
      values[row.date.iso8601] = rate.to_s("F")
    end
  end

  private
    def queue_block(key, kind, currency, first, last)
      error = Zakat::MarketData.store.read("#{key}/error")
      if error
        errors << error.to_sym
        return
      end
      if kind == "gold" && ENV["METALS_DEV_API_KEY"].blank?
        errors << :missing_key
        return
      end
      return unless @refresh
      @pending = true
      return if @enqueued >= MAX_ENQUEUES
      if Zakat::MarketData.store.write("#{key}/pending", true, expires_in: 5.minutes, unless_exist: true)
        job = ZakatHawlMarketDataJob.perform_later(kind, currency, first.iso8601, last.iso8601, Time.zone.name)
        raise ActiveJob::EnqueueError unless job
        @enqueued += 1
      end
    rescue StandardError
      Zakat::MarketData.store.delete("#{key}/pending")
      errors << :unavailable
    end
end
