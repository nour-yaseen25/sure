require "test_helper"

class ZakatsControllerTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper
  setup do
    @user = users(:family_admin)
    sign_in @user
    Zakat::MarketData.test_store = ActiveSupport::Cache::MemoryStore.new
    ensure_tailwind_build
  end

  teardown { Zakat::MarketData.test_store = nil }

  test "page renders Sure components in English and Arabic" do
    get zakat_path(locale: "en")
    assert_response :success
    assert_select "h1", text: "Zakat Overview"
    assert_select "form#zakat-cash", count: 0
    get cash_zakat_path(locale: "en")
    assert_response :success
    assert_select "h1", text: "Cash Zakat"
    assert_select "[data-category]", count: 0
    assert_select "form[action=?]", cash_zakat_path(locale: "en")
    get zakat_path(locale: "ar")
    assert_response :success
    assert_select "[dir=rtl]"
  end

  test "overview category cards preserve the selected assessment date and link to details" do
    @user.with_locked_preferences { |prefs| prefs["preview_features_enabled"] = true }
    date = Date.current - 7.days
    @user.family.accounts.create!(owner: @user, name: "Unassessed crypto", currency: "USD",
      balance: 1_000, accountable: Crypto.new(subtype: "wallet"))
    get zakat_path(locale: "en", date: date.iso8601)
    assert_response :success
    assert_select "a[data-category='cash'][href=?]", cash_zakat_path(locale: "en", date: date, currency: @user.family.currency)
    assert_select "a[data-category='investments'][href=?]", investment_zakat_path(locale: "en", date: date)
    assert_select "a[data-category='property'][href=?]", asset_zakat_path(locale: "en", date: date, anchor: "asset-zakat-property")
    assert_select "a[data-category='vehicle'][href=?]", asset_zakat_path(locale: "en", date: date, anchor: "asset-zakat-vehicle")
    assert_includes response.body, I18n.t("zakat.overview.final_payable")
    assert_select "a[data-category=debts][href=?]", zakat_debts_path(locale: "en", date: date)
    assert_includes response.body, I18n.t("zakat.integration.pending.crypto")
  end

  test "historical cash edits preserve answers saved on another date" do
    account = @user.accessible_accounts.historical.where(accountable_type: "Depository").first!
    dates = [ Date.current - 7, Date.current ]
    dates.zip(%w[35 80]).each do |date, share|
      post cash_zakat_path, params: { zakat: { assessment_date: date.iso8601, currency: "USD",
        ownership: { account.id => share }, eligibility: { account.id => "include" } } }
      assert_response :success
    end

    get cash_zakat_path(date: dates.first.iso8601)
    assert_response :success
    assert_select "input[name=?][value='35']", "zakat[ownership][#{account.id}]"
  end

  test "overview reports invalid assessment dates instead of rendering incomplete totals" do
    get zakat_path(locale: "en", date: "not-a-date")
    assert_response :success
    assert_select "[role=alert]"
    assert_select "[data-category]", count: 0
  end

  test "saves only personal preferences and preserves financial records" do
    account = @user.family.accounts.create!(owner: @user, name: "Owned cash",
      balance: 50_000, currency: "USD", accountable: Depository.new)
    account.balances.create!(date: Date.current, currency: "USD", balance: 50_000, start_cash_balance: 50_000, flows_factor: 1)
    choices = @user.accessible_accounts.historical.where(accountable_type: "Depository").pluck(:id).index_with { "exclude" }.merge(account.id => "include")
    before = [ Account.count, Entry.count, Balance.count, Transaction.count, account.reload.attributes ]
    post zakat_path, params: { zakat: { assessment_date: Date.current.iso8601, currency: "USD",
      policy: "cash_preview", gold_mode: "manual", gold_price: "100", gold_unit: "gram",
      gold_date: Date.current.iso8601, gold_source: "Test quote", hawl_confirmed: "true",
      ownership: { account.id => "40" }, eligibility: choices } }
    assert_response :success
    assert_select "p", text: "$500.00", count: 0
    assert_equal "40", @user.reload.preferences.dig("cash_zakat_v1", "ownership", account.id)
    saved = @user.preferences.fetch("cash_zakat_v1")
    assert_equal false, saved["hawl_confirmed"]
    assert_equal "provider", saved["gold_mode"]
    assert_nil saved["gold_price"]
    assert_equal before, [ Account.count, Entry.count, Balance.count, Transaction.count, account.reload.attributes ]
  end

  test "rejects a private account in the same family" do
    private_account = @user.family.accounts.create!(owner: users(:family_member), name: "Unshared cash",
      balance: 1000, currency: "USD", accountable: Depository.new)
    private_account.account_shares.where(user: @user).delete_all
    assert_not @user.accessible_accounts.exists?(private_account.id)
    post zakat_path, params: { zakat: { assessment_date: Date.current.iso8601, currency: "USD",
      ownership: { private_account.id => "100" }, eligibility: { private_account.id => "include" } } }
    assert_response :unprocessable_entity
    assert_nil @user.reload.preferences["cash_zakat_v1"]
    assert_select "body", text: /Unshared cash/, count: 0
  end

  test "automatic background quote updates the private result frame without financial writes" do
    account = @user.family.accounts.create!(owner: @user, name: "Automatic cash", balance: 50_000,
      currency: "USD", accountable: Depository.new)
    account.balances.create!(date: Date.current, currency: "USD", balance: 50_000, start_cash_balance: 50_000, flows_factor: 1)
    choices = @user.accessible_accounts.historical.where(accountable_type: "Depository").pluck(:id).index_with { "exclude" }.merge(account.id => "include")
    @user.with_locked_preferences do |prefs|
      prefs["cash_zakat_v1"] = { "automatic_market_data_version" => 2, "currency" => "USD",
        "gold_mode" => "provider", "assessment_date" => Date.current.iso8601, "hawl_confirmed" => true,
        "ownership" => { account.id => "40" }, "eligibility" => choices }
    end
    before = [ Account.count, Entry.count, Balance.count, Transaction.count, ExchangeRate.count, account.reload.attributes ]
    data = { "price_per_gram" => "100", "currency" => "USD", "date" => Date.current.iso8601,
      "provider" => "Metals.Dev", "source" => "https://metals.dev/docs", "retrieved_at" => Time.current.iso8601 }
    ClimateControl.modify(METALS_DEV_API_KEY: "test-only") do
      Zakat::GoldQuote.expects(:fetch).once.returns(Zakat::GoldQuote::Result.new(data: data, error: nil))
      get cash_zakat_path
      assert_response :success
      assert_select "turbo-frame#zakat-results"
      assert_select "p", text: "$500.00", count: 0
      perform_enqueued_jobs only: ZakatMarketDataRefreshJob
      get cash_zakat_path, headers: { "Turbo-Frame" => "zakat-results" }
      assert_response :success
      assert_select "p", text: "$500.00", count: 0
      assert_select "p", text: "$8,500.00"
      assert_select "body", text: /test-only/, count: 0
      assert_equal before, [ Account.count, Entry.count, Balance.count, Transaction.count, ExchangeRate.count, account.reload.attributes ]
    end
  end

  test "unsupported gold quote currency uses USD gold with the working FX converter" do
    account = @user.family.accounts.create!(owner: @user, name: "Currency fallback cash", balance: 50_000,
      currency: "USD", accountable: Depository.new)
    account.balances.create!(date: Date.current, currency: "USD", balance: 50_000, start_cash_balance: 50_000, flows_factor: 1)
    ExchangeRate.where(from_currency: "USD", to_currency: "EUR", date: Date.current).delete_all
    ExchangeRate.create!(from_currency: "USD", to_currency: "EUR", date: Date.current, rate: "0.8")
    choices = @user.accessible_accounts.historical.where(accountable_type: "Depository").pluck(:id).index_with { "exclude" }.merge(account.id => "include")
    @user.with_locked_preferences do |prefs|
      prefs["cash_zakat_v1"] = { "automatic_market_data_version" => 2, "currency" => "EUR",
        "gold_mode" => "provider", "assessment_date" => Date.current.iso8601, "hawl_confirmed" => true,
        "ownership" => { account.id => "100" }, "eligibility" => choices }
    end
    ClimateControl.modify(METALS_DEV_API_KEY: "test-only") do
      unsupported = Zakat::MarketData.cache_key("gold", "XAU", "EUR", Date.current)
      usd = Zakat::MarketData.cache_key("gold", "XAU", "USD", Date.current)
      Zakat::MarketData.store.write("#{unsupported}/error", "unsupported_currency")
      Zakat::MarketData.store.write(usd, { "expires_at" => 1.hour.from_now.iso8601,
        "data" => { "price_per_gram" => "130", "currency" => "USD", "date" => Date.current.iso8601,
          "provider" => "Metals.Dev", "source" => "https://metals.dev/docs", "retrieved_at" => Time.current.iso8601 } })
      Zakat::GoldQuote.expects(:fetch).never
      get cash_zakat_path
      assert_response :success
      assert_select "p", text: Money.new(40_000, "EUR").format
      assert_select "p", text: Money.new(8840, "EUR").format
      assert_select "p", text: Money.new(1000, "EUR").format, count: 0
      assert_equal "100", @user.reload.preferences.dig("cash_zakat_v1", "ownership", account.id)
    end
  end

  test "old preferences keep ownership but open in automatic mode" do
    @user.with_locked_preferences do |prefs|
      prefs["cash_zakat_v1"] = { "currency" => "USD", "gold_mode" => "manual", "gold_price" => "0.000001",
        "ownership" => { "old-choice" => "40" }, "eligibility" => {} }
    end
    ClimateControl.modify(METALS_DEV_API_KEY: nil) do
      get cash_zakat_path
      assert_response :success
      assert_select "select[name='zakat[gold_mode]']", count: 0
      assert_select "input[name='zakat[gold_price]'][min]", count: 0
      assert_equal "40", @user.reload.preferences.dig("cash_zakat_v1", "ownership", "old-choice")
      assert_select "body", text: /test-only/, count: 0
    end
  end

  test "rejects another family's account without saving choices" do
    other = users(:empty).family.accounts.create!(owner: users(:empty), name: "Private",
      balance: 50_000, currency: "USD", accountable: Depository.new)
    post zakat_path, params: { zakat: { assessment_date: Date.current.iso8601, currency: "USD",
      ownership: { other.id => "100" }, eligibility: { other.id => "include" } } }
    assert_response :unprocessable_entity
    assert_nil @user.reload.preferences["cash_zakat_v1"]
    assert_select "body", text: /Private/, count: 0
  end
  test "automatic historical Hawl enables full cash estimate in read only Turbo streams" do
    date = Date.current
    start = date - 360
    account = @user.family.accounts.create!(owner: @user, name: "Verified historical cash", balance: 50_000,
      currency: "USD", accountable: Depository.new)
    account.balances.create!(date: start, currency: "USD", balance: 50_000, start_cash_balance: 50_000, flows_factor: 1)
    choices = @user.accessible_accounts.historical.where(accountable_type: "Depository").pluck(:id).index_with { "exclude" }.merge(account.id => "include")
    @user.with_locked_preferences do |prefs|
      prefs["cash_zakat_v1"] = { "automatic_market_data_version" => 2, "currency" => "USD",
        "gold_mode" => "provider", "assessment_date" => date.iso8601, "hawl_confirmed" => false,
        "history_confirmed" => true,
        "ownership" => { account.id => "100" }, "eligibility" => choices }
    end
    gold = (start - 5..date).index_with { BigDecimal("100") }
    Zakat::HistoricalMarketData.any_instance.stubs(:series).with("gold", "USD", anything).returns(gold)
    before = [ Account.count, Entry.count, Balance.count, Transaction.count, ExchangeRate.count, account.reload.attributes ]
    ClimateControl.modify(METALS_DEV_API_KEY: "test-only") do
      key = Zakat::MarketData.cache_key("gold", "XAU", "USD", date)
      Zakat::MarketData.store.write(key, { "expires_at" => 1.hour.from_now.iso8601,
        "data" => { "price_per_gram" => "100", "currency" => "USD", "date" => date.iso8601,
          "provider" => "Metals.Dev", "source" => "https://metals.dev/docs", "retrieved_at" => Time.current.iso8601 } })
      get cash_zakat_path, headers: { "Accept" => "text/vnd.turbo-stream.html" }
      assert_response :success
      assert_select "turbo-stream[action=replace][target=zakat-results]"
      assert_select "turbo-stream[action=replace][target=zakat-details]"
      assert_includes response.body, "$1,250.00"
      assert_includes response.body, "Hawl completed under the preview policy"
      assert_select "input[name^='zakat[ownership]']", count: 0
      assert_equal before, [ Account.count, Entry.count, Balance.count, Transaction.count, ExchangeRate.count, account.reload.attributes ]
    end
  end

  test "changing historical ownership invalidates the previous confirmation" do
    account = @user.accessible_accounts.historical.where(accountable_type: "Depository").first!
    @user.with_locked_preferences do |prefs|
      prefs["cash_zakat_v1"] = { "currency" => "USD", "assessment_date" => Date.current.iso8601,
        "history_confirmed" => true, "ownership" => { account.id => "100" }, "eligibility" => { account.id => "include" } }
    end
    post zakat_path, params: { zakat: { currency: "USD", assessment_date: Date.current.iso8601,
      history_confirmed: "1", ownership: { account.id => "50" }, eligibility: { account.id => "include" } } }
    assert_response :success
    assert_equal false, @user.reload.preferences.dig("cash_zakat_v1", "history_confirmed")
    assert_equal "50", @user.preferences.dig("cash_zakat_v1", "ownership", account.id)
  end
  test "normal interface exposes only automatic choices with sensible defaults" do
    %w[en ar].each do |locale|
      get cash_zakat_path(locale: locale)
      assert_response :success
      %w[policy gold_mode gold_price gold_unit gold_date gold_source hawl_confirmed history_start_date].each do |field|
        assert_select "[name='zakat[#{field}]']", count: 0
      end
      assert_select "details#zakat-advanced", count: 0
      assert_select "details#zakat-market"
      assert_select "details#zakat-market input, details#zakat-market select", count: 0
      assert_select "input[name='zakat[assessment_date]'][value=?]", Date.current.iso8601
      assert_select "select[name='zakat[currency]'] option[selected][value=?]", @user.family.currency
      assert_select "input[type=checkbox][name='zakat[history_confirmed]']"
    end
  end

  test "version two manual preferences cannot override automatic policy gold or Hawl" do
    account = @user.family.accounts.create!(owner: @user, name: "Legacy preferences cash", currency: "USD",
      balance: 50_000, accountable: Depository.new)
    account.balances.create!(date: Date.current, currency: "USD", balance: 50_000, start_cash_balance: 50_000, flows_factor: 1)
    choices = @user.accessible_accounts.historical.where(accountable_type: "Depository").pluck(:id).index_with { "exclude" }.merge(account.id => "include")
    @user.with_locked_preferences do |prefs|
      prefs["cash_zakat_v1"] = { "automatic_market_data_version" => 2, "currency" => "USD",
        "policy" => "shafii", "gold_mode" => "manual", "gold_price" => "0.000001",
        "gold_unit" => "troy_ounce", "gold_date" => "2099-01-01", "gold_source" => "Legacy override",
        "hawl_confirmed" => true, "history_confirmed" => true, "history_start_date" => Date.current.iso8601,
        "ownership" => { account.id => "100" }, "eligibility" => choices }
    end
    get cash_zakat_path(locale: "en")
    assert_response :success
    assert_select "input[name='zakat[history_confirmed]'][checked]", count: 0
    assert_select "turbo-frame#zakat-results p", text: /Confirm historical ownership and eligibility/
    assert_not_includes response.body, "Legacy override"
    # A GET does not rewrite the user's other preferences.
    assert_equal true, @user.reload.preferences.dig("cash_zakat_v1", "hawl_confirmed")
    post zakat_path, params: { zakat: { assessment_date: Date.current.iso8601, currency: "USD",
      policy: "hanbali", gold_mode: "manual", gold_price: "0.000001", gold_unit: "troy_ounce",
      gold_date: "2099-01-01", gold_source: "Submitted override", hawl_confirmed: "true",
      history_start_date: "2099-01-01", ownership: { account.id => "100" }, eligibility: { account.id => "include" } } }
    assert_response :success
    saved = @user.reload.preferences.fetch("cash_zakat_v1")
    assert_equal "cash_preview", saved["policy"]
    assert_equal "provider", saved["gold_mode"]
    assert_equal false, saved["hawl_confirmed"]
    assert_nil saved["history_start_date"]
    assert_nil saved["gold_price"]
    assert_nil saved["gold_date"]
    assert_nil saved["gold_source"]
    assert_not_includes response.body, "Submitted override"
  end
end
