module ZakatDebtsHelper
  def debt_money(amount, currency = @form.currency)
    amount.nil? ? "—" : Money.new(amount, currency).format
  end
  def debt_icon(account)
    return "credit-card" if account.accountable_type == "CreditCard"
    subtype = account.accountable.respond_to?(:subtype) ? account.accountable.subtype : nil
    { "mortgage" => "house", "auto" => "car", "student" => "graduation-cap" }.fetch(subtype, "landmark")
  end
end
