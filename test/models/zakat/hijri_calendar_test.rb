require "test_helper"

class Zakat::HijriCalendarTest < ActiveSupport::TestCase
  test "ICU civil new years and variable year lengths" do
    calendar = Zakat::HijriCalendar
    assert_equal Date.new(2023, 7, 19), calendar.to_date(1445, 1, 1)
    assert_equal Date.new(2024, 7, 8), calendar.to_date(1446, 1, 1)
    assert_equal Date.new(2025, 6, 27), calendar.to_date(1447, 1, 1)
    assert_equal 355, calendar.anniversary(Date.new(2023, 7, 19)) - Date.new(2023, 7, 19)
    assert_equal 354, calendar.anniversary(Date.new(2024, 7, 8)) - Date.new(2024, 7, 8)
  end

  test "every day round trips over a complete leap cycle" do
    calendar = Zakat::HijriCalendar
    (calendar.to_date(1440, 1, 1)...calendar.to_date(1470, 1, 1)).each do |date|
      h = calendar.from_date(date)
      assert_equal date, calendar.to_date(h.year, h.month, h.day)
    end
  end

  test "last day of leap year clamps to the next year's valid month end" do
    calendar = Zakat::HijriCalendar
    date = calendar.to_date(1445, 12, 30)
    assert_equal calendar.to_date(1446, 12, 29), calendar.anniversary(date)
    assert_raises(ArgumentError) { calendar.to_date(1446, 12, 30) }
  end
end
