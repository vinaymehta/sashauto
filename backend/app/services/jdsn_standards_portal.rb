# SOP Part F, "Deere standards on the drawing", steps 1 to 7, as the SOP's screenshots show JDSN (jdsn.deere.com):
#
#   1. JDSN home → "Engineering Standards" in the menu bar below the John Deere logo
#      (Home | Applications | Engineering Standards | Business Capabilities | …).
#   2. On jdsn.deere.com/engineering-standards the "What's New" tab is open; click the "Standards by Prefix" tab.
#   3. "Find Engineering Standards by Prefix": click its dropdown ("Select a unit").
#   4. Choose the prefix's entry, e.g. "JDM - John Deere Materials - Deere & Company" for JDM H30.
#   5. The list of that prefix's standards loads: Standard | Description | Published Date | Uploaded Date | Status.
#   6. The standard's row ("JDM H30"; a withdrawn one reads "JDM H3 Withdrawn", Status "Withdrawn"). The list scrolls in
#      its own box (the SOP finds the row with Ctrl+F), so the box is scrolled until the row shows. Status must be Active.
#   7. Its number opens the PDF: downloaded (SOP "02 JD Standards", internal only).
#
# Withdrawn, or not in the list: the SOP says stop and ask SASH, so nothing is downloaded and the status says why.
#
# The saved JDSN session only (tmp/browser_sessions/jdsn.json, the RFQ sync's, inherited from JdsnRfqPortal#session_key;
# never the order sync's), through the same USA VPN (RfqStandardsJob): this job NEVER types the password and
# NEVER asks Deere for an SMS code. When Deere shows its sign-in or code page, the run stops with NeedsSignIn: a person
# signs in to JDSN in their own browser and the saved session is refreshed from it.
#
# Read-only on JDSN: it clicks only Sign In (which the saved session completes), Engineering Standards, Standards by
# Prefix, the prefix dropdown and entry, and the standard's number; click_text refuses anything named in FORBIDDEN.
#
#   JdsnStandardsPortal.session do |portal|
#     portal.fetch("JDM H30")  # => { status: "active", description:, published_on:, path: } | { status: "withdrawn", … }
#   end
class JdsnStandardsPortal < JdsnRfqPortal
  class NeedsSignIn < StandardError; end

  DOWNLOAD_DIR = Rails.root.join("storage", "jdsn_rfq_standards").to_s
  PREFIX_LABEL = "Find Engineering Standards by Prefix".freeze
  STANDARDS_URL = "https://jdsn.deere.com/engineering-standards".freeze
  PREFIX_ENTRY = ->(prefix) { /\A#{Regexp.escape(prefix)}\s*[-–]\s/i } # "JDM - John Deere Materials - Deere & Company"
  ANY_PREFIX_ENTRY = /\AJD[A-Z]{1,3}\s*[-–]\s/
  # The prefix list's columns, in the SOP screenshot's order (used when the table has no header cells of its own).
  COLUMNS = %w[standard description published uploaded status].freeze
  ROWS = "//table//tr[td] | //*[@role='row'][*[@role='cell' or @role='gridcell']]".freeze
  CELLS = "./td | ./*[@role='cell' or @role='gridcell']".freeze
  SCROLLS = 40 # times the list box is scrolled looking for a row (each time by one box height)

  # Never asks for an SMS code (`otp` from JdsnRfqPortal.session is ignored): the saved session only.
  def initialize(**)
    super()
    @download_to = DOWNLOAD_DIR
  end

  # Step 1 from JDSN home with the saved session (its Sign In, which the session completes), step 2's tab.
  def start
    restored = @session_store.restore(@driver)
    puts restored ? "Restored saved session" : "No saved session"
    sign_in_to_jdsn
    step("Engineering Standards") { click_text("Engineering Standards") }
    step("Standards by Prefix") { click_text("Standards by Prefix") }
    @signed_in_at = Time.current
  end

  def fetch(code)
    prefix = RfqStandard.prefix_of(code)
    choose_prefix(prefix)
    row = find_row(code, prefix) or return { status: "not_found" }

    info = read_row(row)
    return info.merge(status: "withdrawn") if info.delete(:withdrawn)

    path = download_standard(row, code)
    info.merge(status: "active", path: path)
  end

  private

  # The saved session only (see the class comment): Deere's sign-in page during a long run stops it too.
  def sign_in_again
    login
  end

  # The saved session only (see the class comment).
  def login
    raise NeedsSignIn, "Deere asks for the password: the saved Deere session has expired. Sign in to JDSN in your own " \
                       "browser, then refresh the saved session. No password was typed."
  end

  def verify_otp
    raise NeedsSignIn, "Deere asks for an SMS code: the saved Deere session has expired. Sign in to JDSN in your own " \
                       "browser, then refresh the saved session. No code was requested."
  end

  # Steps 3–4: the dropdown under "Find Engineering Standards by Prefix" → the prefix's entry. A native select is chosen
  # directly; a dropdown is clicked open and its entry clicked.
  def choose_prefix(prefix)
    step("Find Engineering Standards by Prefix: #{prefix}") do
      control = Selenium::WebDriver::Wait.new(timeout: STEP_TIMEOUT, ignore: Selenium::WebDriver::Error::StaleElementReferenceError).until { prefix_control }
      if control.tag_name == "select"
        option = Selenium::WebDriver::Support::Select.new(control).options.find { |o| text_of(o).match?(PREFIX_ENTRY.(prefix)) }
        raise "the prefix list has no #{prefix} entry" unless option

        choose_option(control, option.attribute("value"))
      else
        return if text_of(control).match?(PREFIX_ENTRY.(prefix)) # already chosen (an earlier standard of this prefix)

        @driver.execute_script("arguments[0].scrollIntoView({block: 'center'});", control)
        control.click
        entry = Selenium::WebDriver::Wait.new(timeout: STEP_TIMEOUT, ignore: Selenium::WebDriver::Error::StaleElementReferenceError).until do
          deepest(@driver.find_elements(xpath: "//*[self::li or self::option or self::a or self::div or self::span or @role='option']")
                         .select { |e| e.displayed? && text_of(e).match?(PREFIX_ENTRY.(prefix)) })
        end
        raise "the prefix list has no #{prefix} entry" unless entry

        @driver.execute_script("arguments[0].scrollIntoView({block: 'nearest'});", entry)
        entry.click
      end
      settle
    end
  end

  # The dropdown under the label (SOP screenshot, step 3): a native select listing prefix entries, else the first
  # clickable control after the label, else the deepest element showing "Select a unit" or a chosen prefix entry.
  def prefix_control
    native = @driver.find_elements(css: "select").find do |s|
      s.displayed? && Selenium::WebDriver::Support::Select.new(s).options.any? { |o| text_of(o).match?(ANY_PREFIX_ENTRY) }
    end
    return native if native

    after_label = @driver.find_elements(xpath: "//*[normalize-space(text())=#{xpath_literal(PREFIX_LABEL)}]/following::*" \
                                               "[self::button or self::input or @role='combobox' or @role='button' or @aria-haspopup][1]")
                         .find(&:displayed?)
    return after_label if after_label

    deepest(@driver.find_elements(xpath: "//*[normalize-space(.)='Select a unit']").select(&:displayed?) +
            @driver.find_elements(xpath: "//*[starts-with(normalize-space(.), 'JD')]").select { |e| e.displayed? && text_of(e).match?(ANY_PREFIX_ENTRY) && text_of(e).length < 80 })
  end

  # Steps 5–6: once the prefix's list has loaded (its rows begin with the prefix), the standard's row: "JDM H30", or
  # "JDM H30 Withdrawn". The list box is scrolled until the row shows, or to its end.
  def find_row(code, prefix)
    Selenium::WebDriver::Wait.new(timeout: STEP_TIMEOUT, ignore: Selenium::WebDriver::Error::StaleElementReferenceError).until do
      prefix_rows(prefix).any?
    end
    SCROLLS.times do
      row = prefix_rows(prefix).find do |tr|
        # The code, then the end or a word after it ("JDM H30 Withdrawn", "JDS 102 Not for New Design"); never a longer
        # number ("JDM H30" is not "JDM H3", "JDS-G113.1" is not "JDS-G113").
        text_of(tr.find_elements(xpath: CELLS).first).upcase.match?(/\A#{Regexp.escape(code)}(\s|\z)/)
      end
      return row if row
      break unless scroll_list(prefix_rows(prefix).last)
    end
    nil
  rescue Selenium::WebDriver::Error::TimeoutError
    raise "JDSN step \"list of #{prefix} standards\" failed: the list did not load"
  end

  # The rows of the prefix list (not the What's New table, whose rows begin with a date).
  def prefix_rows(prefix)
    @driver.find_elements(xpath: ROWS).select do |tr|
      # "JDM H30" under JDM, "JDS-G113.1" under JDS-G (never a JDS-G row under JDS).
      text_of(tr.find_elements(xpath: CELLS).first).upcase.match?(/\A#{Regexp.escape(prefix)}[\s\d]/)
    end
  end

  # Scrolls the box the list sits in by one box height; false at its end (or when the list does not scroll).
  def scroll_list(row)
    return false unless row

    @driver.execute_script(<<~JS, row)
      let el = arguments[0].parentElement;
      while (el && !(el.scrollHeight > el.clientHeight + 2 && /(auto|scroll)/.test(getComputedStyle(el).overflowY))) el = el.parentElement;
      if (!el) return false;
      const before = el.scrollTop;
      el.scrollTop = before + el.clientHeight;
      return el.scrollTop > before;
    JS
  ensure
    sleep 1 # rows drawn on scroll appear
  end

  # The row's columns by the table's header cells (Standard, Description, Published Date, Uploaded Date, Status), else
  # in the SOP screenshot's order.
  def read_row(tr)
    table = tr.find_elements(xpath: "./ancestor::table[1] | ./ancestor::*[@role='grid' or @role='table'][1]").first
    headers = table ? table.find_elements(xpath: ".//th | .//*[@role='columnheader']").map { |th| text_of(th).downcase } : []
    headers = COLUMNS if headers.size < 3
    cells = tr.find_elements(xpath: CELLS).map { |td| text_of(td) }
    column = ->(name) { (i = headers.index { |h| h.start_with?(name) }) && cells[i] }
    status = column.("status").to_s
    { description: column.("description").presence&.first(500), published_on: date(column.("published")),
      withdrawn: status.match?(/withdrawn/i) || cells.first.to_s.match?(/withdrawn/i) }
  end

  # Step 7: the standard's number opens its PDF; Chrome downloads PDFs instead of showing them (WebdriverSetup). A tab it
  # opened is closed again.
  def download_standard(row, code)
    link = row.find_elements(xpath: CELLS).first&.find_elements(xpath: ".//a")&.first or raise "#{code}: no link on its number"
    windows = @driver.window_handles
    path = download_file(DOWNLOAD_DIR) do
      step("#{code} PDF") do
        @driver.execute_script("arguments[0].scrollIntoView({block: 'center'});", link)
        begin
          link.click
        rescue Selenium::WebDriver::Error::ElementClickInterceptedError
          @driver.execute_script("arguments[0].click();", link)
        end
      end
    end
    (@driver.window_handles - windows).each do |handle|
      @driver.switch_to.window(handle)
      @driver.close
    end
    @driver.switch_to.window(windows.first)
    back_to_standards_list
    rename_in(path, "#{code}#{File.extname(path).presence || '.pdf'}")
  end

  # The number's link may open the PDF in the same tab (jdsn.deere.com/files/<id>): back to Standards by Prefix, so the
  # next standard finds the prefix dropdown again.
  def back_to_standards_list
    return if @driver.current_url.include?("engineering-standards") && prefix_control

    @driver.navigate.to(STANDARDS_URL)
    settle
    step("Standards by Prefix") { click_text("Standards by Prefix") }
  end

  # Of elements whose text matches, the innermost one (a wrapper with the same text is skipped).
  def deepest(elements)
    elements.reject { |e| elements.any? { |o| o != e && o.find_elements(xpath: "./ancestor::*").include?(e) } }.last
  end

  def text_of(element)
    element&.attribute("textContent").to_s.squish
  end

  # JDSN writes dates as 27-Jun-2023.
  def date(text)
    Date.strptime(text.to_s.strip, "%d-%b-%Y")
  rescue Date::Error
    nil
  end
end
