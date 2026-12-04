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
end
