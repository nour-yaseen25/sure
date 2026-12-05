require "test_helper"

class Zakat::GoldQuoteTest < ActiveSupport::TestCase
  test "manual ounce conversion remains precise and opt in" do
    form = Zakat::AssessmentForm.new(currency: "USD", gold_mode: "manual", gold_price: "3110.34768",
      gold_unit: "troy_ounce", gold_date: Date.current, gold_source: "Test quote")
    assert_equal BigDecimal("100"), Zakat::GoldQuote.manual(form).price_per_gram
    assert_equal BigDecimal("8500"), Zakat::Policies::CashPreview.nisab(BigDecimal("100"))
    assert_equal "provider", Zakat::AssessmentForm.new.gold_mode
    assert_nil Zakat::AssessmentForm.new.gold_price
  end

  test "current request uses the selected currency and grams without dividing again" do
    ClimateControl.modify(METALS_DEV_API_KEY: "test-only") do
      stub_request(:get, "https://api.metals.dev/v1/latest")
        .with(query: { api_key: "test-only", currency: "EUR", unit: "g" })
        .to_return(body: { status: "success", currency: "EUR", unit: "g",
          timestamp: Time.current.iso8601, metals: { gold: "87.123456789" } }.to_json)
      result = Zakat::GoldQuote.fetch(Date.current, currency: "EUR")
      assert_nil result.error
      assert_equal "87.123456789", result.data["price_per_gram"]
      assert_equal "EUR", result.data["currency"]
      assert_equal "Metals.Dev", result.data["provider"]
    end
  end

  test "current quote is accepted on the user's local day across UTC midnight" do
    travel_to Time.utc(2026, 12, 5, 1, 0) do
      Time.use_zone("America/Los_Angeles") do
        assert_equal Date.new(2026, 12, 4), Date.current
        ClimateControl.modify(METALS_DEV_API_KEY: "test-only") do
          stub_request(:get, %r{https://api.metals.dev/v1/latest})
            .to_return(body: { status: "success", currency: "USD", unit: "g",
              timestamp: Time.current.utc.iso8601, metals: { gold: "100" } }.to_json)
          result = Zakat::GoldQuote.fetch(Date.current)
          assert_nil result.error
          assert_equal "2026-12-05", result.data["date"]
        end
      end
    end
  end

  test "documented latest timestamps use the metal observation time" do
    ClimateControl.modify(METALS_DEV_API_KEY: "test-only") do
      metal_time = 2.minutes.ago
      request = stub_request(:get, "https://api.metals.dev/v1/latest")
        .with(query: { api_key: "test-only", currency: "USD", unit: "g" })
      request.to_return(body: { status: "success", currency: "USD", unit: "g",
        timestamps: { metal: metal_time.iso8601, currency: Time.current.iso8601 },
        metals: { gold: BigDecimal("121.6321") } }.to_json)
      result = Zakat::GoldQuote.fetch(Date.current)
      assert_nil result.error
      assert_equal "121.6321", result.data["price_per_gram"]
      assert_equal metal_time.iso8601, result.data["quoted_at"]
      assert_equal BigDecimal("10338.7285"), Zakat::Policies::CashPreview.nisab(BigDecimal(result.data["price_per_gram"]))

      request.to_return(body: { status: "success", currency: "USD", unit: "g",
        timestamps: { metal: 6.days.ago.iso8601, currency: Time.current.iso8601 }, metals: { gold: 100 } }.to_json)
      assert_equal :stale, Zakat::GoldQuote.fetch(Date.current).error

      request.to_return(body: { status: "success", currency: "USD", unit: "g",
        timestamps: { currency: Time.current.iso8601 }, metals: { gold: 100 } }.to_json)
      assert_equal :malformed, Zakat::GoldQuote.fetch(Date.current).error
    end
  end

  test "historical request picks the latest prior date and converts USD ounces" do
    date = Date.new(2025, 2, 10)
    ClimateControl.modify(METALS_DEV_API_KEY: "test-only") do
      stub_request(:get, "https://api.metals.dev/v1/timeseries")
        .with(query: { api_key: "test-only", start_date: (date - 5).iso8601, end_date: date.iso8601 })
        .to_return(body: { status: "success", currency: "USD", unit: "toz",
          rates: { (date - 1).iso8601 => { date: (date - 1).iso8601, metals: { gold: "3110.34768" } } } }.to_json)
      result = Zakat::GoldQuote.fetch(date, currency: "EUR")
      assert_nil result.error
      assert_equal "100.0", result.data["price_per_gram"]
      assert_equal "USD", result.data["currency"]
      assert_equal (date - 1).iso8601, result.data["date"]
    end
  end

  test "missing key, timeout, quotas and malformed responses are explicit" do
    ClimateControl.modify(METALS_DEV_API_KEY: nil) do
      assert_equal :missing_key, Zakat::GoldQuote.fetch(Date.current).error
    end
    ClimateControl.modify(METALS_DEV_API_KEY: "test-only") do
      request = stub_request(:get, %r{https://api.metals.dev/v1/latest})
      request.to_timeout
      assert_equal :timeout, Zakat::GoldQuote.fetch(Date.current).error
      request.to_return(status: 429, body: "{}")
      assert_equal :rate_limited, Zakat::GoldQuote.fetch(Date.current).error
      request.to_return(body: "[]")
      assert_equal :unavailable, Zakat::GoldQuote.fetch(Date.current).error
      request.to_return(body: { status: "success", currency: "USD", unit: "g",
        timestamp: Time.current.iso8601, metals: { gold: 0 } }.to_json)
      result = Zakat::GoldQuote.fetch(Date.current)
      assert_equal :malformed, result.error
      assert_nil result.data
    end
  end

  test "future, stale and missing historical quotes never become today's price" do
    ClimateControl.modify(METALS_DEV_API_KEY: "test-only") do
      request = stub_request(:get, %r{https://api.metals.dev/v1/latest})
      [ Time.current + 1.day, Time.current - 6.days ].each do |timestamp|
        request.to_return(body: { status: "success", currency: "USD", unit: "g",
          timestamp: timestamp.iso8601, metals: { gold: 100 } }.to_json)
        assert_equal :stale, Zakat::GoldQuote.fetch(Date.current).error
      end
      stub_request(:get, %r{https://api.metals.dev/v1/timeseries})
        .to_return(body: { status: "success", currency: "USD", unit: "toz", rates: {} }.to_json)
      assert_equal :missing_history, Zakat::GoldQuote.fetch(Date.current - 10).error
    end
  end

  test "non JSON HTTP failures are classified without exposing credentials" do
    ClimateControl.modify(METALS_DEV_API_KEY: "test-only-secret") do
      request = stub_request(:get, %r{https://api.metals.dev/v1/latest})
      { 401 => :invalid_key, 403 => :invalid_key, 429 => :rate_limited, 503 => :unavailable }.each do |status, expected|
        request.to_return(status: status, body: "<html>Upstream error</html>")
        result = Zakat::GoldQuote.fetch(Date.current)
        assert_equal expected, result.error
        assert_nil result.data
        assert_not_includes result.inspect, "test-only-secret"
      end
    end
  end

  test "wrong units and negative quotes are never used as grams" do
    ClimateControl.modify(METALS_DEV_API_KEY: "test-only") do
      request = stub_request(:get, %r{https://api.metals.dev/v1/latest})
      [ [ "toz", "100" ], [ "g", "-1" ] ].each do |unit, price|
        request.to_return(body: { status: "success", currency: "USD", unit: unit,
          timestamp: Time.current.iso8601, metals: { gold: price } }.to_json)
        result = Zakat::GoldQuote.fetch(Date.current)
        assert_equal :malformed, result.error
        assert_nil result.data
      end
    end
  end

  test "historical quotes outside the permitted window are never substituted" do
    date = Date.new(2025, 2, 10)
    ClimateControl.modify(METALS_DEV_API_KEY: "test-only") do
      request = stub_request(:get, %r{https://api.metals.dev/v1/timeseries})
      [ date + 1, date - 6 ].each do |quote_date|
        request.to_return(body: { status: "success", currency: "USD", unit: "toz",
          rates: { quote_date.iso8601 => { date: quote_date.iso8601, metals: { gold: "3110.34768" } } } }.to_json)
        result = Zakat::GoldQuote.fetch(date)
        assert_equal :missing_history, result.error
        assert_nil result.data
      end
      assert_not_requested :get, %r{https://api.metals.dev/v1/latest}
    end
  end

  test "invalid manual quotes and nonfinite ownership are rejected" do
    form = Zakat::AssessmentForm.new(currency: "USD", gold_mode: "manual", gold_price: "0", gold_date: Date.tomorrow,
      gold_source: "Test quote", ownership: { "account" => "NaN" })
    assert_not form.valid?
    assert form.errors[:gold_price].any?
    assert form.errors[:gold_date].any?
    assert form.errors[:base].any?
  end
end
