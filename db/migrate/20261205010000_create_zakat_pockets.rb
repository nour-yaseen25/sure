class CreateZakatPockets < ActiveRecord::Migration[8.1]
  def change
    create_table :zakat_pockets, id: :uuid do |t|
      t.references :user, null: false, foreign_key: true, type: :uuid, index: { unique: true }
      t.string :currency, null: false
      t.string :frequency, null: false, default: "monthly"
      t.date :target_date, null: false
      t.string :date_source, null: false, default: "personal"
      t.string :status, null: false, default: "active"
      t.decimal :last_target, precision: 19, scale: 4
      t.decimal :previous_target, precision: 19, scale: 4
      t.integer :lock_version, null: false, default: 0
      t.timestamps
    end
    add_check_constraint :zakat_pockets, "frequency IN ('weekly','monthly') AND status IN ('active','paused') AND date_source IN ('personal','hawl')", name: "zakat_pocket_choices"
    create_table :zakat_reservations, id: :uuid do |t|
      t.references :pocket, null: false, type: :uuid, foreign_key: { to_table: :zakat_pockets }
      t.decimal :amount, precision: 19, scale: 4, null: false
      t.string :currency, null: false
      t.date :reserved_on, null: false
      t.string :note, limit: 500
      t.uuid :request_key, null: false
      t.datetime :removed_at
      t.integer :lock_version, null: false, default: 0
      t.timestamps
    end
    add_index :zakat_reservations, [ :pocket_id, :request_key ], unique: true
    add_check_constraint :zakat_reservations, "amount > 0", name: "zakat_reservation_positive"
  end
end
