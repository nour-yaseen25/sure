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
    assert_match(/No share positions need an investment-purpose answer/, response.body)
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
    assert_select "details summary", text: /Saved ownership: 60%.*Edit/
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
    assert_match(/Long-term saved: 1/, response.body)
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
