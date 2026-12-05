require "test_helper"

class Zakat::HawlTrackerTest < ActiveSupport::TestCase
  test "twelve Hijri months are required at the exact anniversary in both year lengths" do
    [ Date.new(2023, 7, 19), Date.new(2024, 7, 8) ].each do |start|
      finish = Zakat::HijriCalendar.anniversary(start)
      before = track(start, finish - 1)
      assert_equal :in_progress, before.status
      assert_equal 1, before.remaining_days
      assert_not before.completed?
      after = track(start, finish)
      assert after.completed?
      assert_equal 100, after.progress
      assert_equal 0, after.remaining_days
    end
  end

  test "exact Nisab qualifies and a confirmed dip restarts the clock" do
    start = Date.new(2024, 1, 1)
    points = points_for(start, start + 20)
    points[10] = point(start + 10, 8499)
    result = track(start, start + 20, points)
    assert_equal :in_progress, result.status
    assert_equal start + 11, result.start_date
    assert_equal [ start + 10 ], result.interruptions
    interrupted = track(start, start + 10, points.first(11))
    assert_equal :interrupted, interrupted.status
    assert_nil interrupted.progress
    below = track(start, start, [ point(start, 8499) ])
    assert_equal :below_nisab, below.status
  end

  test "missing balance or gold never means zero or a completed Hawl" do
    start = Date.new(2023, 7, 19)
    finish = Zakat::HijriCalendar.anniversary(start)
    points = points_for(start, finish)
    points.delete_at(50)
    points[100] = Zakat::HawlTracker::Point.new(date: start + 101, wealth: nil, nisab: 8500)
    points[120] = Zakat::HawlTracker::Point.new(date: start + 121, wealth: 9000, nisab: nil)
    result = track(start, finish, points)
    assert_equal :insufficient, result.status
    assert_equal 3, result.missing
    assert_nil result.progress
    assert_nil result.completion_date
  end

  private
    def point(date, wealth = 8500)
      Zakat::HawlTracker::Point.new(date: date, wealth: wealth, nisab: 8500)
    end

    def points_for(start, finish)
      (start..finish).map { |date| point(date) }
    end

    def track(start, finish, points = points_for(start, finish))
      Zakat::HawlTracker.new(points: points, from: start, through: finish).call
    end
end
