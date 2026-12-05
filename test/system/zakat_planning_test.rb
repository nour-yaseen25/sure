require "application_system_test_case"

class ZakatPlanningTest < ApplicationSystemTestCase
  setup do
    @user = users(:family_admin)
    sign_in @user
    @old_key = ENV["METALS_DEV_API_KEY"]
    ENV["METALS_DEV_API_KEY"] = "isolated-system-fixture"
    Zakat::MarketData.test_store = ActiveSupport::Cache::MemoryStore.new
    @date = Date.current
    @start = @date-360
    account = @user.family.accounts.create!(owner: @user, name: "ISOLATED chart fixture", currency: "USD", balance: 30_000, accountable: Depository.new)
    account.balances.create!(date: @start, currency: "USD", balance: 30_000, start_cash_balance: 30_000, flows_factor: 1)
    choices = @user.accessible_accounts.historical.where(accountable_type: "Depository").pluck(:id).index_with { "exclude" }.merge(account.id => "include")
    @user.with_locked_preferences do |prefs|
      prefs["cash_zakat_v1"] = { "automatic_market_data_version" => 2, "assessment_date" => @date.iso8601,
        "currency" => "USD", "history_confirmed" => true, "ownership" => { account.id => "100" }, "eligibility" => choices }
    end
    @gold = (@start-5..@date).to_h { |day| [ day, BigDecimal((90+(day.jd%10)).to_s) ] }
    @gold[@date] = BigDecimal("100")
    Zakat::HistoricalMarketData.any_instance.stubs(:series).with("gold", "USD", anything).returns(@gold)
    key = Zakat::MarketData.cache_key("gold", "XAU", "USD", @date)
    Zakat::MarketData.store.write(key, { "expires_at" => 1.hour.from_now.iso8601,
      "data" => { "price_per_gram" => "100", "currency" => "USD", "date" => @date.iso8601, "provider" => "Isolated fixture", "source" => "Fixture", "retrieved_at" => Time.current.iso8601 } })
  end

  teardown do
    ENV["METALS_DEV_API_KEY"] = @old_key
    Zakat::MarketData.test_store = nil
  end

  test "chart ranges keyboard tooltip and missing evidence render without changing assessment" do
    visit cash_zakat_url(locale: "en")
    assert_selector "[data-zakat-time-machine-target=canvas] svg path", minimum: 2
    assert_text "Zakat Time Machine"
    assert_text "$750.00"
    click_button "30 days"
    assert_selector "button[data-days='30'][aria-pressed=true]"
    slider = find("[data-zakat-time-machine-target=cursor]")
    assert_equal "29", slider[:max]
    slider.send_keys(:left)
    assert_selector "output", text: "Gold per gram"
    assert_text "$750.00"
    page.save_screenshot(Rails.root.join("tmp/screenshots/zakat-time-machine.png"))
    @gold.reject! { |date, _| date.between?(@start+20, @start+30) }
    visit cash_zakat_url(locale: "en")
    assert_text "Insufficient historical data"
    assert_no_text "$750.00"
    assert_selector "[data-zakat-time-machine-target=canvas] svg"
    assert_text "Unavailable daily evidence begins"
  end

  test "pocket creates virtual reservation simulates edits and pauses in native UI" do
    visit zakat_pocket_url(locale: "en")
    assert_text "Your Zakat, prepared gradually."
    page.execute_script("document.querySelector('input[name=\"pocket[target_date]\"]').value=arguments[0]", (@date+4.months).iso8601)
    click_button "Create my Zakat plan"
    assert_text "$750.00"
    find("input[name='reservation[amount]']").set("250")
    click_button "Reserve virtually"
    assert_text "$250.00"
    assert_text "$500.00"
    assert_selector "[aria-label='Savings progress'][aria-valuenow='33']"
    find("summary", text: "Try adaptive planning").click
    page.execute_script("const input=document.querySelector('[data-zakat-pocket-simulation-target=cash]');input.value=48000;input.dispatchEvent(new Event('change',{bubbles:true}));")
    assert_selector "[data-zakat-pocket-simulation-target=result]", text: "$1,200.00"
    assert_equal 250, Zakat::Pocket.find_by!(user: @user).reserved
    find("summary", text: "Plan settings").click
    select "Weekly", from: "Saving frequency"
    select "Paused", from: "Plan status"
    within(find("select[name='pocket[status]']").find(:xpath, "ancestor::form")) { click_button "Save" }
    assert_button "Reserve virtually", disabled: true
    assert_text "plan is paused"
    page.save_screenshot(Rails.root.join("tmp/screenshots/zakat-pocket.png"))
    page.driver.browser.manage.window.resize_to(390, 844)
    visit zakat_pocket_url(locale: "ar")
    assert_selector "[dir=rtl]"
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
    page.execute_script("document.documentElement.dataset.theme='dark'")
    assert_selector ".form-field", style: { "background-color" => "rgb(23, 23, 23)" }
    page.save_screenshot(Rails.root.join("tmp/screenshots/zakat-pocket-ar-dark.png"))
  end
end
