require "test_helper"

class Zakat::MarketDataTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    Zakat::MarketData.test_store = ActiveSupport::Cache::MemoryStore.new
  end

  teardown do
    Zakat::MarketData.test_store = nil
  end

  test "missing gold key never enqueues a request" do
    ClimateControl.modify(METALS_DEV_API_KEY: nil) do
      assert_no_enqueued_jobs only: ZakatMarketDataRefreshJob do
        result = Zakat::MarketData.new.gold(date: Date.current, currency: "USD")
        assert_equal :missing_key, result.error
      end
    end
  end

  test "deduplicates requests, refreshes in background and reuses fresh quotes" do
    ClimateControl.modify(METALS_DEV_API_KEY: "test-only") do
      date = Date.current
      data = { "price_per_gram" => "100", "currency" => "USD", "date" => date.iso8601,
        "provider" => "Metals.Dev", "source" => "https://metals.dev/docs", "retrieved_at" => Time.current.iso8601 }
      Zakat::GoldQuote.expects(:fetch).with(date, currency: "USD").once
        .returns(Zakat::GoldQuote::Result.new(data: data, error: nil))
      assert_enqueued_jobs 1, only: ZakatMarketDataRefreshJob do
        2.times { assert_equal :pending, Zakat::MarketData.new.gold(date: date, currency: "USD").status }
      end
      perform_enqueued_jobs only: ZakatMarketDataRefreshJob
      result = Zakat::MarketData.new.gold(date: date, currency: "USD")
      assert_equal :ready, result.status
      assert_equal "100", result.data["price_per_gram"]
    end
  end

  test "expired data remains marked stale while a refresh is queued" do
    ClimateControl.modify(METALS_DEV_API_KEY: "test-only") do
      key = Zakat::MarketData.cache_key("gold", "XAU", "USD", Date.current)
      Zakat::MarketData.store.write(key, { "data" => { "price_per_gram" => "100" }, "expires_at" => 1.minute.ago.iso8601 })
      result = Zakat::MarketData.new.gold(date: Date.current, currency: "USD")
      assert_equal :pending, result.status
      assert_equal "100", result.data["price_per_gram"]
    end
  end

  test "failures are cooled down and the quota applies across currencies" do
    ClimateControl.modify(METALS_DEV_API_KEY: "test-only", ZAKAT_METALS_MONTHLY_BUDGET: "1") do
      date = Date.current
      Zakat::GoldQuote.expects(:fetch).once.returns(Zakat::GoldQuote::Result.new(data: nil, error: :timeout))
      Zakat::MarketData.refresh("gold", "XAU", "USD", date)
      result = Zakat::MarketData.new.gold(date: date, currency: "USD")
      assert_equal :timeout, result.error
      Zakat::MarketData.refresh("gold", "XAU", "EUR", date)
      assert_equal :rate_limited, Zakat::MarketData.new.gold(date: date, currency: "EUR").error
    end
  end

  test "current cache is distinct from historical and jobs preserve the assessment timezone" do
    travel_to Time.utc(2026, 12, 4, 23, 30) do
      Time.use_zone("Asia/Tokyo") do
        date = Date.current
        assert_equal Date.new(2026, 12, 5), date
        ClimateControl.modify(METALS_DEV_API_KEY: "test-only") do
          key = Zakat::MarketData.cache_key("gold", "XAU", "USD", date)
          Zakat::GoldQuote.expects(:fetch).with(date, currency: "USD")
            .returns(Zakat::GoldQuote::Result.new(data: { "date" => date.iso8601 }, error: nil))
          Zakat::MarketData.new.gold(date: date, currency: "USD")
          job = enqueued_jobs.find { |queued| queued[:job] == ZakatMarketDataRefreshJob }
          assert_equal Time.zone.name, job[:args].last
          Time.use_zone("UTC") { perform_enqueued_jobs only: ZakatMarketDataRefreshJob }
          assert_equal :ready, Zakat::MarketData.new.gold(date: date, currency: "USD").status
          travel 1.day
          assert_not_equal key, Zakat::MarketData.cache_key("gold", "XAU", "USD", date)
        end
      end
    end
  end

  test "fetches FX through Sure without persisting rates or scheduling balance sync" do
    date = Date.current
    provider = mock("FX provider")
    ExchangeRate.stubs(:provider).returns(provider)
    ExchangeRate.stubs(:provider_name).returns("test_fx")
    quote = Provider::ExchangeRateConcept::Rate.new(date: date, from: "EUR", to: "USD", rate: "1.25")
    provider.expects(:fetch_exchange_rate).with(from: "EUR", to: "USD", date: date)
      .returns(Provider::Response.new(success?: true, data: quote, error: nil))
    counts = [ ExchangeRate.count, Account.count, Entry.count, Balance.count, Sync.count ]
    assert_no_enqueued_jobs do
      Zakat::MarketData.refresh("fx", "EUR", "USD", date)
    end
    assert_equal counts, [ ExchangeRate.count, Account.count, Entry.count, Balance.count, Sync.count ]
    converter = Zakat::CurrencyConverter.new(currency: "USD", date: date)
    result = converter.convert(BigDecimal("80"), from: "EUR")
    assert_equal BigDecimal("100"), result.amount
    assert_equal "test_fx", result.provider
    assert_equal :provider, result.source
  end
end
