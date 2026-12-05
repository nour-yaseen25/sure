require "test_helper"

class ZakatPocketsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:family_admin)
    sign_in @user
    ensure_tailwind_build
    Zakat::MarketData.test_store = ActiveSupport::Cache::MemoryStore.new
    @account = @user.family.accounts.create!(owner: @user, name: "Pocket test cash", currency: "USD", balance: 48_000, accountable: Depository.new)
    @balance = @account.balances.create!(date: Date.current, currency: "USD", balance: 48_000, start_cash_balance: 48_000, flows_factor: 1)
    choices = @user.accessible_accounts.historical.where(accountable_type: "Depository").pluck(:id).index_with { "exclude" }.merge(@account.id => "include")
    @user.with_locked_preferences do |prefs|
      prefs["cash_zakat_v1"] = { "automatic_market_data_version" => 2, "currency" => "USD", "assessment_date" => (Date.current-20).iso8601,
        "ownership" => { @account.id => "100" }, "eligibility" => choices }
    end
    @old_key = ENV["METALS_DEV_API_KEY"]
    ENV["METALS_DEV_API_KEY"] = "isolated-test-key"
    key = Zakat::MarketData.cache_key("gold", "XAU", "USD", Date.current)
    Zakat::MarketData.store.write(key, { "expires_at" => 1.hour.from_now.iso8601,
      "data" => { "price_per_gram" => "100", "currency" => "USD", "date" => Date.current.iso8601, "provider" => "Metals.Dev", "source" => "Test fixture", "retrieved_at" => Time.current.iso8601 } })
  end

  teardown do
    ENV["METALS_DEV_API_KEY"] = @old_key
    Zakat::MarketData.test_store = nil
  end

  test "localized empty state and projection use current data independently of Overview date" do
    %w[en ar].each do |locale|
      get zakat_pocket_path(locale: locale)
      assert_response :success
      assert_select "h1", text: I18n.t("zakat.pocket.title", locale: locale)
    end
    create_plan
    get zakat_pocket_path(locale: "en")
    assert_response :success
    assert_select "p", text: "$1,200.00"
    assert_nil Zakat::CashAssessment.new(user: @user, form: Zakat::AssessmentForm.new(currency: "USD")).calculate.estimate
  end

  test "future personal deadlines recalculate savings and leave reservation dates non-future" do
    create_plan
    pocket = Zakat::Pocket.find_by!(user: @user)
    reservation = pocket.reservations.create!(amount: 250, currency: "USD", reserved_on: Date.current, request_key: SecureRandom.uuid)
    before = [ Account.count, Entry.count, Balance.count, Transaction.count, reservation.attributes, @user.reload.preferences.deep_dup ]
    deadline = Date.current.advance(months: 4)
    patch zakat_pocket_path, params: { pocket: { target_date: deadline.iso8601, frequency: "monthly", lock_version: pocket.reload.lock_version } }
    assert_response :redirect
    assert_equal deadline, pocket.reload.target_date
    assert_equal "personal", pocket.date_source
    assert_equal BigDecimal("237.5"), pocket.suggested(BigDecimal("1200"))
    get zakat_pocket_path
    assert_select "input[name='pocket[target_date]'][max='#{(Date.current + 100.years).iso8601}']"
    assert_select "input[name='reservation[reserved_on]'][max='#{Date.current.iso8601}']"
    patch zakat_pocket_path, params: { pocket: { frequency: "weekly", lock_version: pocket.reload.lock_version } }
    assert_response :redirect
    expected = (BigDecimal("950") / ((deadline - Date.current).to_f / 7).ceil).ceil(2)
    assert_equal expected, pocket.reload.suggested(BigDecimal("1200"))
    post zakat_pocket_reservations_path, params: { reservation: { amount: "100", reserved_on: Date.tomorrow.iso8601, request_key: SecureRandom.uuid } }
    assert_equal 250, pocket.reload.reserved
    assert_equal 1, pocket.reservations.count
    assert_equal before, [ Account.count, Entry.count, Balance.count, Transaction.count, reservation.reload.attributes, @user.reload.preferences ]
  end

  test "reservations are idempotent persistent editable removable and cannot mutate financial records" do
    create_plan
    pocket = Zakat::Pocket.find_by!(user: @user)
    before = [ Account.count, Balance.count, Entry.count, Transaction.count, @account.reload.attributes ]
    key = SecureRandom.uuid
    2.times { post zakat_pocket_reservations_path, params: { reservation: { amount: "400", reserved_on: Date.current.iso8601, request_key: key, currency: "EUR" } } }
    assert_response :redirect
    assert_equal 1, pocket.reservations.count
    reservation = pocket.reservations.sole
    assert_equal "USD", reservation.currency
    assert_equal 400, pocket.reserved
    patch zakat_pocket_reservation_path(reservation), params: { reservation: { amount: "500", lock_version: reservation.lock_version } }
    assert_equal 500, reservation.reload.amount
    patch zakat_pocket_reservation_path(reservation), params: { reservation: { amount: "900", lock_version: 0 } }
    assert_equal 500, reservation.reload.amount
    delete zakat_pocket_reservation_path(reservation), params: { lock_version: reservation.lock_version }
    assert_equal 0, pocket.reserved
    post zakat_pocket_reservations_path, params: { reservation: { amount: "400", reserved_on: Date.current.iso8601, request_key: key } }
    assert_equal 0, pocket.reserved
    assert_equal before, [ Account.count, Balance.count, Entry.count, Transaction.count, @account.reload.attributes ]
  end

  test "adaptive projection and simulation preserve reservations financial data and saved Overview" do
    create_plan
    pocket = Zakat::Pocket.find_by!(user: @user)
    pocket.reservations.create!(amount: 400, currency: "USD", reserved_on: Date.current, request_key: SecureRandom.uuid)
    before = [ Account.count, Entry.count, Balance.count, @user.reload.preferences.deep_dup ]
    get simulate_zakat_pocket_path, params: { cash: "64000" }
    assert_response :success
    assert_equal "$1,600.00", response.parsed_body["target"]
    assert_equal "$1,200.00", response.parsed_body["remaining"]
    assert_equal before, [ Account.count, Entry.count, Balance.count, @user.reload.preferences ]
    assert_nil pocket.reload.last_target
    @balance.update!(balance: 64_000, start_cash_balance: 64_000)
    get zakat_pocket_path
    assert_select "p", text: "$1,600.00"
    assert_equal 400, pocket.reserved
    assert_equal 1600, pocket.reload.last_target
  end

  test "below Nisab and unavailable market data do not consume saved reservations" do
    create_plan
    pocket = Zakat::Pocket.find_by!(user: @user)
    pocket.reservations.create!(amount: 100, currency: "USD", reserved_on: Date.current, request_key: SecureRandom.uuid)
    @balance.update!(balance: 100, start_cash_balance: 100)
    get zakat_pocket_path(locale: "en")
    assert_select "p", text: "$0.00"
    ENV["METALS_DEV_API_KEY"] = nil
    get zakat_pocket_path(locale: "en")
    assert_includes response.body, "current projection is unavailable"
    assert_select "a[href=?]", cash_zakat_path(date: Date.current, currency: "USD")
    assert_includes response.body, "Review Cash assessment"
    assert_equal 100, pocket.reserved
    get simulate_zakat_pocket_path, params: { cash: "30000" }
    assert_response :unprocessable_entity
  end

  test "paused plans reject reservation changes and currency changes are not accepted" do
    create_plan
    pocket = Zakat::Pocket.find_by!(user: @user)
    patch zakat_pocket_path, params: { pocket: { status: "paused", currency: "EUR", lock_version: pocket.lock_version } }
    assert_equal "paused", pocket.reload.status
    assert_equal "USD", pocket.currency
    post zakat_pocket_reservations_path, params: { reservation: { amount: "10", reserved_on: Date.current.iso8601, request_key: SecureRandom.uuid } }
    assert_equal 0, pocket.reservations.count
    patch zakat_pocket_path, params: { pocket: { status: "active", frequency: "weekly", lock_version: pocket.lock_version } }
    assert_equal "weekly", pocket.reload.frequency
    assert_equal "active", pocket.status
  end

  test "another user's reservation cannot be viewed changed or deleted" do
    other = Zakat::Pocket.create!(user: users(:empty), currency: "USD", target_date: Date.current+30)
    reservation = other.reservations.create!(amount: 99, currency: "USD", reserved_on: Date.current, request_key: SecureRandom.uuid)
    create_plan
    patch zakat_pocket_reservation_path(reservation), params: { reservation: { amount: "1", lock_version: 0 } }
    assert_response :not_found
    delete zakat_pocket_reservation_path(reservation), params: { lock_version: 0 }
    assert_response :not_found
    assert_equal 99, reservation.reload.amount
    assert_nil reservation.removed_at
  end

  test "invalid amounts and duplicate plan creation do not create allocations" do
    2.times { create_plan }
    pocket = Zakat::Pocket.find_by!(user: @user)
    assert_equal 1, Zakat::Pocket.where(user: @user).count
    %w[bad 0 -1 2.001].each do |amount|
      post zakat_pocket_reservations_path, params: { reservation: { amount: amount, reserved_on: Date.current.iso8601, request_key: SecureRandom.uuid } }
      assert_response :redirect
    end
    assert_equal 0, pocket.reservations.count
    delete zakat_pocket_path
    assert_not Zakat::Pocket.exists?(pocket.id)
  end

  test "live summary updates reuse Turbo without replacing editable reservation fields" do
    create_plan
    get zakat_pocket_path, headers: { "Accept" => "text/vnd.turbo-stream.html" }
    assert_response :success
    assert_select "turbo-stream[target=zakat-pocket-summary][action=replace]"
    assert_select "input[name='reservation[amount]']", count: 0
    assert_includes response.body, "$1,200.00"
  end

  test "Overview reporting currency changes do not rebase pocket currency or reservations" do
    create_plan
    pocket = Zakat::Pocket.find_by!(user: @user)
    pocket.reservations.create!(amount: 100, currency: "USD", reserved_on: Date.current, request_key: SecureRandom.uuid)
    @user.with_locked_preferences { |prefs| prefs["cash_zakat_v1"]["currency"] = "EUR" }
    get zakat_pocket_path
    assert_response :success
    assert_select "p", text: "$1,200.00"
    assert_equal "USD", pocket.reload.currency
    assert_equal 100, pocket.reserved
  end

  private
    def create_plan
      post zakat_pocket_path, params: { pocket: { frequency: "monthly", target_date: (Date.current+4.months).iso8601 } }
      assert_response :redirect
    end
end
