class Zakat::MarketData
  Result = Data.define(:data, :status, :error)
  CURRENT_TTL = 12.hours
  HISTORY_TTL = 30.days
  COOLDOWN = 10.minutes
  class_attribute :test_store, default: nil
  attr_reader :results

  def self.store
    return test_store if test_store
    return @test_memory_store ||= ActiveSupport::Cache::MemoryStore.new if Rails.env.test?
    if ENV["REDIS_URL"].present?
      @store ||= ActiveSupport::Cache::RedisCacheStore.new(url: ENV["REDIS_URL"], namespace: "zakat_market_v2")
    else
      @store ||= ActiveSupport::Cache::FileStore.new(Rails.root.join("tmp/cache/zakat_market_v2"))
    end
  end

  def self.cache_key(kind, from, to, date)
    provider = kind == "gold" ? Digest::SHA256.hexdigest(ENV["METALS_DEV_API_KEY"].to_s).first(12) : ExchangeRate.provider_name
    [ "market_v2", kind, provider, date == Date.current ? "current" : "historical", from, to, date.iso8601 ].join("/")
  end

  def initialize
    @results = {}
  end

  def gold(date:, currency:)
    lookup("gold", "XAU", currency, date)
  end

  def fx(from:, to:, date:)
    return if from == to
    lookup("fx", from, to, date)
  end

  def self.refresh(kind, from, to, date)
    return unless %w[gold fx].include?(kind) && date <= Date.current
    currencies = Money::Currency.all_instances.map(&:iso_code)
    return unless currencies.include?(to) && (kind == "gold" || currencies.include?(from))
    key = cache_key(kind, from, to, date)
    return if store.read("#{key}/error")
    cached = store.read(key)
    return if cached && Time.iso8601(cached.fetch("expires_at")) > Time.current
    working = store.write("#{key}/working", true, expires_in: 1.minute, unless_exist: true)
    return unless working
    # The same lease covers queued and executing work. Workers never receive
    # credentials or account IDs, and every result is public market metadata.
    fetched = if kind == "gold"
      if ENV["METALS_DEV_API_KEY"].blank?
        Zakat::GoldQuote::Result.new(data: nil, error: :missing_key)
      elsif consume_gold_budget?
        Zakat::GoldQuote.fetch(date, currency: to)
      else
        Zakat::GoldQuote::Result.new(data: nil, error: :rate_limited)
      end
    else
      fetch_fx(from, to, date)
    end
    if fetched.data
      ttl = date == Date.current ? CURRENT_TTL : HISTORY_TTL
      expires_at = Time.current + ttl
      expires_at = [ expires_at, Time.iso8601(fetched.data["quoted_at"]) + 5.days ].min if fetched.data["quoted_at"]
      store.write(key, { "data" => fetched.data, "expires_at" => expires_at.iso8601 }, expires_in: HISTORY_TTL + 1.day)
      store.delete("#{key}/error")
    else
      cooldown = %i[invalid_key unsupported_currency].include?(fetched.error) ? 24.hours : (fetched.error == :rate_limited ? 1.hour : COOLDOWN)
      store.write("#{key}/error", fetched.error.to_s, expires_in: cooldown)
    end
  rescue StandardError
    # Keep credentials and provider exception payloads out of logs/jobs.
    store.write("#{key}/error", "unavailable", expires_in: COOLDOWN) if key
  ensure
    store.delete("#{key}/pending") if key && working
    store.delete("#{key}/working") if key && working
  end

  def self.consume_gold_budget?
    return false if ENV["METALS_DEV_API_KEY"].blank?
    # Shared monthly cap, not per user/currency. A plan with a higher allowance
    # can explicitly raise it without changing the refresh behavior.
    budget = Integer(ENV.fetch("ZAKAT_METALS_MONTHLY_BUDGET", "100"), exception: false)
    return false unless budget&.positive?
    key = "metals_budget/#{Digest::SHA256.hexdigest(ENV['METALS_DEV_API_KEY']).first(12)}/#{Time.current.utc.strftime('%Y-%m')}"
    store.write(key, 0, expires_in: 32.days, unless_exist: true, raw: true)
    count = store.increment(key, 1, expires_in: 32.days)
    count && count <= budget
  end

  def self.fetch_fx(from, to, date)
    provider = ExchangeRate.provider
    return Zakat::GoldQuote::Result.new(data: nil, error: :unavailable) unless provider
    response = provider.fetch_exchange_rate(from: from, to: to, date: date)
    return Zakat::GoldQuote::Result.new(data: nil, error: :unavailable) unless response.success?
    quote = response.data
    rate = Zakat::AssessmentForm.decimal(quote&.rate)
    quote_date = quote&.date
    return Zakat::GoldQuote::Result.new(data: nil, error: :malformed) unless rate&.positive? && quote.from == from && quote.to == to && quote_date.is_a?(Date)
    return Zakat::GoldQuote::Result.new(data: nil, error: :stale) unless quote_date.between?(date - 5, date)
    Zakat::GoldQuote::Result.new(data: {
      "rate" => rate.to_s("F"), "currency" => to, "from" => from, "date" => quote_date.iso8601,
      "provider" => ExchangeRate.provider_name, "retrieved_at" => Time.current.iso8601, "method" => "direct"
    }, error: nil)
  end

  private
    def lookup(kind, from, to, date)
      key = self.class.cache_key(kind, from, to, date)
      return results[key] if results.key?(key)
      if kind == "gold" && ENV["METALS_DEV_API_KEY"].blank?
        return results[key] = Result.new(data: nil, status: :missing, error: :missing_key)
      end
      cached = self.class.store.read(key)
      error = self.class.store.read("#{key}/error")
      fresh = cached && Time.iso8601(cached.fetch("expires_at")) > Time.current
      unless fresh || error
        if self.class.store.write("#{key}/pending", true, expires_in: 2.minutes, unless_exist: true)
          begin
            job = ZakatMarketDataRefreshJob.perform_later(kind, from, to, date.iso8601, Time.zone.name)
            raise ActiveJob::EnqueueError unless job
          rescue StandardError
            self.class.store.delete("#{key}/pending")
            error = "unavailable"
            self.class.store.write("#{key}/error", error, expires_in: COOLDOWN)
          end
        end
      end
      results[key] = Result.new(data: cached&.fetch("data"), status: fresh ? :ready : (error ? :missing : :pending), error: error&.to_sym)
    end
end
