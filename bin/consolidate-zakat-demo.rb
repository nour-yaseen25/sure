# Run with Rails runner against the backed-up local development database.
require "active_support/core_ext/digest/uuid"

abort "Expected local development" unless Rails.env.development? &&
  ActiveRecord::Base.connection_db_config.database == "sure_development"

class AssetDemoSource < ApplicationRecord
  self.abstract_class = true
end

AssetDemoSource.establish_connection(ActiveRecord::Base.connection_db_config.configuration_hash.merge(database: "sure_asset_zakat_demo_20261205"))

class ConsolidateZakatDemo
  ACCOUNT_TYPES = { "Investment" => "investments", "Property" => "properties", "Vehicle" => "vehicles", "Depository" => "depositories" }.freeze
  ENTRY_TYPES = { "Trade" => "trades", "Transaction" => "transactions", "Valuation" => "valuations" }.freeze

  def initialize(destination, source, namespace, user_id, destination_user)
    @db, @source, @namespace, @user_id, @user = destination, source, namespace, user_id, destination_user
    @inserted = Hash.new(0)
    @columns = {}
  end

  def run(key, expected_family, expected_counts, preferences)
    family = @source.select_value("SELECT families.name FROM families JOIN users ON users.family_id=families.id WHERE users.id=#{@source.quote(@user_id)}")
    raise "Unexpected demo family" unless family == expected_family

    accounts = rows("accounts", "owner_id=#{@source.quote(@user_id)}")
    raise "Unexpected demo accounts" unless accounts.map { |row| row.fetch("accountable_type") }.tally == expected_counts

    accounts.each { |account| copy_account(account) }
    answers = rows("users", "id=#{@source.quote(@user_id)}").sole.fetch("preferences").fetch(key)
    dates = preferences[key] ||= {}
    answers.each do |date, answer|
      mapped = key == "investment_zakat" ? investment_answers(answer) : asset_answers(answer)
      dates[date] = merge_answers(dates.fetch(date, {}), mapped)
    end
    puts "#{key} inserted #{@inserted.inspect}"
  end

  private
    def rows(table, predicate)
      @source.select_values("SELECT to_jsonb(source_row)::text FROM #{table} source_row WHERE #{predicate} ORDER BY id").map { |json| JSON.parse(json) }
    end

    def mapped_id(table, id)
      return if id.nil?

      Digest::UUID.uuid_v5(Digest::UUID::DNS_NAMESPACE, "sure.local/zakat-demo/#{@namespace}/#{table}/#{id}")
    end

    def insert(table, row, attributes = {})
      id = mapped_id(table, row.fetch("id"))
      data = row.merge(attributes, "id" => id)
      columns = @columns[table] ||= @db.columns(table).reject(&:virtual?).map { |column| @db.quote_column_name(column.name) }.join(", ")
      sql = "INSERT INTO #{table} (#{columns}) SELECT #{columns} FROM jsonb_populate_record(NULL::#{table}, #{@db.quote(data.to_json)}::jsonb) ON CONFLICT (id) DO NOTHING RETURNING id"
      @inserted[table] += @db.select_values(sql).size
      id
    end

    def copy_account(account)
      source_id = account.fetch("id")
      id = mapped_id("accounts", source_id)
      type = ACCOUNT_TYPES.fetch(account.fetch("accountable_type"))
      reject_references(account, %w[import_id plaid_account_id simplefin_account_id])
      raise "Provider-linked account" unless account.fetch("account_providers_count").zero?
      accountable = rows(type, "id=#{@source.quote(account.fetch('accountable_id'))}").sole
      accountable_id = insert(type, accountable)
      if @db.select_value("SELECT 1 FROM accounts WHERE family_id=#{@db.quote(@user.family_id)} AND name=#{@db.quote(account.fetch('name'))} AND id<>#{@db.quote(id)}")
        raise "Existing account has the same name: #{account.fetch('name')}"
      end
      insert("accounts", account, "family_id" => @user.family_id, "owner_id" => @user.id, "accountable_id" => accountable_id)

      predicate = "account_id=#{@source.quote(source_id)}"
      rows("entries", predicate).each { |entry| copy_entry(entry, id) }
      rows("balances", predicate).each { |row| insert("balances", row, "account_id" => id) }
      rows("holdings", predicate).each do |row|
        reject_references(row, %w[account_provider_id provider_security_id external_id])
        insert("holdings", row, "account_id" => id, "security_id" => security_id(row.fetch("security_id")))
      end
    end

    def copy_entry(entry, account_id)
      reject_references(entry, %w[import_id parent_entry_id plaid_id reconciled_by_statement_id])
      table = ENTRY_TYPES.fetch(entry.fetch("entryable_type"))
      detail = rows(table, "id=#{@source.quote(entry.fetch('entryable_id'))}").sole
      reject_references(detail, %w[category_id merchant_id])
      detail["security_id"] = security_id(detail.fetch("security_id")) if table == "trades"
      insert("entries", entry, "account_id" => account_id, "entryable_id" => insert(table, detail))
    end

    def reject_references(row, columns)
      linked = columns.select { |column| row[column].present? }
      raise "Unexpected references #{linked.join(', ')}" if linked.any?
    end

    def security_id(id)
      # The investment demo is in the destination database. Reuse the exact
      # security identity and its price history rather than cloning it.
      raise "Security outside the investment source" unless @source.equal?(@db) && id && Security.exists?(id)

      id
    end

    def position_key(key)
      account, security = key.split(":", 2)
      [ mapped_id("accounts", account), security && security_id(security) ].compact.join(":")
    end

    def investment_answers(answer)
      answer.transform_keys(&:to_s).transform_values(&:deep_dup).tap do |mapped|
        mapped["ownership"] = mapped.fetch("ownership", {}).transform_keys { |id| mapped_id("accounts", id) }
        %w[purposes reported_evidence].each do |field|
          mapped[field] = mapped[field].transform_keys { |id| position_key(id) } if mapped.key?(field)
        end
        mapped["equities"] = mapped["equities"].map { |id| position_key(id) } if mapped.key?("equities")
        if mapped.key?("ownership_exceptions")
          mapped["ownership_exceptions"] = mapped["ownership_exceptions"].map { |id| mapped_id("accounts", id) }
        end
      end
    end

    def asset_answers(answer)
      answer.to_h do |id, fields|
        mapped = fields.dup
        %w[rent_entry_id sale_entry_id].each { |field| mapped[field] = mapped_id("entries", mapped[field]) if mapped[field].present? }
        [ mapped_id("accounts", id), mapped ]
      end
    end

    def merge_answers(current, incoming, field = nil)
      current.merge(incoming) do |key, existing, value|
        if existing.is_a?(Hash) && value.is_a?(Hash)
          merge_answers(existing, value, key)
        elsif %w[equities ownership_exceptions].include?(key)
          existing | value
        elsif existing == value || key == "estimate"
          existing
        else
          raise "Conflicting saved assessment field #{[ field, key ].compact.join('.')}"
        end
      end
    end
end

db = ActiveRecord::Base.connection
user = User.find_by_email_with_legacy_fallback("user@example.com")
investment_user = User.find_by_email_with_legacy_fallback("zakat-preview@example.test")
abort "Unexpected demo identities" unless user&.family&.name == "Demo Family" && investment_user

user.with_lock do
  preferences = user.preferences.deep_dup
  ConsolidateZakatDemo.new(db, db, "sure_development", investment_user.id, user)
    .run("investment_zakat", "Investment Zakat sample portfolio", { "Investment" => 9 }, preferences)
  ConsolidateZakatDemo.new(db, AssetDemoSource.connection, "sure_asset_zakat_demo_20261205", "6cf3e6b6-9548-42a7-9545-ef784949e9a3", user)
    .run("asset_zakat", "Asset Zakat Demo", { "Property" => 4, "Vehicle" => 3, "Depository" => 1 }, preferences)
  date = "2025-03-06"
  # Extend the synthetic March 4 appraisals to the shared demo date. Receipts
  # remain linked on their original assessment date.
  synthetic_assets = preferences.fetch("asset_zakat").fetch("2025-03-04").transform_values do |answer|
    answer.except("rent_entry_id", "sale_entry_id")
  end
  raise "Conflicting shared-date asset answers" if preferences["asset_zakat"].fetch(date, synthetic_assets) != synthetic_assets
  preferences["asset_zakat"][date] = synthetic_assets

  cash_id = Digest::UUID.uuid_v5(Digest::UUID::DNS_NAMESPACE, "sure.local/zakat-demo/cash-v1")
  cash = user.family.accounts.find_by(id: cash_id)
  unless cash
    raise "Conflicting cash demo name" if user.family.accounts.exists?(name: "Synthetic Zakat cash")
    cash = user.family.accounts.create!(id: cash_id, owner: user, name: "Synthetic Zakat cash",
      accountable: Depository.new(subtype: "checking"), currency: "USD", balance: 50_000, cash_balance: 50_000)
    cash.balances.create!(date: Date.iso8601(date) - 360, currency: "USD", balance: 50_000,
      start_cash_balance: 50_000, flows_factor: 1)
  end
  unless preferences.key?("cash_zakat_v1")
    eligibility = user.accessible_accounts.historical.where(accountable_type: "Depository").pluck(:id).index_with("exclude")
    preferences["cash_zakat_v1"] = { "assessment_date" => date, "currency" => "USD", "history_confirmed" => true,
      "ownership" => { cash.id => "100" }, "eligibility" => eligibility.merge(cash.id => "include") }
  end
  preferences["zakat_synthetic_market_demo"] ||= { "date" => date, "cash_account_id" => cash.id }
  user.update!(preferences: preferences) if preferences != user.preferences
  raise ActiveRecord::Rollback if ENV["ZAKAT_DEMO_DRY_RUN"] == "1"
end
