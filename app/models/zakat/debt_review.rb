# Zakat reports only; underlying financial accounts remain unchanged.
class Zakat::DebtReview
  include ActiveModel::Model
  include ActiveModel::Attributes
  attribute :choice, :string, default: "review"
  attribute :responsibility, :decimal
  attribute :outstanding_principal, :decimal
  attribute :principal_due, :decimal
  attribute :payments_due, :string
  attribute :repayment_affected, :string
  attribute :surplus_assets, :string
  attribute :unpaid_confirmed, :boolean, default: false
  attribute :not_deducted_elsewhere, :boolean, default: false
  validates :choice, inclusion: { in: %w[review include exclude] }
  validates :responsibility, numericality: { greater_than: 0, less_than_or_equal_to: 100 }, allow_nil: true
  validates :outstanding_principal, :principal_due, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 10**14 }, allow_nil: true
  validates :payments_due, :repayment_affected, :surplus_assets, inclusion: { in: %w[yes no] }, allow_blank: true
  validate :strict_amounts
  def strict_amounts
    %w[responsibility outstanding_principal principal_due].each do |key|
      raw = @attributes[key].value_before_type_cast
      next if raw.blank?
      number = Zakat::AssessmentForm.decimal(raw)
      errors.add(key, :not_a_number) unless number&.finite?
    end
  end
  def confirmed?
    valid? && choice == "include" && responsibility.present? && outstanding_principal.present? &&
      principal_due.present? && principal_due <= outstanding_principal && payments_due == "yes" &&
      repayment_affected == "yes" && surplus_assets == "no" && unpaid_confirmed && not_deducted_elsewhere
  end
  def stored(context)
    attributes.transform_values { |v| v.is_a?(BigDecimal) ? v.to_s("F") : v }.merge("context" => context)
  end
end
