class Zakat::PlanningProjection
  attr_reader :assessment
  def initialize(assessment)
    @assessment = assessment
  end

  def status
    return :unavailable unless assessment.form.errors.empty? && assessment.nisab&.positive? &&
      assessment.issues.all? { |issue| issue == :hawl } && assessment.rows.any? { |row| row.status == :included }
    assessment.total < assessment.nisab ? :below : :ready
  end

  def target
    return if status == :unavailable
    status == :below ? BigDecimal("0") : Zakat::Policies::CashPreview.estimate(assessment.total).round([ Money::Currency.new(assessment.form.currency).default_precision, 4 ].min)
  end
end
