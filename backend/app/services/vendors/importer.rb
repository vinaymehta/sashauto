module Vendors
  # Imports a vendor workbook (like "DTP Details.xlsx"): one row per part and vendor with the columns
  # Part Number (or "Customer Part"), SASH Part, Vendor Part, Description, MOQ, Per Pc Weight in Kg, Vendor Name,
  # Vendor Price.
  # The file is also the source of the product fields: each row sets its Product's SASH Part, Vendor Part,
  # Description, MOQ and Per Pc Weight (blank cells leave the product's value unchanged).
  # Headers are matched by name (case and spaces ignored). Vendors are matched by name and parts by
  # Part Number: existing vendor/part pairs are updated, new ones added. A Part Number not yet in Products is
  # added to Products (source "manual", created by the importing user). Rows without a Part Number or vendor,
  # or with an invalid Part Number, are skipped and reported. Everything is saved in one transaction.
  class Importer
    class InvalidFile < StandardError; end

    # Field => accepted header names (lowercase); the first is the name used in messages.
    COLUMNS = {
      part_number: [ "part number", "customer part" ], sash_part: [ "sash part" ], vendor_part: [ "vendor part" ],
      description: [ "description" ], moq: [ "moq" ], weight_kg: [ "per pc weight in kg" ],
      vendor_name: [ "vendor name" ], price: [ "vendor price" ]
    }.freeze
    REQUIRED = %i[part_number vendor_name].freeze
    # A Vendor Name that only says there is no vendor.
    NO_VENDOR = /\A(?:[-–—.]+|n\/?a|nil|none|na)\z/i
    # A Vendor Name saying the part is discontinued (no more POs).
    DISCONTINUED = /\Adiscontinu/i
    CURRENCY_SYMBOLS = { "$" => "USD", "USD" => "USD", "€" => "EUR", "EUR" => "EUR", "₹" => "INR", "RS" => "INR",
                         "RS." => "INR", "INR" => "INR", "¥" => "CNY", "CNY" => "CNY", "RMB" => "CNY",
                         "£" => "GBP", "GBP" => "GBP" }.freeze

    Result = Data.define(:vendors_created, :products_created, :added, :updated, :skipped, :issues) do
      def to_h = { vendors_created: vendors_created, products_created: products_created, added: added, updated: updated,
                   skipped: skipped, issues: issues }
    end

    # What importing one row did: the product and vendor part it wrote (nil when skipped), whether they were new,
    # and the problems found ({ kind:, field:, reason:, message: }); a row with a "skipped" problem wrote nothing.
    # `reason`: what is wrong with the value (shown when a row is fixed on the Import issues tab); `message`: the reason,
    # what the import did about it and what to do (the issue's text).
    RowResult = Data.define(:product, :vendor_product, :product_created, :vendor_created, :added, :problems) do
      def skipped? = problems.any? { |p| p[:kind] == "skipped" }
    end

    # `filename`: the uploaded file's original name, shown on its import issues.
    def self.call(path:, user: nil, filename: nil)
      new(path, user, filename).call
    end

    # Imports one row ({ part_number:, vendor_name:, sash_part:, ... } with the cell values), as the workbook import
    # does. Used for every workbook row, and for an admin fixing a row from the Import issues tab.
    def self.import_row(row, user: nil, vendors: nil)
      new(nil, user).import_row(row, vendors || Vendor.all.index_by { |v| v.name.downcase })
    end

    def initialize(path, user = nil, filename = nil)
      @path = path
      @user = user
      @filename = filename.to_s.first(255).presence || File.basename(path.to_s)
    end

    def call
      sheet = Roo::Excelx.new(@path, extension: :xlsx, file_warning: :ignore).sheet(0)
      raise InvalidFile, "The workbook is empty." unless sheet.first_row

      index = header_index(sheet.row(sheet.first_row))
      counts = Hash.new(0)
      skipped = []
      issues = 0

      VendorProduct.transaction do
        # Importing the same file again replaces its open issues: those still present are recorded anew below.
        ImportIssue.open.where(filename: @filename)
                   .update_all(status: "resolved", resolution: "reimported", resolved_by_id: @user&.id, resolved_at: Time.current,
                               updated_at: Time.current)
        vendors = Vendor.all.index_by { |v| v.name.downcase }
        ((sheet.first_row + 1)..sheet.last_row).each do |number|
          cells = sheet.row(number)
          next if cells.compact.all? { |c| c.to_s.strip.empty? }

          row = COLUMNS.keys.to_h { |key| [ key, index[key] && cells[index[key]] ] }
          result = import_row(row, vendors)
          counts[:products_created] += 1 if result.product_created
          counts[:vendors_created] += 1 if result.vendor_created
          counts[result.added ? :added : :updated] += 1 unless result.skipped?
          result.problems.each { |problem| skipped << { row: number, message: problem[:message] } if problem[:kind] == "skipped" }
          # The part imported again: its open issues from other files are out of date (this row's values replaced theirs).
          self.class.replace_issues(result.product, user: @user, keep: { filename: @filename, excel_row: number }) unless result.skipped?
          # One issue per row, with all its problems (a skipped row is a skipped issue; the vendor first, as it matters most).
          if result.problems.any?
            problems = self.class.ordered(result.problems)
            ImportIssue.create!(filename: @filename, excel_row: number, kind: result.skipped? ? "skipped" : problems.first[:kind],
                                field: problems.first[:field], message: self.class.issue_message(problems),
                                row_data: row_data(row), product: result.product, vendor_product: result.vendor_product, imported_by: @user)
            issues += 1
          end
        end
      end
      OverseasCurrency.apply! # overseas vendors are not on INR (their prices may be written without a currency)
      Result.new(vendors_created: counts[:vendors_created], products_created: counts[:products_created],
                 added: counts[:added], updated: counts[:updated], skipped: skipped.first(200), issues: issues)
    rescue Zip::Error, ArgumentError, Roo::Error => e
      raise InvalidFile, "The file could not be read as an .xlsx workbook (#{e.class.name.demodulize})."
    end

    # A row's problems, the vendor first (it matters most).
    def self.ordered(problems)
      problems.sort_by { |problem| problem[:field] == "vendor_name" ? 0 : 1 }
    end

    # The text of a row's issue: one line per problem.
    def self.issue_message(problems)
      ordered(problems).map { |problem| problem[:message] }.join("\n")
    end

    def import_row(row, vendors)
      name = row[:vendor_name].to_s.squish
      part = OrderRows::Normalizer.part_number(row[:part_number].to_s)
      return skip(:part_number, "Part Number is missing.", "type it in Fix & add, or Dismiss if the row is not a part.") if part.blank?
      return skip(:vendor_name, "Vendor Name is missing.", "type the vendor in Fix & add (\"-\" when the part has none).") if name.empty?
      # No vendor (a dash, a discontinued part, …): the part is added without one, with a warning. Otherwise one vendor,
      # or several (the part is then made by each of them, at its own price): VendorCell.
      no_vendor = not_a_vendor(name, row[:description])
      entries = no_vendor ? [] : VendorCell.new(vendors.values).parse(name)
      if !no_vendor && entries.empty?
        return skip(:vendor_name, "Vendor Name \"#{name.first(60)}\" could not be read as one or more vendors.",
                    "type the vendor's name in Fix & add (several vendors split by , or /).")
      end

      problems = unreadable_values(row)
      # The price is each vendor's in the cell, or there is no vendor to price.
      problems.reject! { |p| p[:field] == "price" } if no_vendor || entries.all?(&:price)
      # "Discontinue Part": no more vendor POs for the part; it is marked Discontinued.
      discontinued = name.match?(DISCONTINUED)
      if discontinued
        problems << problem(:vendor_name, "Vendor Name \"#{name.first(60)}\" marks the part as discontinued.",
                            "It was marked Discontinued; no vendor POs will be raised for it.",
                            "Dismiss if that is right. If the part is still bought, type its vendor in Fix & add " \
                            "and order it again on its Product page.")
      elsif no_vendor
        problems << problem(:vendor_name, no_vendor[:reason], "The part was added without a vendor.", no_vendor[:todo])
      end
      pack = PackParser.pack_size(description: row[:description], moq: row[:moq], price: row[:price])
      moq = PackParser.moq(row[:moq], pack)
      # A SASH Part that is (or carries) a Deere part number is never saved (SashPartNumber): the rest of the row is, and
      # the part and vendor row keep the SASH part they had.
      sash_part = row[:sash_part].to_s.strip.presence
      deere_number = SashPartNumber.bare(sash_part).present? && SashPartNumber.problem(sash_part, part)
      if deere_number
        problems << problem(:sash_part, "SASH Part \"#{sash_part.first(60)}\": #{deere_number}.", "It was left out.",
                            "type SASH's own number for the part in Fix & add.")
        sash_part = nil
      end
      product = Product.find_by(part_number: part)
      product_created = product.nil?
      product ||= Product.create!(part_number: part, source: "manual", created_by: @user)
      product.update!({ sash_part: sash_part, vendor_part: row[:vendor_part].to_s.strip.presence,
                        description: row[:description].to_s.strip.presence, pack_size: pack,
                        moq: moq&.pcs, moq_sets: moq&.sets, moq_text: moq && file_text(row[:moq]),
                        weight_kg: number_or_nil(row[:weight_kg]), discontinued: (true if discontinued) }.compact)
      vendor_created = false
      added = false
      items = entries.map do |entry|
        vendor = entry.vendor || vendors[entry.name.downcase]
        unless vendor
          vendor = vendors[entry.name.downcase] = Vendor.create!(name: entry.name)
          vendor_created = true
        end
        # An amount without a currency is in the vendor's own currency (e.g. a Chinese vendor's "271.09" is USD).
        text = entry.price || row[:price]
        price = PackParser.price(text, pack, currencies: CURRENCY_SYMBOLS, default: vendor.currency.presence || "INR")
        item = VendorProduct.find_or_initialize_by(vendor: vendor, product: product)
        item.price_source = "import"
        item.price_changed_by = @user
        added ||= item.new_record?
        # A part made by several vendors keeps the cell as its note (who does what).
        note = entries.size > 1 ? [ price.note, "One of #{entries.size} vendors: #{name}" ].compact.join(" · ").first(500) : price.note
        # The set price wins, as when it is edited (PackQuantities): the piece price is derived from it, so importing the
        # same file again leaves the price as it is ("₹30.37 per Pcs(₹303.66 per Set)": 303.66 / 10 = 30.366).
        item.sash_part = row[:sash_part] unless deere_number
        item.update!(vendor_part: row[:vendor_part], description: row[:description], pack_size: pack,
                     moq: moq&.pcs, moq_sets: moq&.sets, moq_text: moq && file_text(row[:moq]), weight_kg: number_or_nil(row[:weight_kg]),
                     price_amount: price.set ? (price.set / pack).round(4) : price.pc, set_price_amount: price.set,
                     price_currency: price.currency, price_note: note,
                     price_text: price.set && file_text(text))
        item
      end
      RowResult.new(product: product, vendor_product: items.first, product_created: product_created,
                    vendor_created: vendor_created, added: added, problems: problems)
    rescue ActiveRecord::RecordInvalid => e
      field = e.record.is_a?(Product) && e.record.errors.include?(:part_number) ? :part_number : nil
      skip(field, "#{e.record.errors.full_messages.to_sentence}.", "correct the row in Fix & add.")
    end

    private

    def header_index(headers)
      normalized = headers.map { |h| h.to_s.squish.downcase }
      # A column named twice would be read from the wrong one (e.g. "Vendor Name" over the Vendor Part column).
      COLUMNS.each_value do |names|
        at = normalized.each_index.select { |i| names.include?(normalized[i]) }
        next if at.size < 2

        letters = at.map { |i| column_letter(i) }.join(" and ")
        raise InvalidFile, "Column \"#{headers[at.first].to_s.squish}\" appears twice (columns #{letters}). Rename the wrong one " \
                           "(e.g. to \"Vendor Part\" if it holds the vendor's part numbers) and import again."
      end
      index = COLUMNS.transform_values { |names| names.filter_map { |name| normalized.index(name) }.first }
      missing = REQUIRED.reject { |key| index[key] }
      raise InvalidFile, "Missing column(s): #{missing.map { |k| COLUMNS[k].first.titleize }.join(', ')}." if missing.any?
      index
    end

    # 0 => "A", 25 => "Z", 26 => "AA".
    def column_letter(index)
      letters = +""
      index += 1
      while index.positive?
        index, rest = (index - 1).divmod(26)
        letters.prepend((65 + rest).chr)
      end
      letters
    end

    # Why a Vendor Name is not a vendor and what to do ({ reason:, todo: }; the part is added without one, with a
    # warning on the Import issues tab), or nil: a dash or "N/A" (no vendor), a cancelled part or no quote yet (it may
    # need cancelling), a charge (e.g. air freight) or a discontinued part. Several vendors in one cell are read by VendorCell.
    def not_a_vendor(name, description = nil)
      text = name.first(60)
      charge = description.to_s.squish.match?(/\bfreight\b|\bcharges?\z/i)
      if NO_VENDOR.match?(name) && charge
        { reason: "No vendor given: the part is a charge (\"#{description.to_s.squish.first(60)}\"), not a bought part.",
          todo: "nothing, Dismiss it." }
      elsif NO_VENDOR.match?(name)
        { reason: "No vendor given (Vendor Name is \"#{name}\").",
          todo: "type the vendor in Fix & add, or Dismiss if the part really has none." }
      elsif name.match?(/\bno quote\b|\bcancel/i)
        { reason: "Vendor Name \"#{text}\" says the part may need cancelling (not a vendor).",
          todo: "if the part is cancelled, mark it Discontinued on its Product page (no vendor POs) and Dismiss; " \
                "if it is still bought, type its vendor in Fix & add." }
      elsif name.match?(/\bfreight\b|\bcharges?\z/i)
        { reason: "Vendor Name \"#{text}\" is a charge, not a vendor.", todo: "nothing, Dismiss it." }
      elsif name.match?(/\Adiscontinu/i)
        { reason: "Vendor Name \"#{text}\" is not a vendor name.", todo: "type the vendor in Fix & add, or Dismiss." }
      end
    end

    def skip(field, reason, todo)
      RowResult.new(product: nil, vendor_product: nil, product_created: false, vendor_created: false, added: false,
                    problems: [ problem(field, reason, "The row was not imported.", todo, kind: "skipped") ])
    end

    # One problem of a row: `reason` (what is wrong), `outcome` (what the import did about it) and `todo` (what to do).
    def problem(field, reason, outcome, todo, kind: "unreadable")
      { kind: kind, field: field&.to_s, reason: reason, message: "#{reason} #{outcome} What to do: #{todo}" }
    end

    # Closes the open issues of `product` except `keep` (conditions of the issue or row that imported the part again,
    # e.g. { filename:, excel_row: } or { id: }): that row replaced their values, so they are out of date (resolution
    # "replaced"). The same part in two files is then one issue, the latest.
    def self.replace_issues(product, user:, keep:)
      return unless product

      scope = ImportIssue.open.where(kind: %w[skipped unreadable])
      scope.where(product_id: product.id)
           .or(scope.where(product_id: nil).where("regexp_replace(upper(import_issues.row_data->>'part_number'), '\\s', '', 'g') = ?", product.part_number))
           .where.not(keep)
           .update_all(status: "resolved", resolution: "replaced", resolved_by_id: user&.id, resolved_at: Time.current, updated_at: Time.current)
    end

    # Values present in the row that the import cannot use (they are left blank): MOQ and weight must be numbers,
    # the price must start with a number (otherwise the text is kept as the price note).
    def unreadable_values(row)
      problems = []
      { moq: "MOQ", weight_kg: "Per Pc Weight in Kg" }.each do |field, label|
        value = row[field]
        next if value.nil? || value.to_s.strip.empty? || (field == :moq ? PackParser.moq(value, 1) : number_or_nil(value))
        problems << problem(field, "#{label} \"#{value.to_s.strip.first(80)}\" is not a valid #{field == :moq ? 'quantity' : 'number'}.",
                            "The field was left blank.", "type a number in Fix & add, or Dismiss if the file has none yet.")
      end
      price = row[:price]
      if price.present? && PackParser.price(price, 1, currencies: CURRENCY_SYMBOLS).set.nil?
        text = price.to_s.gsub(/[[:space:]]+/, " ").strip.first(80)
        currency = text[/\A([A-Z]{3}|£)\s*\d/, 1]
        reason = if currency
          "Vendor Price \"#{text}\" is in #{currency == '£' ? 'GBP' : currency}, which is not supported " \
            "(supported: #{VendorProduct::CURRENCIES.join(', ')})."
        else
          "Vendor Price \"#{text}\" has no amount."
        end
        vendor = row[:vendor_name].to_s.squish.first(60).presence
        problems << problem(:price, reason, "It was saved as a note, without a price.",
                            "type #{vendor ? "#{vendor}'s" : "the vendor's"} price in Fix & add, or Dismiss if there is no price yet.")
      end
      problems
    end

    # The row as stored on an issue: every field as text, as it appeared in the cell.
    def row_data(row)
      row.transform_values { |v| v.nil? ? nil : (v.is_a?(Float) && v == v.floor ? v.to_i.to_s : v.to_s.strip) }
    end

    # A cell as written in the file, for display: "200 of 10 pcs", "₹12 per pc (₹60 per Set)", 200.0 → "200".
    def file_text(value)
      text = value.is_a?(Numeric) ? value.to_d.to_s("F").delete_suffix(".0") : PackParser.text(value)
      text.first(200).presence
    end

    def number_or_nil(value)
      return value.to_d if value.is_a?(Numeric)
      text = value.to_s.strip.delete(",")
      text.match?(/\A\d+(\.\d+)?\z/) ? text.to_d : nil
    end
  end
end
