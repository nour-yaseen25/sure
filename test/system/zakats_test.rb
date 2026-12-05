require "application_system_test_case"

class ZakatsTest < ApplicationSystemTestCase
  setup do
    sign_in users(:family_admin)
  end

  test "market result refresh preserves unsaved ownership fields" do
    visit cash_zakat_url(locale: "en")
    input = find("input[name^='zakat[ownership]']", match: :first)
    input.set("43.5")
    page.execute_script("document.querySelector('turbo-frame#zakat-results').dataset.beforeRefresh = 'true'")
    page.execute_script(<<~JS)
      const element = document.querySelector('[data-controller="zakat-market-refresh"]');
      window.Stimulus.getControllerForElementAndIdentifier(element, "zakat-market-refresh").refresh();
    JS
    assert_no_selector "turbo-frame#zakat-results[data-before-refresh]"
    assert_equal "43.5", find("input[name^='zakat[ownership]']", match: :first).value
    assert_selector "turbo-frame#zakat-results h2", text: "Your Hawl journey"
  end

  test "cash preview renders at desktop and mobile widths" do
    visit cash_zakat_url(locale: "en")
    assert_selector "h1", text: "Zakat"
    assert_text "Review your accounts"
    assert_no_selector "details#zakat-advanced"
    %w[policy hawl_confirmed gold_mode gold_price gold_unit gold_date gold_source history_start_date].each do |field|
      assert_no_selector "[name='zakat[#{field}]']", visible: :all
    end
    assert_selector "input[name^='zakat[ownership]']"
    assert_selector "select[name^='zakat[eligibility]']"
    page.save_screenshot(Rails.root.join("tmp/screenshots/zakat-desktop.png"))
    page.driver.browser.manage.window.resize_to(390, 844)
    assert_selector "h1", text: "Zakat"
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth"), "Page must not overflow horizontally"
    page.save_screenshot(Rails.root.join("tmp/screenshots/zakat-mobile.png"))
    visit cash_zakat_url(locale: "ar")
    assert_selector "[dir=rtl]"
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth"), "Arabic must not overflow"
    page.save_screenshot(Rails.root.join("tmp/screenshots/zakat-arabic.png"))
    page.execute_script("document.documentElement.dataset.theme = 'dark'; document.documentElement.classList.add('dark')")
    assert_selector ".form-field", style: { "background-color" => "rgb(23, 23, 23)" }
    page.save_screenshot(Rails.root.join("tmp/screenshots/zakat-dark.png"))
  end
  test "automatic completed and missing evidence states show honest progress and estimates" do
    user = users(:family_admin)
    date = Date.current
    start = date - 360
    account = user.family.accounts.create!(owner: user, name: "UI historical cash", currency: "USD",
      balance: 50_000, accountable: Depository.new)
    account.balances.create!(date: start, currency: "USD", balance: 50_000, start_cash_balance: 50_000, flows_factor: 1)
    choices = user.accessible_accounts.historical.where(accountable_type: "Depository").pluck(:id).index_with { "exclude" }.merge(account.id => "include")
    user.with_locked_preferences do |prefs|
      prefs["cash_zakat_v1"] = { "automatic_market_data_version" => 2, "currency" => "USD",
        "assessment_date" => date.iso8601,
        "history_confirmed" => true, "ownership" => { account.id => "100" }, "eligibility" => choices }
    end
    gold = (start - 5..date).index_with { BigDecimal("100") }
    Zakat::HistoricalMarketData.any_instance.stubs(:series).with("gold", "USD", anything).returns(gold)
    Zakat::MarketData.test_store = ActiveSupport::Cache::MemoryStore.new
    ClimateControl.modify(METALS_DEV_API_KEY: "test-only") do
      key = Zakat::MarketData.cache_key("gold", "XAU", "USD", date)
      Zakat::MarketData.store.write(key, { "expires_at" => 1.hour.from_now.iso8601,
        "data" => { "price_per_gram" => "100", "currency" => "USD", "date" => date.iso8601,
          "provider" => "Metals.Dev", "source" => "https://metals.dev/docs", "retrieved_at" => Time.current.iso8601 } })
      page.driver.browser.manage.window.resize_to(1600, 1100)
      visit cash_zakat_url(locale: "en")
      assert_selector "[role=progressbar][aria-label='Hijri year progress'][aria-valuenow='100']"
      assert_text "$1,250.00"
      assert_text "Hawl completed under the preview policy"
      page.save_screenshot(Rails.root.join("tmp/screenshots/zakat-completed.png"))
      gold.reject! { |day, _| day.between?(start + 30, start + 40) }
      visit cash_zakat_url(locale: "en")
      assert_text "Insufficient historical data"
      assert_no_selector "[role=progressbar][aria-label='Hijri year progress']"
      assert_no_text "$1,250.00"
    end
  ensure
    Zakat::MarketData.test_store = nil
  end

  test "unified overview shows all category links at its selected date without horizontal overflow" do
    users(:family_admin).with_locked_preferences { |prefs| prefs["preview_features_enabled"] = true }
    date = Date.current - 7.days
    visit zakat_url(locale: "en", date: date.iso8601)
    assert_selector "h1", text: "Zakat Overview"
    assert_selector "a[data-category='cash'][href*='date=#{date.iso8601}']"
    assert_selector "a[data-category='investments'][href*='date=#{date.iso8601}']"
    assert_selector "a[data-category='property'][href*='date=#{date.iso8601}']"
    assert_selector "a[data-category='vehicle'][href*='date=#{date.iso8601}']"
    assert_text "Final payable"
    assert_selector "a[data-category=debts][href*='date=#{date.iso8601}']"
    page.driver.browser.manage.window.resize_to(390, 844)
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth"), "Overview must not overflow horizontally"
  end
end
