require "test_helper"

class Zakat::HistoricalCashTest < ActiveSupport::TestCase
  setup do
    @user = users(:family_admin)
    @date = Date.current - 5
    @account = @user.family.accounts.create!(owner: @user, name: "Historical cash",
      currency: "USD", balance: 20_000, accountable: Depository.new)
    @account.entries.create!(name: "Opening", date: Date.current - 20, amount: 20_000,
      currency: "USD", entryable: Valuation.new(kind: "opening_anchor"))
    Account::MarketDataImporter.any_instance.stubs(:import_all)
    Account::SyncCompleteEvent.any_instance.stubs(:broadcast)
    sync
  end

  test "create edit and delete backdated transactions update the preview after SyncJob" do
    assert_equal BigDecimal("20000"), assessment.total
    entry = @account.entries.create!(name: "Historical expense", date: Date.current - 10,
      amount: 1000, currency: "USD", entryable: Transaction.new)
    entry.sync_account_later
    perform_pending_sync
    assert_equal BigDecimal("19000"), assessment.total

    entry.update!(amount: 2500)
    entry.sync_account_later
    perform_pending_sync
    assert_equal BigDecimal("17500"), assessment.total

    entry.destroy!
    entry.sync_account_later
    perform_pending_sync
    assert_equal BigDecimal("20000"), assessment.total
  end

  test "changing the assessment date reads the correct side of a transaction" do
    entry = @account.entries.create!(name: "Later expense", date: Date.current - 3,
      amount: 2000, currency: "USD", entryable: Transaction.new)
    entry.sync_account_later
    perform_pending_sync
    assert_equal BigDecimal("20000"), assessment.total
    assert_equal BigDecimal("18000"), assessment(date: Date.current - 2).total
  end

  test "published historical CSV transactions feed the same balance materialization" do
    import = @user.family.imports.create!(type: "TransactionImport", account: @account,
      raw_file_str: "date,name,amount\n#{(Date.current - 10).iso8601},Imported expense,600\n",
      date_col_label: "date", name_col_label: "name", amount_col_label: "amount",
      date_format: "%Y-%m-%d", amount_type_strategy: "signed_amount", signage_convention: "inflows_negative")
    import.generate_rows_from_csv
    import.reload
    Family.any_instance.expects(:sync_later).once
    import.publish
    assert import.reload.complete?, import.error.to_s
    assert_equal 1, import.entries.count
    # Execute the account child of the family sync requested by publish.
    sync
    assert_equal BigDecimal("19400"), assessment.total
  end

  private
    def sync
      @account.sync_later
      perform_pending_sync
    end

    def perform_pending_sync
      sync = @account.syncs.ordered.first
      SyncJob.perform_now(sync)
      assert sync.reload.completed?, sync.error.to_s
    end

    def assessment(date: @date)
      form = Zakat::AssessmentForm.new(assessment_date: date, currency: "USD", gold_mode: "manual",
        gold_price: "100", gold_date: date, gold_source: "Test quote, not market data",
        hawl_confirmed: true, ownership: { @account.id => "100" },
        eligibility: @user.accessible_accounts.pluck(:id).index_with { "exclude" }.merge(@account.id => "include"))
      result = Zakat::CashAssessment.new(user: @user, form: form, gold_quote: Zakat::GoldQuote.manual(form)).calculate
      assert result.complete?, [ result.issues, form.errors.full_messages ].inspect
      result
    end
end
