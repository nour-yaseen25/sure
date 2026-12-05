require "test_helper"

class Assistant::Function::ZakatToolsTest < ActiveSupport::TestCase
  setup do
    @user = users(:family_admin)
    @report = Assistant::Function::GetZakatReport.new(@user)
    @answers = Assistant::Function::UpdateZakatAnswer.new(@user)
  end

  test "report reuses asset decisions and never finalizes aggregation" do
    @user.stubs(:preview_features_enabled?).returns(true)
    result = @report.call("date" => Date.current.iso8601)
    assert_nil result[:final_payable]
    assert_equal "provisional", result[:status]
    assert_equal @user.family.currency, result[:currency]
    expected = AssetZakat::Assessment.new(user: @user, date: Date.current, answers: {})
    assert_equal expected.rows.map { |r| r.decision.status }, result[:assets].map { |r| r[:status] }
    assert_equal "/zakat/cash?date=#{result[:date]}", result[:links][:cash]
    assert_equal "/zakat?date=#{result[:date]}", result[:links][:overview]
    assert_includes result[:categories], :cash
    assert_includes result[:categories], :debts
    assert result[:investments].key?(:outstanding_count)
  end

  test "historical and scenario requests preserve preferences and financial records" do
    before = @user.reload.preferences.deep_dup
    counts = [ Entry.count, Balance.count, Holding.count ]
    result = @report.call("date" => Date.yesterday.iso8601, "scenario_cash" => "10000")
    assert_equal "hypothetical", result.dig(:scenario, :status)
    assert_equal false, result.dig(:scenario, :records_modified)
    assert_equal before, @user.reload.preferences
    assert_equal counts, [ Entry.count, Balance.count, Holding.count ]
    assert_equal "invalid_scenario", @report.call("scenario_cash" => "NaN")[:error]
  end

  test "invalid assessment dates return errors" do
    [ "nonsense", Date.tomorrow.iso8601, "1800-01-01" ].each do |date|
      assert_equal "invalid_date", @report.call("date" => date)[:error]
    end
  end

  test "preview gate omits investment assessment" do
    @user.stubs(:preview_features_enabled?).returns(false)
    assert_equal({ status: "preview_disabled" }, @report.call[:investments])
  end

  test "ownership updates only assessment preferences and resets cash history confirmation" do
    account = @user.accessible_accounts.historical.where(accountable_type: "Depository").first!
    @user.with_locked_preferences { |p| p["cash_zakat_v1"] = { "history_confirmed" => true } }
    original = account.balance
    result = @answers.call("date" => Date.current.iso8601, "account_id" => account.id,
      "field" => "ownership_percent", "value" => "50", "confirmed" => true)
    assert_equal "saved", result[:status]
    saved = @user.reload.preferences.fetch("cash_zakat_v1")
    assert_equal "50", saved.dig("ownership", account.id)
    assert_equal false, saved["history_confirmed"]
    assert_equal original, account.reload.balance
  end

  test "invalid shares and inaccessible accounts cannot change answers" do
    account = @user.accessible_accounts.historical.where(accountable_type: "Depository").first!
    params = { "date" => Date.current.iso8601, "account_id" => account.id, "field" => "ownership_percent", "confirmed" => true }
    before = @user.reload.preferences.deep_dup
    %w[-1 101 NaN Infinity].each do |value|
      assert_equal "invalid_answer", @answers.call(params.merge("value" => value))[:error]
    end
    assert_equal "account_not_found", @answers.call(params.merge("account_id" => SecureRandom.uuid, "value" => "50"))[:error]
    assert_equal before, @user.reload.preferences
  end

  test "investment ownership uses a fraction and retains dated purposes" do
    @user.stubs(:preview_features_enabled?).returns(true)
    account = @user.accessible_accounts.historical.where(accountable_type: "Investment").first!
    params = { "date" => Date.current.iso8601, "account_id" => account.id, "field" => "ownership_percent", "value" => "40", "confirmed" => true }
    assert_equal "confirmation_required", @answers.call(params.merge("confirmed" => false))[:error]
    assert_equal "saved", @answers.call(params)[:status]
    assert_equal "0.4", @user.reload.preferences.dig("investment_zakat", Date.current.iso8601, "ownership", account.id)
    assert_equal "invalid_answer", @answers.call(params.merge("field" => "purpose", "value" => "trading", "position_key" => "unknown"))[:error]
  end

  test "asset purpose is saved separately for each date" do
    account = @user.accessible_accounts.historical.where(accountable_type: %w[Property Vehicle]).first!
    params = { "date" => Date.current.iso8601, "account_id" => account.id, "field" => "purpose", "value" => "personal", "confirmed" => true }
    assert_equal "confirmation_required", @answers.call(params.merge("confirmed" => false))[:error]
    assert_equal "saved", @answers.call(params)[:status]
    assert_equal "personal", @user.reload.preferences.dig("asset_zakat", Date.current.iso8601, account.id, "purpose")
    assert_nil @user.preferences.dig("asset_zakat", Date.yesterday.iso8601)
  end

  test "existing dispatcher invokes the report and serializes its result" do
    caller = Assistant::FunctionToolCaller.new([ @report ])
    request = Provider::LlmConcept::ChatFunctionRequest.new(id: "zakat", call_id: "zakat",
      function_name: "get_zakat_report", function_args: "{}")
    result = caller.fulfill_requests([ request ]).first
    assert_equal "provisional", result.function_result["status"]
    assert_nil result.function_result["final_payable"]
    assert result.function_result.to_json.present?
  end

  test "guests cannot save answers" do
    @user.stubs(:guest?).returns(true)
    assert_equal "forbidden", @answers.call[:error]
  end
end
