require "test_helper"

class AssetZakatTest < ActiveSupport::TestCase
  setup do
    @date = Date.new(2025, 3, 4)
    @trade = {
      "purpose" => "resale", "acquisition" => "exchange", "trade_state" => "held",
      "hawl_due_on" => @date.iso8601, "ownership_percent" => "100"
    }
  end

  test "own use and rental exemptions do not require valuation or Hawl" do
    [ [ "personal", 100_000 ], [ "rental", 100_000 ], [ "business", 20_000 ], [ "personal", 20_000 ] ].each do |purpose, value|
      assert_equal 0, AssetZakat.decide({ "purpose" => purpose }, date: @date, market_value: value).potential
      assert_equal 0, AssetZakat.decide({ "purpose" => purpose }, date: @date, market_value: nil).potential
    end
  end

  test "trade contribution uses exact decimal value and beneficial share" do
    assert_equal 2500, decision(100_000).potential
    assert_equal 1250, decision(100_000, "ownership_percent" => "50").potential
    assert_equal 500, decision(20_000).potential
    assert_equal :provisional, decision(100_000).status
  end

  test "Hawl completes on the lunar anniversary of the original qualifying capital" do
    start = Zakat::HijriCalendar.to_date(1445, 8, 1)
    anniversary = Zakat::HijriCalendar.to_date(1446, 8, 1)
    answer = @trade.merge("hawl_started_on" => start.iso8601).except("hawl_due_on")
    assert_equal anniversary, AssetZakat.hawl_due_on(answer, date: anniversary - 1)
    assert_equal :hawl_incomplete, AssetZakat.decide(answer, date: anniversary - 1, market_value: 100_000).status
    assert_equal 2500, AssetZakat.decide(answer, date: anniversary, market_value: 100_000).potential
  end

  test "requires qualifying acquisition intent and continuing trade use" do
    %w[gift inheritance].each do |method|
      assert_equal :non_exchange, decision(nil, "acquisition" => method).status
    end
    assert_equal :changed, decision(nil, "trade_state" => "changed").status
    assert_equal :sold, decision(nil, "trade_state" => "sold").status
    assert_equal :personal, decision(100_000, "purpose" => "personal", "trade_state" => "sold").status
    assert_equal :hawl_incomplete, decision(nil, "hawl_due_on" => (@date + 1).iso8601).status
    assert_equal :hawl_required, decision(nil, "hawl_due_on" => nil).status
    assert_equal :valuation_required, decision(nil).status
    assert_equal :ownership_required, decision(100_000, "ownership_percent" => nil).status
    assert_equal :unsupported_profile, AssetZakat.decide(@trade, date: @date, market_value: 100_000, profile: "hanafi").status
  end

  private

    def decision(value, changes = {})
      AssetZakat.decide(@trade.merge(changes), date: @date, market_value: value)
    end
end
