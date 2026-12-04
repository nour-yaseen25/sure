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

  test "requires explicit confirmation before applying a bulk purpose" do
    patch investment_zakat_path(date: @date), params: { answers: {
      bulk: "long_term", equities: { @key => "1" }
    } }
    assert_redirected_to investment_zakat_path(date: @date)
    assert_empty @user.reload.preferences.dig("investment_zakat", @date.iso8601, "purposes")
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
