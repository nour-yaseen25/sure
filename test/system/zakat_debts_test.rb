require "application_system_test_case"
class ZakatDebtsSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:family_admin)
    sign_in @user
    @old_key = ENV["METALS_DEV_API_KEY"]
    ENV["METALS_DEV_API_KEY"] = "isolated-debt-system-test"
    Zakat::MarketData.test_store = ActiveSupport::Cache::MemoryStore.new
    @date = Date.current
    @cash = @user.family.accounts.create!(owner: @user, name: "ISOLATED cash fixture", currency: "USD", balance: 50_000, accountable: Depository.new)
    @cash.balances.create!(date: @date-360, currency: "USD", balance: 50_000, start_cash_balance: 50_000, flows_factor: 1)
    @debt = @user.family.accounts.create!(owner: @user, name: "ISOLATED mortgage fixture", currency: "USD", balance: 320_000, classification: "liability", accountable: Loan.new(subtype: "mortgage"))
    @pocket = Zakat::Pocket.create!(user: @user, currency: "USD", target_date: @date+30, last_target: 1250)
    @pocket.reservations.create!(amount: 250, currency: "USD", reserved_on: @date, request_key: SecureRandom.uuid)
    choices = @user.accessible_accounts.historical.where(accountable_type: "Depository").pluck(:id).index_with { "exclude" }.merge(@cash.id => "include")
    @user.with_locked_preferences { |p| p["cash_zakat_v1"] = { "automatic_market_data_version" => 2, "assessment_date" => @date.iso8601, "currency" => "USD", "history_confirmed" => true, "ownership" => { @cash.id => "100" }, "eligibility" => choices } }
    gold = (@date-370..@date).index_with { BigDecimal("100") }
    Zakat::HistoricalMarketData.any_instance.stubs(:series).with("gold", "USD", anything).returns(gold)
    Zakat::MarketData.store.write(Zakat::MarketData.cache_key("gold", "XAU", "USD", @date), { "expires_at" => 1.hour.from_now.iso8601, "data" => { "price_per_gram" => "100", "currency" => "USD", "date" => @date.iso8601, "provider" => "ISOLATED fixture", "source" => "Test only", "retrieved_at" => Time.current.iso8601 } })
  end
  teardown do
    ENV["METALS_DEV_API_KEY"] = @old_key
    Zakat::MarketData.test_store = nil
  end
  test "review compare and simulator preserve original Hawl financial records Pocket and chart" do
    before = [@debt.reload.attributes, @cash.reload.attributes, Balance.count, Entry.count, Transaction.count, @pocket.reload.attributes, @pocket.reservations.map(&:attributes), @user.reload.preferences["cash_zakat_v1"]]
    visit zakat_path(locale: "en")
    assert_text "$1,250.00"
    click_link "Debts & Loans"
    assert_text "ISOLATED mortgage fixture"
    within("#debt-#{@debt.id}") do
      find("summary").click
      select "Review for inclusion", from: "Would you like to review this debt for deduction?"
      fill_in "What percentage of this debt is your responsibility?", with: "100"
      select "Yes", from: "Are repayments payable within this review period?"
      fill_in "Confirmed outstanding principal", with: "320000"
      fill_in "Eligible unpaid principal payable in the period", with: "12000"
      select "Yes", from: "Would paying Zakat affect your ability to repay this debt?"
      select "No", from: "Do you have other surplus assets available to repay it?"
      check "I verified these amounts are unpaid principal only, including any eligible arrears once."
      check "This principal has not already been deducted in another Zakat adjustment."
      click_button "Save debt review"
    end
    assert_text(/potentially deductible/i)
    Zakat::DebtAssessment.accounts_for(@user).where.not(id: @debt.id).each do |account|
      within("#debt-#{account.id}") do
        find("summary").click
        find("select[name='debt[choice]']").find("option[value='exclude']").select_option
        click_button "Save debt review"
      end
    end
    check "Enable optional provisional debt preview"
    click_button "Apply preference"
    assert_text "$950.00"
    assert_text "$1,250.00"
    find("summary", text: "Debt Impact Simulator").click
    find("input[data-debt-simulator-target=amount]").set("12000")
    assert_selector "[data-debt-simulator-target=after]", text: "$950.00"
    slider = find("input[data-debt-simulator-target=slider]")
    slider.send_keys(:right)
    assert_selector "[data-debt-simulator-target=deduction]", text: "$12,000.01"
    click_button "Reset simulation"
    assert_selector "[data-debt-simulator-target=after]", text: "$1,250.00"
    assert_equal before, [@debt.reload.attributes, @cash.reload.attributes, Balance.count, Entry.count, Transaction.count, @pocket.reload.attributes, @pocket.reservations.map(&:attributes), @user.reload.preferences["cash_zakat_v1"]]
    visit cash_zakat_path(locale: "en")
    assert_text "$1,250.00"
    assert_selector "[data-zakat-time-machine-target=canvas] svg path", minimum: 2
  end
  test "Arabic RTL mobile dark simulator and isolated review form render without overflow" do
    page.current_window.resize_to(390, 844)
    visit zakat_debts_path(locale: "ar")
    assert_text "الديون والقروض"
    assert_selector "[dir=rtl]"
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")
    page.execute_script("document.documentElement.dataset.theme='dark'")
    find("summary", text: "محاكي أثر الدين").click
    find("input[data-debt-simulator-target=amount]").set("45000")
    assert_selector "[data-debt-simulator-target=status]", text: "انخفض المال المعدّل"
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")
    page.save_screenshot(Rails.root.join("tmp/screenshots/smart-debt-ar-dark-#{SecureRandom.hex(4)}.png"))
  end
end
