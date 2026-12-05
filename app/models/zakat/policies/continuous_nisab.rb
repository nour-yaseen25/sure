class Zakat::Policies::ContinuousNisab
  ID = "continuous_nisab_preview_v1"

  def qualifies?(wealth, nisab)
    wealth >= nisab
  end

  def completion_date(start_date)
    Zakat::HijriCalendar.anniversary(start_date)
  end

  def review_new_funds?
    true
  end

  def restart_on_interruption?
    true
  end
end
