require "test_helper"

class Zakat::HistoricalMarketDataTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    Zakat::MarketData.test_store = ActiveSupport::Cache::MemoryStore.new
    @from = Date.new(2023, 1, 1)
    @through = @from + 29
  end

  teardown { Zakat::MarketData.test_store = nil }

  test "documented 30 day response converts USD troy ounce gold to pure grams and caches through a job" do
    ClimateControl.modify(METALS_DEV_API_KEY: "test-only") do
      request = stub_request(:get, "https://api.metals.dev/v1/timeseries")
        .with(query: { api_key: "test-only", start_date: @from.iso8601, end_date: @through.iso8601 })
        .to_return(status: 200, body: payload.to_json)
      ZakatHawlMarketDataJob.perform_now("gold", "USD", @from.iso8601, @through.iso8601, "UTC")
      key = Zakat::HistoricalMarketData.key("gold", "USD", @from, @through)
      data = Zakat::MarketData.store.read(key)
      assert_equal BigDecimal("100"), BigDecimal(data.fetch("values").fetch(@from.iso8601))
      assert data["retrieved_at"].present?
      ZakatHawlMarketDataJob.perform_now("gold", "USD", @from.iso8601, @through.iso8601, "UTC")
      assert_requested request, times: 1
    end
  end

  test "bounded two block scheduling deduplicates and never performs inline provider calls" do
    ClimateControl.modify(METALS_DEV_API_KEY: "test-only") do
      Zakat::HistoricalMarketData.expects(:fetch_gold).never
      assert_enqueued_jobs 4, only: ZakatHawlMarketDataJob do
        2.times do
          reader = Zakat::HistoricalMarketData.new
          assert_empty reader.series("gold", "USD", from: @from, through: @from + 365)
          assert reader.pending
        end
      end
      enqueued_jobs.select { |job| job[:job] == ZakatHawlMarketDataJob }.each do |job|
        args = job[:args]
        assert_operator Date.iso8601(args[3]) - Date.iso8601(args[2]), :<, 30
        assert_not_includes args, "test-only"
      end
    end
  end

  test "missing key and quota prevent HTTP calls and expose a safe retryable error" do
    ClimateControl.modify(METALS_DEV_API_KEY: nil) do
      assert_no_enqueued_jobs do
        reader = Zakat::HistoricalMarketData.new
        reader.series("gold", "USD", from: @from, through: @through)
        assert_includes reader.errors, :missing_key
        assert_not reader.pending
      end
    end
    ClimateControl.modify(METALS_DEV_API_KEY: "test-only", ZAKAT_METALS_MONTHLY_BUDGET: "1") do
      assert Zakat::MarketData.consume_gold_budget?
      Zakat::HistoricalMarketData.refresh("gold", "USD", @from, @through)
      key = Zakat::HistoricalMarketData.key("gold", "USD", @from, @through)
      assert_nil Zakat::MarketData.store.read(key)
      assert_equal "rate_limited", Zakat::MarketData.store.read("#{key}/error")
    end
  end

  test "malformed units, future dates, and negative prices never become historical gold quotes" do
    ClimateControl.modify(METALS_DEV_API_KEY: "test-only") do
      stub_request(:get, /api.metals.dev/).to_return(status: 200, body: payload.merge("unit" => "g").to_json)
      Zakat::HistoricalMarketData.refresh("gold", "USD", @from, @through)
      key = Zakat::HistoricalMarketData.key("gold", "USD", @from, @through)
      assert_nil Zakat::MarketData.store.read(key)
      assert_equal "malformed", Zakat::MarketData.store.read("#{key}/error")
      Zakat::MarketData.store.clear
      bad = payload
      bad["rates"][@from.iso8601]["metals"]["gold"] = -1
      bad["rates"][(Date.current + 1).iso8601] = { "date" => (Date.current + 1).iso8601, "metals" => { "gold" => 1 } }
      stub_request(:get, /api.metals.dev/).to_return(status: 200, body: bad.to_json)
      assert_empty Zakat::HistoricalMarketData.fetch_gold(@from, @through)
    end
  end

  test "timeout is sanitized and cooled down without leaking provider request details" do
    ClimateControl.modify(METALS_DEV_API_KEY: "test-only") do
      request = stub_request(:get, /api.metals.dev/).to_timeout
      2.times { Zakat::HistoricalMarketData.refresh("gold", "USD", @from, @through) }
      key = Zakat::HistoricalMarketData.key("gold", "USD", @from, @through)
      assert_equal "unavailable", Zakat::MarketData.store.read("#{key}/error")
      assert_requested request, times: 1
    end
  end

  test "existing historical FX and five day freshness reuse prevent unnecessary provider calls" do
    known = (@from..@through).step(4).to_h { |date| [ date, BigDecimal("1.2") ] }
    assert_no_enqueued_jobs do
      reader = Zakat::HistoricalMarketData.new
      assert_equal known, reader.series("fx", "EUR", from: @from, through: @through, known: known)
      assert_not reader.pending
    end
  end

  test "historical Frankfurter range results stay in cache without writing financial data or exchange rates" do
    provider = mock("Sure FX provider")
    ExchangeRate.stubs(:provider).returns(provider)
    ExchangeRate.stubs(:provider_name).returns("test_fx")
    quote = Provider::ExchangeRateConcept::Rate.new(date: @from, from: "EUR", to: "USD", rate: "1.25")
    provider.expects(:fetch_exchange_rates).with(from: "EUR", to: "USD", start_date: @from, end_date: @through)
      .returns(Provider::Response.new(success?: true, data: [ quote ], error: nil))
    counts = [ ExchangeRate.count, Balance.count, Sync.count, Entry.count ]
    Zakat::HistoricalMarketData.refresh("fx", "EUR", @from, @through)
    key = Zakat::HistoricalMarketData.key("fx", "EUR", @from, @through)
    assert_equal "1.25", Zakat::MarketData.store.read(key).fetch("values").fetch(@from.iso8601)
    assert_equal counts, [ ExchangeRate.count, Balance.count, Sync.count, Entry.count ]
  end

  test "cache only planning never schedules historical requests" do
    ClimateControl.modify(METALS_DEV_API_KEY: "test-only") do
      assert_no_enqueued_jobs do
        reader = Zakat::HistoricalMarketData.new(refresh: false)
        assert_empty reader.series("gold", "USD", from: @from, through: @through)
      end
    end
  end

  private
    def payload
      { "status" => "success", "currency" => "USD", "unit" => "toz",
        "start_date" => @from.iso8601, "end_date" => @through.iso8601,
        "rates" => { @from.iso8601 => { "date" => @from.iso8601,
          "metals" => { "gold" => BigDecimal("3110.34768") } } } }
    end
end
