# JDSN's RFQ dump writes the Part Number(s) cell with the numbers stuck together, so each RFQ kept one long "part
# number". Read them again from the saved dump row, cut apart (Rfqs::DumpImport.part_numbers).
class SplitGluedRfqPartNumbers < ActiveRecord::Migration[8.1]
  class Rfq < ActiveRecord::Base
    self.table_name = "rfqs"
  end

  HEADERS = %w[partnumbers partnumber parts partno].freeze

  def up
    Rfq.find_each do |rfq|
      cell = rfq.row_data.to_h.find { |header, _| HEADERS.include?(header.to_s.downcase.gsub(/[^a-z0-9]/, "")) }&.last
      next if cell.nil?

      numbers = Rfqs::DumpImport.part_numbers(cell)
      rfq.update_columns(part_numbers: numbers) if numbers != rfq.part_numbers
    end
  end

  def down; end
end
