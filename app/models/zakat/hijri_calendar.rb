class Zakat::HijriCalendar
  ID = "islamic-civil"
  EPOCH = 1_948_440
  HijriDate = Data.define(:year, :month, :day)

  # Unicode/ICU islamic-civil: Friday epoch, 11 leap years per 30-year
  # cycle. Dates are civil midnights, not local crescent sightings.
  def self.leap?(year)
    ((11 * year + 14) % 30) < 11
  end

  def self.month_days(year, month)
    return leap?(year) ? 30 : 29 if month == 12
    month.odd? ? 30 : 29
  end

  def self.to_date(year, month, day)
    raise ArgumentError unless year.positive? && month.between?(1, 12) && day.between?(1, month_days(year, month))
    jd = EPOCH - 1 + day + (59 * (month - 1) + 1) / 2 + 354 * (year - 1) + (3 + 11 * year) / 30
    Date.jd(jd, Date::GREGORIAN)
  end

  def self.from_date(date)
    year = (30 * (date.jd - EPOCH) + 10_646) / 10_631
    month = (1..12).find { |m| date < to_date(year, m, month_days(year, m)) + 1 }
    HijriDate.new(year: year, month: month, day: (date - to_date(year, month, 1)).to_i + 1)
  end

  def self.anniversary(date)
    hijri = from_date(date)
    year = hijri.year + 1
    to_date(year, hijri.month, [ hijri.day, month_days(year, hijri.month) ].min)
  end

  def self.format(date)
    value = from_date(date)
    "%04d-%02d-%02d AH" % [ value.year, value.month, value.day ]
  end
end
