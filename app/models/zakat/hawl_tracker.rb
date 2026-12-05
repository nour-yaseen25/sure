class Zakat::HawlTracker
  Point = Data.define(:date, :wealth, :nisab)
  Result = Struct.new(:status, :start_date, :completion_date, :elapsed_days, :remaining_days,
    :progress, :interruptions, :missing, :reason, :window_start, :window_end, keyword_init: true) do
    def completed?
      status == :completed
    end
  end

  attr_reader :events

  def initialize(points:, from:, through:, policy: Zakat::Policies::ContinuousNisab.new)
    @events = []
    @points, @from, @through, @policy = points.index_by(&:date), from, through, policy
  end

  def call
    result = Result.new(status: :not_started, interruptions: [], missing: 0, window_start: @from, window_end: @through)
    return result unless @from && @through && @from <= @through
    start = nil
    last_qualifies = false
    (@from..@through).each do |date|
      point = @points[date]
      unless point && point.wealth && point.nisab&.positive?
        result.missing += 1
        next
      end
      last_qualifies = @policy.qualifies?(point.wealth, point.nisab)
      if last_qualifies
        @events << { date: date, kind: result.interruptions.any? ? :restart : :observed_start } unless start
        start ||= date
      elsif start && @policy.restart_on_interruption?
        @events << { date: date, kind: :interrupted }
        result.interruptions << date
        start = nil
      end
    end
    if result.missing.positive?
      result.status = :insufficient
      result.reason = :daily_evidence
      return result
    end
    unless last_qualifies
      result.status = result.interruptions.any? ? :interrupted : :below_nisab
      return result
    end
    result.start_date = start
    result.completion_date = @policy.completion_date(start)
    result.elapsed_days = (@through - start).to_i
    result.remaining_days = [ (result.completion_date - @through).to_i, 0 ].max
    result.progress = [ result.elapsed_days * 100 / (result.completion_date - start).to_i, 100 ].min
    result.status = @through >= result.completion_date ? :completed : :in_progress
    result
  end
end
