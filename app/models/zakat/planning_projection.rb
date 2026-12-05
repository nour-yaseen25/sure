class Zakat::PlanningProjection
  attr_reader :assessment
  def initialize(assessment)
    @assessment = assessment
  end

  def status
    return :unavailable unless available?
    assessment.total < assessment.nisab ? :below : :ready
  end

  def unavailable_reasons
    return [] if available?

    reasons = []
    reasons << :invalid_assessment unless assessment.form.errors.empty?
    reasons << :gold unless assessment.nisab&.positive?
    assessment.issues.each { |issue| reasons << issue unless issue == :review }
    assessment.rows.select { |row| row.status == :review }.each do |row|
      reasons << row.reason if row.reason.in?(%i[ownership eligibility sync history fx])
    end
    if assessment.rows.none? { |row| row.status == :included }
      reasons << (assessment.rows.empty? ? :no_accounts : :no_eligible_cash) unless assessment.issues.include?(:no_accounts)
    end
    reasons.uniq
  end

  def target
    return if status == :unavailable
    status == :below ? BigDecimal("0") : Zakat::Policies::CashPreview.estimate(assessment.total).round([ Money::Currency.new(assessment.form.currency).default_precision, 4 ].min)
  end

  private
    def available?
      assessment.form.errors.empty? && assessment.nisab&.positive? &&
        assessment.issues.all? { |issue| issue == :hawl } && assessment.rows.any? { |row| row.status == :included }
    end
end
