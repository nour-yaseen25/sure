require "test_helper"

class Zakat::PocketTest < ActiveSupport::TestCase
  setup do
    @pocket = Zakat::Pocket.create!(user: users(:family_admin), currency: "USD", target_date: Date.new(2027, 5, 5))
  end

  test "virtual allocations preserve financial data and adapt without resetting reservations" do
    counts = [ Account.count, Entry.count, Balance.count, Transaction.count, ExchangeRate.count ]
    reserve("400")
    assert_equal BigDecimal("800"), @pocket.remaining(BigDecimal("1200"))
    assert_equal BigDecimal("1200"), @pocket.remaining(BigDecimal("1600"))
    assert_equal BigDecimal("200"), @pocket.suggested(BigDecimal("1200"), today: Date.new(2027, 1, 5))
    assert_equal BigDecimal("300"), @pocket.suggested(BigDecimal("1600"), today: Date.new(2027, 1, 5))
    assert_equal BigDecimal("400"), @pocket.reload.reserved
    assert_equal counts, [ Account.count, Entry.count, Balance.count, Transaction.count, ExchangeRate.count ]
  end

  test "calendar periods handle month ends weeks zero target and deadlines" do
    @pocket.update!(target_date: Date.new(2027, 3, 1))
    assert_equal 2, @pocket.periods(today: Date.new(2027, 1, 31))
    @pocket.update!(frequency: "weekly", target_date: Date.new(2027, 1, 9))
    assert_equal 2, @pocket.periods(today: Date.new(2027, 1, 1))
    assert_equal BigDecimal("0"), @pocket.progress(0)
    assert_equal 0, @pocket.periods(today: Date.new(2027, 1, 10))
    assert_equal BigDecimal("123"), @pocket.suggested(BigDecimal("123"), today: Date.new(2027, 1, 10))
    @pocket.update!(status: "paused")
    assert_nil @pocket.suggested(123)
    @pocket.status = "active"
    @pocket.target_date = nil
    assert_nil @pocket.suggested(123)
  end

  test "overfunding removal and unavailable projections preserve actual reserved amounts" do
    reservation = reserve("1300")
    assert_equal 100, @pocket.progress(1200)
    assert_equal 0, @pocket.remaining(1200)
    assert_nil @pocket.remaining(nil)
    assert_nil @pocket.suggested(nil)
    reservation.update!(removed_at: Time.current)
    assert_equal 0, @pocket.reserved
    assert @pocket.reservations.exists?(request_key: reservation.request_key)
  end

  test "stable currency and decimal date and note validation" do
    @pocket.currency = "EUR"
    assert_not @pocket.valid?
    @pocket.reload
    [ "0", "-1", "NaN", "Infinity", "invalid", "1.001" ].each do |amount|
      assert_not @pocket.reservations.build(amount: amount, currency: "USD", reserved_on: Date.current, request_key: SecureRandom.uuid).valid?, amount
    end
    assert_not @pocket.reservations.build(amount: 10, currency: "EUR", reserved_on: Date.current, request_key: SecureRandom.uuid).valid?
    assert_not @pocket.reservations.build(amount: 10, currency: "USD", reserved_on: Date.tomorrow, request_key: SecureRandom.uuid).valid?
    assert_not @pocket.reservations.build(amount: 10, currency: "USD", reserved_on: Date.current, request_key: SecureRandom.uuid, note: "x" * 501).valid?
  end

  test "adaptive metadata changes only when the rounded projection changes" do
    @pocket.observe!(1200)
    @pocket.observe!(1600)
    assert_equal 1200, @pocket.previous_target
    assert_equal 1600, @pocket.last_target
    version = @pocket.lock_version
    @pocket.observe!(1600)
    @pocket.observe!(nil)
    assert_equal version, @pocket.reload.lock_version
    assert_equal 1600, @pocket.last_target
  end

  private
    def reserve(amount)
      @pocket.reservations.create!(amount: amount, currency: "USD", reserved_on: Date.current, request_key: SecureRandom.uuid)
    end
end
