class ZakatReservationsController < ApplicationController
  skip_before_action :sync_family
  before_action :require_non_guest!
  rescue_from ActiveRecord::RecordInvalid, ActiveRecord::StaleObjectError, ActiveRecord::RecordNotUnique, with: :save_failed

  def create
    pocket = owned_pocket!
    pocket.with_lock do
      return paused if pocket.status == "paused"
      attrs = reservation_params
      # Keep the key even after removal so retries cannot resurrect a reservation.
      unless pocket.reservations.exists?(request_key: attrs[:request_key])
        pocket.reservations.create!(attrs.except(:lock_version).merge(amount: Zakat::AssessmentForm.decimal(attrs[:amount]), currency: pocket.currency))
      end
    end
    redirect_to zakat_pocket_path
  end

  def update
    mutate do |reservation|
      attrs = reservation_params.slice(:amount, :reserved_on, :note, :lock_version)
      raise ActionController::ParameterMissing, :lock_version unless attrs.key?(:lock_version)
      attrs[:amount] = Zakat::AssessmentForm.decimal(attrs[:amount]) if attrs.key?(:amount)
      reservation.update!(attrs)
    end
  end

  def destroy
    mutate do |reservation|
      version = params.require(:lock_version)
      reservation.update!(lock_version: version, removed_at: Time.current)
    end
  end

  private
    def owned_pocket!
      Zakat::Pocket.find_by!(user: Current.user)
    end

    def reservation_params
      params.require(:reservation).permit(:amount, :reserved_on, :note, :request_key, :lock_version).to_h.symbolize_keys
    end

    def mutate
      pocket = owned_pocket!
      pocket.with_lock do
        return paused if pocket.status == "paused"
        reservation = pocket.reservations.find(params[:id])
        yield reservation unless reservation.removed_at
      end
      redirect_to zakat_pocket_path
    end

    def paused
      redirect_to zakat_pocket_path, alert: t("zakat.pocket.paused_notice")
    end

    def save_failed(error)
      message = error.is_a?(ActiveRecord::RecordInvalid) ? error.record.errors.full_messages.to_sentence : t("zakat.pocket.save_failed")
      redirect_to zakat_pocket_path, alert: message
    end
end
