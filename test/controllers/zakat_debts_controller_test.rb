require "test_helper"
class ZakatDebtsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:family_admin)
    sign_in @user
    ensure_tailwind_build
    @debt = @user.family.accounts.create!(owner: @user, name: "Debt test", classification: "liability", balance: 1000, currency: "USD", accountable: OtherLiability.new)
    @old_key = ENV["METALS_DEV_API_KEY"]
    ENV["METALS_DEV_API_KEY"] = "isolated-test-key"
    Zakat::MarketData.test_store = ActiveSupport::Cache::MemoryStore.new
    Zakat::MarketData.store.write(Zakat::MarketData.cache_key("gold", "XAU", "USD", Date.current), { "expires_at" => 1.hour.from_now.iso8601, "data" => { "price_per_gram" => "100", "currency" => "USD", "date" => Date.current.iso8601, "provider" => "Metals.Dev", "source" => "Isolated test fixture", "retrieved_at" => Time.current.iso8601 } })
    @user.with_locked_preferences { |p| p["cash_zakat_v1"] = { "currency" => "USD", "assessment_date" => Date.current.iso8601 } }
  end
  teardown do
    ENV["METALS_DEV_API_KEY"] = @old_key
    Zakat::MarketData.test_store = nil
  end
  test "native localized page discovers debt and defaults to no adjustment" do
    %w[en ar].each do |locale|
      get zakat_debts_path(locale: locale)
      assert_response :success
      assert_select "h1", text: I18n.t("zakat.debts.title", locale: locale)
      assert_select "#debt-#{@debt.id}", count: 1
      assert_select "input[name='debt_preview[enabled]'][checked]", count: 0
      assert_select "[data-controller='debt-simulator']", count: 1
    end
  end
  test "review persists separately and preserves finances original settings Pocket and Time Machine inputs" do
    get zakat_debts_path
    doc = Nokogiri::HTML(response.body)
    context = doc.at_css("#context_#{@debt.id}")["value"]
    before = [@debt.reload.attributes, Account.count, Balance.count, Entry.count, Transaction.count, @user.reload.preferences["cash_zakat_v1"], Zakat::Pocket.order(:id).map(&:attributes), Zakat::Reservation.order(:id).map(&:attributes)]
    patch zakat_debts_path, params: { account_id: @debt.id, debt: {context: context, choice: "include", responsibility: "50", outstanding_principal: "800", principal_due: "400", payments_due: "yes", repayment_affected: "yes", surplus_assets: "no", unpaid_confirmed: "1", not_deducted_elsewhere: "1"} }
    assert_response :redirect
    assert_equal "400.0", @user.reload.preferences.dig("zakat_debt_review_v1", "dated_reviews", Date.current.iso8601, @debt.id, "principal_due")
    assert_equal before, [@debt.reload.attributes, Account.count, Balance.count, Entry.count, Transaction.count, @user.preferences["cash_zakat_v1"], Zakat::Pocket.order(:id).map(&:attributes), Zakat::Reservation.order(:id).map(&:attributes)]
  end
  test "foreign accounts and malformed or stale reviews rejected" do
    before = @user.reload.preferences.deep_dup
    patch zakat_debts_path, params: { account_id: User.find(users(:empty).id).family.accounts.create!(owner: users(:empty), name: "Foreign debt", currency: "USD", balance: 1000, classification: "liability", accountable: OtherLiability.new).id, debt: { choice: "exclude" } }
    assert_response :not_found
    patch zakat_debts_path, params: { account_id: @debt.id, debt: { context: "stale", choice: "include", principal_due: "garbage" } }
    assert_response :unprocessable_entity
    assert_equal before, @user.reload.preferences
  end
  test "enabling preview never observes Pocket or changes original assessment" do
    before = [@user.reload.preferences["cash_zakat_v1"], Zakat::Pocket.order(:id).map(&:attributes), Zakat::Reservation.order(:id).map(&:attributes)]
    patch zakat_debts_path, params: { debt_preview: { enabled: "1" } }
    assert_response :redirect
    assert_equal true, @user.reload.preferences.dig("zakat_debt_review_v1", "enabled")
    assert_equal before, [@user.preferences["cash_zakat_v1"], Zakat::Pocket.order(:id).map(&:attributes), Zakat::Reservation.order(:id).map(&:attributes)]
  end
end
