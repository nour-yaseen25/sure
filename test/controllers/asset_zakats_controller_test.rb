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
end
