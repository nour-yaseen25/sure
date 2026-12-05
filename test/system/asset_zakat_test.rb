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
      find("summary", text: "Fill unanswered fields across both sections").click
      select "Personal use", from: "Original acquisition purpose"
      check "Confirm full ownership for assets with no ownership answer"
      click_button "Save answers"
      assert_text "Answers saved for this date"
      assert_text "No recorded value"

      visit asset_zakat_path(date: @date)
      assert_selector "html[data-theme='#{theme}']", visible: :all
      find("summary", text: "Fill unanswered fields across both sections").click
      select "Personal use", from: "Original acquisition purpose"
      check "Confirm full ownership for assets with no ownership answer"
      click_button "Save answers"
      within(asset_card(@home)) do
        assert_text "Asset contribution $0.00"
        assert_no_text "Confirmed lunar year completion date"
      end

      edit_vehicle do
        select "Resale", from: "Original acquisition purpose"
        select "Purchase or qualifying exchange", from: "How did you acquire it?"
        select "Held for resale through this date", from: "What happened to the trade asset by this date?"
        fill_in "Confirmed lunar year completion date", with: @date
        check "Confirm this recorded value reflects fair market value on the assessment date"
      end
      within(asset_card(@vehicle)) { assert_text "Potential contribution $500.00" }

      page.refresh
      assert_text "Awaiting combined Nisab check"
      within(asset_card(@vehicle)) { assert_text "Potential contribution $500.00" }
      find("summary", text: "Recorded value by assessment date").click
      assert_selector "meter", count: 1
      assert_text "No recorded value"
      assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")
      if ENV["ZAKAT_SCREENSHOTS"] == "1"
        page.save_screenshot(Rails.root.join("tmp", "asset-zakat-#{theme}-#{width}.png"))
      end

      @vehicle.entries.valuations.find_by!(date: @date).update!(amount: 25_000)
      page.refresh
      within(asset_card(@vehicle)) { assert_text "Confirm a dated market value" }
      edit_vehicle { check "Confirm this recorded value reflects fair market value on the assessment date" }
      within(asset_card(@vehicle)) { assert_text "Potential contribution $625.00" }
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

    def edit_vehicle
      within(asset_card(@vehicle)) do
        find("summary", text: "Edit saved answers").click
        yield
        click_button "Save answers"
      end
      assert_text "Answers saved for this date"
    end
end
