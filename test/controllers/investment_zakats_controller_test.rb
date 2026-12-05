require "test_helper"

class InvestmentZakatsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:family_admin)
    @account = accounts(:investment)
    @security = securities(:aapl)
    @date = Date.new(2025, 3, 1)
    @key = InvestmentZakat::Assessment.position_key(@account.id, @security.id)
    @account.holdings.create!(security: @security, date: @date, currency: "USD", qty: 2, price: 100, amount: 200)
    @user.update!(preferences: @user.preferences.merge("preview_features_enabled" => true))
    sign_in @user
  end

  test "uses dated evidence for each supported position and leaves other answers intact" do
    cases = [
      [ "equity", "stock", "trading", { company_payment: "unpaid" }, "5.00" ],
      [ "equity", "stock", "long_term", { company_payment: "unpaid", zakatable_assets: "120" }, "3.00" ],
      [ "equity", "etf", nil, { purpose: "long_term", composition_verified: "1", company_payment: "unpaid",
        zakatable_assets: "80" }, "2.00" ],
      [ "fixed_income", "bond", nil, { recoverable: "1", principal: "160" }, "4.00" ],
      [ "fixed_income", "etf", nil, { recoverable: "1", composition_verified: "1", principal: "240" }, "6.00" ]
    ]
    @security.prices.create!(date: @date, price: 100, currency: "USD")
    cases.each do |asset_class, subclass, purpose, report, expected|
      @security.update!(asset_class: asset_class, asset_sub_class: subclass)
      patch investment_zakat_path(date: @date), params: { answers: {
        ownership: { @account.id => "100" }, purposes: { @key => purpose.to_s }
      } }
      patch investment_zakat_path(date: @date), params: { reported_evidence: report.merge(key: @key,
        source: "Dated reviewed statement", hawl_due_on: @date.iso8601) }
      follow_redirect!
      assert_select "#investment-zakat-summary", text: /\$#{Regexp.escape(expected)}\b/
      assert_match "Dated reviewed statement", response.body
      assert_equal "1.0", @user.reload.preferences.dig("investment_zakat", @date.iso8601, "ownership", @account.id)
    end
  end

  test "accepts dated deposit evidence and rejects unauthorized or malformed evidence" do
    deposit = @user.family.accounts.create!(name: "Dated deposit", owner: @user, currency: "USD", balance: 0,
      accountable: Investment.new(subtype: "fd"))
    patch investment_zakat_path(date: @date), params: { answers: { ownership: { deposit.id => "100" } } }
    evidence = { key: deposit.id, source: "Deposit statement", hawl_due_on: @date.iso8601,
      wrapper_verified: "1", recoverable: "1", principal: "1000", permissible_returns: "25" }
    patch investment_zakat_path(date: @date), params: { reported_evidence: evidence }
    follow_redirect!
    assert_select "#investment-zakat-summary", text: /\$25\.63/
    saved = @user.reload.preferences.dig("investment_zakat", @date.iso8601, "reported_evidence")
    [ evidence.merge(principal: "-100"), evidence.merge(key: "forged") ].each do |invalid|
      patch investment_zakat_path(date: @date), params: { reported_evidence: invalid }
      follow_redirect!
      assert_select "[role=alert]", text: /Evidence was not saved/
      assert_equal saved, @user.reload.preferences.dig("investment_zakat", @date.iso8601, "reported_evidence")
    end
  end

  test "uses confirmed stored bond cost and shows zero only after a verified timing exclusion" do
    @security.update!(asset_class: "fixed_income", asset_sub_class: "bond")
    holding = @account.holdings.find_by!(date: @date, security: @security)
    holding.set_manual_cost_basis!(80)
    @account.balances.create!(date: @date, currency: "USD", balance: 200, start_non_cash_balance: 200)
    patch investment_zakat_path(date: @date), params: { answers: { ownership: { @account.id => "100" } } }
    record = { key: @key, source: "Broker statement", recoverable: "1", use_stored_cost: "1" }

    patch investment_zakat_path(date: @date), params: { reported_evidence: record.merge(hawl_due_on: @date.iso8601) }
    follow_redirect!
    assert_select "#investment-zakat-summary", text: /\$4\.00/

    holding.set_manual_cost_basis!(85)
    get investment_zakat_path(date: @date)
    assert_select "#investment-zakat-summary", text: /No estimate yet/

    patch investment_zakat_path(date: @date), params: { reported_evidence: record.merge(hawl_due_on: (@date + 1).iso8601) }
    follow_redirect!
    assert_select "#investment-zakat-summary", text: /\$0\.00/
    assert_match(/Excluded this date/, response.body)
  end

  test "recalculates foreign statement evidence when its dated exchange rate becomes available" do
    @account.update!(currency: "EUR")
    @security.update!(asset_class: "fixed_income", asset_sub_class: "bond")
    patch investment_zakat_path(date: @date), params: { answers: { ownership: { @account.id => "100" } } }
    patch investment_zakat_path(date: @date), params: { reported_evidence: {
      key: @key, source: "Foreign statement", recoverable: "1", principal: "1000", hawl_due_on: @date.iso8601
    } }
    follow_redirect!
    assert_select "#investment-zakat-summary", text: /No estimate yet/
    assert_match(/statement currency and your reporting currency/, response.body)

    ExchangeRate.create!(date: @date, from_currency: "EUR", to_currency: @user.family.currency, rate: 1.2)
    get investment_zakat_path(date: @date)
    assert_select "#investment-zakat-summary", text: /\$30\.00/
  end

  test "renders a provisional assessment and saves a confirmed bulk answer" do
    get investment_zakat_path(date: @date)
    assert_response :success
    assert_select "h1", "Investment Zakat"
    assert_select "input[name=?]", "answers[equities][#{@key}]"

    patch investment_zakat_path(date: @date), params: { answers: {
      bulk: "long_term", confirm_bulk: "1", estimate: "1",
      equities: { @key => "1", "forged" => "1" }, ownership: { @account.id => "50", "forged" => "100" }
    } }
    assert_redirected_to investment_zakat_path(date: @date)
    saved = @user.reload.preferences.dig("investment_zakat", @date.iso8601)
    assert_equal({ @key => "long_term" }, saved["purposes"])
    assert_equal({ @account.id => "0.5" }, saved["ownership"])
    assert_equal [ @key ], saved["equities"]
    assert_equal true, saved["estimate"]
  end

  test "keeps saved purposes and instrument confirmations when a snapshot is temporarily unavailable" do
    patch investment_zakat_path(date: @date), params: { answers: {
      bulk: "long_term", equities: { @key => "1" }
    } }
    @account.holdings.where(date: @date).delete_all

    patch investment_zakat_path(date: @date), params: { answers: { estimate: "1" } }

    saved = @user.reload.preferences.dig("investment_zakat", @date.iso8601)
    assert_equal({ @key => "long_term" }, saved["purposes"])
    assert_equal [ @key ], saved["equities"]
    assert_equal true, saved["estimate"]
  end

  test "applies a selected bulk purpose without a second checkbox" do
    patch investment_zakat_path(date: @date), params: { answers: {
      bulk: "long_term", equities: { @key => "1" }
    } }
    assert_redirected_to investment_zakat_path(date: @date)
    assert_equal({ @key => "long_term" }, @user.reload.preferences.dig("investment_zakat", @date.iso8601, "purposes"))
    follow_redirect!
    assert_select "[role=status]", text: /Assessment answers saved\. The bulk choice filled 1 unanswered share position\./
  end

  test "explains an invalid joint percentage without changing saved answers" do
    patch investment_zakat_path(date: @date), params: { answers: { ownership_mode: "full" } }
    saved = @user.reload.preferences.dig("investment_zakat", @date.iso8601)
    patch investment_zakat_path(date: @date), params: { answers: { ownership_mode: "joint", joint_percent: "150" } }
    assert_redirected_to investment_zakat_path(date: @date)
    follow_redirect!
    assert_select "[role=alert]", text: /Answers were not saved/
    assert_equal saved, @user.reload.preferences.dig("investment_zakat", @date.iso8601)
  end

  test "hides stock questions when all dated positions are funds" do
    @security.update!(asset_class: "fixed_income", asset_sub_class: "etf")
    patch investment_zakat_path(date: @date), params: { answers: { ownership_mode: "full", bulk: "long_term", estimate: "1" } }
    follow_redirect!
    assert_select "select[name='answers[bulk]']", count: 0
    assert_select "input[type=checkbox][name='answers[estimate]']", count: 0
    assert_select "select[name^='answers[purposes]']", count: 0
    assert_equal true, @user.reload.preferences.dig("investment_zakat", @date.iso8601, "estimate")
  end

  test "reports zero matches without success when a fund-only assessment already has ownership" do
    @security.update!(asset_class: "fixed_income", asset_sub_class: "etf")
    patch investment_zakat_path(date: @date), params: { answers: {
      ownership: { @account.id => "60" }, estimate: "1"
    } }
    saved = @user.reload.preferences.dig("investment_zakat", @date.iso8601)

    patch investment_zakat_path(date: @date), params: { answers: { ownership_mode: "full", bulk: "trading" } }
    follow_redirect!
    assert_match(/applied to zero positions/, response.body)
    assert_match(/applied to zero accounts/, response.body)
    assert_select "[role=status]", text: /Assessment answers saved/, count: 0
    assert_select "select[name='answers[ownership_mode]']", count: 0
    assert_match(/Saved ownership: 60%/, response.body)
    assert_select "button[aria-label=?]", "Edit #{@account.name}"
    assert_equal saved, @user.reload.preferences.dig("investment_zakat", @date.iso8601)

    get investment_zakat_path(date: @date)
    assert_select "[role=status]", text: /Assessment answers saved/, count: 0
    assert_select "input[name=?][value=?]", "answers[ownership][#{@account.id}]", "60.0"
  end

  test "shows the saved trading and long-term counts instead of an empty bulk control" do
    patch investment_zakat_path(date: @date), params: { answers: {
      ownership_mode: "full", bulk: "long_term", equities: { @key => "1" }
    } }
    follow_redirect!
    assert_select "select[name='answers[bulk]']", count: 0
    assert_select "select[name=?] option[selected][value=?]", "answers[purposes][#{@key}]", "long_term"
    assert_match(/Long-term investing/, response.body)
  end

  test "offers earlier purposes for recognized shares and carries them only after confirmation" do
    @security.update!(asset_class: "equity", asset_sub_class: "stock")
    patch investment_zakat_path(date: @date - 1), params: { answers: { ownership_mode: "full" } }
    @account.holdings.create!(security: @security, date: @date - 1, currency: "USD", qty: 2, price: 100, amount: 200)
    patch investment_zakat_path(date: @date - 1), params: { answers: { bulk: "long_term" } }
    get investment_zakat_path(date: @date)
    assert_select "input[name='answers[reuse_purposes]']"
    assert_select "select[name=?] option[selected][value=long_term]", "answers[purposes][#{@key}]", count: 0

    patch investment_zakat_path(date: @date), params: { answers: { reuse_purposes: "1" } }
    follow_redirect!
    assert_select "select[name=?] option[selected][value=long_term]", "answers[purposes][#{@key}]"
    assert_empty @user.reload.preferences.dig("investment_zakat", @date.iso8601, "ownership")
    assert_select "input[name='answers[reuse_purposes]']", count: 0
  end

  test "rejects future and malformed dates" do
    get investment_zakat_path(date: "unparseable")
    assert_response :bad_request
    get investment_zakat_path(date: Date.tomorrow)
    assert_response :bad_request
  end

  test "applies confirmed joint ownership and persists the individual override on reload" do
    patch investment_zakat_path(date: @date), params: { answers: {
      ownership_mode: "joint", joint_percent: "40", confirm_ownership: "1",
      ownership: { @account.id => "60" }, bulk: "trading", confirm_bulk: "1", equities: { @key => "1" }
    } }
    assert_redirected_to investment_zakat_path(date: @date)
    follow_redirect!
    assert_response :success
    assert_select "input[name=?][value=?]", "answers[ownership][#{@account.id}]", "60.0"
    assert_select "select[name=?] option[selected][value=?]", "answers[purposes][#{@key}]", "trading"
    assert_equal "0.6", @user.reload.preferences.dig("investment_zakat", @date.iso8601, "ownership", @account.id)
  end

  test "keeps ownership exceptions out of the bulk confirmation" do
    patch investment_zakat_path(date: @date), params: { answers: {
      ownership_mode: "full", confirm_ownership: "1", ownership_exceptions: { @account.id => "1", "forged" => "1" }
    } }
    assert_redirected_to investment_zakat_path(date: @date)
    follow_redirect!
    assert_select "input[id=?][checked]", "ownership_exception_#{@account.id}"
    saved = @user.reload.preferences.dig("investment_zakat", @date.iso8601)
    assert_nil saved["ownership"][@account.id]
    assert_equal [ @account.id ], saved["ownership_exceptions"]
  end
end
