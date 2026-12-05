require "application_system_test_case"

class AssetZakatSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:family_admin)
    @date = Date.new(2025, 3, 4)
    @home = create_asset(Property.new, "Demo home", 100_000)
    @vehicle = create_asset(Vehicle.new(make: "Demo", model: "Trade"), "Demo trade vehicle", 20_000)
  end

  { "light" => 1400, "dark" => 390 }.each do |theme, width|
    test "saves dated assessments on #{theme} at #{width}px" do
      @user.update!(theme: theme)
      sign_in @user
      page.current_window.resize_to(width, 1000)
      visit asset_zakat_path(date: @date - 1)
      save_bulk
      assert_text "Answers saved for this date"
      assert_text "No recorded value"

      visit asset_zakat_path(date: @date)
      assert_selector "html[data-theme='#{theme}']", visible: :all
      assert_text "Reused from an earlier assessment"
      within(asset_card(@home)) do
        assert_text "Asset contribution $0.00"
        assert_no_text "Hawl start date"
      end

      edit_vehicle do
        select "Resale", from: "Original acquisition purpose"
        select "Purchase or qualifying exchange", from: "How did you acquire it?"
        select "Held for resale through this date", from: "What happened to the trade asset by this date?"
        fill_in "Hawl start date", with: @date - 360
      end
      within(asset_card(@vehicle)) { assert_text "Potential contribution $500.00" }

      page.refresh
      assert_text "Awaiting combined Nisab check"
      within(asset_card(@vehicle)) { assert_text "Potential contribution $500.00" }
      assert_selector '[data-controller="donut-chart"] svg', visible: :all
      assert_text "$20,000.00 × 100% × 2.5% = $500.00"
      assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")
      if ENV["ZAKAT_SCREENSHOTS"] == "1"
        page.save_screenshot(Rails.root.join("tmp", "asset-zakat-#{theme}-#{width}.png"))
      end

      @vehicle.entries.valuations.find_by!(date: @date).update!(amount: 25_000)
      page.refresh
      within(asset_card(@vehicle)) { assert_text "Potential contribution $625.00" }

      within(asset_card(@vehicle)) do
        find("summary", text: "Market value", exact_text: true).click
        find("summary", text: "Update market value for this date").click
        fill_in "Assessment-date appraisal (USD)", with: 30_000
        click_button "Save market value"
      end
      within(asset_card(@vehicle)) { assert_text "Potential contribution $750.00" }
      page.refresh
      within(asset_card(@vehicle)) { assert_text "Potential contribution $750.00" }
      assert_equal 25_000, @vehicle.entries.valuations.find_by!(date: @date).amount
    end
  end

  private

    def create_asset(accountable, name, amount)
      account = @user.family.accounts.create!(name: name, owner: @user, accountable: accountable,
        currency: "USD", balance: amount)
      account.entries.create!(name: "Recorded market value", date: @date, currency: "USD", amount: amount, entryable: Valuation.new)
      account
    end

    def asset_card(account)
      find("article", text: account.name)
    end

    def save_bulk
      select "Personal use", from: "bulk_purpose"
      check "bulk_full"
      click_button "Save bulk answers"
    end

    def edit_vehicle
      within(asset_card(@vehicle)) do
        find("summary", text: "Edit saved answers").click
        yield
        click_button "Save answers"
      end
      assert_text "Answers saved for this date"
    end
end
