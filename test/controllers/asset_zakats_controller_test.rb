require "test_helper"

class AssetZakatsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:family_admin)
    @property = accounts(:property)
    @date = Date.new(2025, 3, 4)
  end

  test "saves only dated assessment preferences and bulk answers fill blanks" do
    sign_in @user
    balance = @property.balance
    entries = @property.entries.count
    patch asset_zakat_path(date: @date), params: {
      account_id: @property.id, answer: { purpose: "rental", ownership_percent: "50" }
    }
    assert_redirected_to asset_zakat_path(date: @date)

    patch asset_zakat_path(date: @date), params: { bulk_purpose: "personal", bulk_full: "1" }
    assert_redirected_to asset_zakat_path(date: @date)
    answers = @user.reload.preferences.fetch("asset_zakat").fetch(@date.iso8601)
    assert_equal({ "purpose" => "rental", "ownership_percent" => "50" }, answers.fetch(@property.id))
    assert_equal "personal", answers.fetch(accounts(:vehicle).id).fetch("purpose")
    assert_equal balance, @property.reload.balance
    assert_equal entries, @property.entries.count
    get asset_zakat_path(date: @date)
    assert_response :success
    assert_includes response.body, "Rental asset is exempt"
  end

  test "inaccessible and non-asset accounts cannot receive answers" do
    sign_in users(:empty)
    get asset_zakat_path(date: @date)
    assert_response :success
    refute_includes response.body, @property.name
    patch asset_zakat_path(date: @date), params: { account_id: @property.id, answer: { purpose: "personal" } }
    assert_response :not_found

    sign_in @user
    patch asset_zakat_path(date: @date), params: { account_id: accounts(:loan).id, answer: { purpose: "personal" } }
    assert_response :not_found
  end

  test "invalid ownership does not replace a previous answer" do
    sign_in @user
    patch asset_zakat_path(date: @date), params: {
      account_id: @property.id, answer: { purpose: "rental", ownership_percent: "50" }
    }
    patch asset_zakat_path(date: @date), params: {
      account_id: @property.id, answer: { purpose: "personal", ownership_percent: "150" }
    }
    assert_redirected_to asset_zakat_path(date: @date)
    assert_equal "rental", @user.reload.preferences.dig("asset_zakat", @date.iso8601, @property.id, "purpose")
  end

  test "later assessments reuse acquisition facts and Hawl start without copying date-specific evidence" do
    sign_in @user
    first = @date - 1
    start = (@date - 360).iso8601
    patch asset_zakat_path(date: first), params: {
      account_id: @property.id, answer: { purpose: "resale", ownership_percent: "50",
        acquisition: "exchange", trade_state: "held", hawl_started_on: start, appraisal_amount: "100000" }
    }

    get asset_zakat_path(date: @date)
    assert_includes response.body, "Reused from an earlier assessment"
    assert_includes response.body, "Confirm whether this asset remained held for resale"
    patch asset_zakat_path(date: @date), params: {
      account_id: @property.id, answer: { trade_state: "held", ownership_percent: "25" }
    }
    dates = @user.reload.preferences.fetch("asset_zakat")
    later = dates.fetch(@date.iso8601).fetch(@property.id)
    assert_equal "resale", later.fetch("purpose")
    assert_equal "exchange", later.fetch("acquisition")
    assert_equal start, later.fetch("hawl_started_on")
    assert_equal "25", later.fetch("ownership_percent")
    assert_nil later["appraisal_amount"]
    assert_equal "50", dates.fetch(first.iso8601).fetch(@property.id).fetch("ownership_percent")
  end
end
