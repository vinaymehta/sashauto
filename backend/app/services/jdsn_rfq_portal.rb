# The RFQ part of JDSN, screen by screen as the SOP describes it, in the same sign-in as the order sync (SecurePortal:
# saved session, password and SMS OTP when Deere asks).
#
# Sign-in: the order sync's own (SecurePortal#ensure_logged_in on its order page, with the saved session), then straight
# to the JDSN Collaboration application (COLLAB_URL, where SOP steps 1-4 lead), so Deere sees the sign-in it already
# knows. Only when that page does not open the Collaboration menu: the SOP's route from jdsn.deere.com (Sign In there,
# then steps 1-4), which Deere may answer with a new SMS OTP.
#
# Quote Search (jdsn-tcs.deere.com/HomeController) keeps its own session cookies (JSESSIONID, XSRF-TOKEN): they are
# never restored from the saved session (BrowserSessionStore::SKIP_COOKIE_DOMAINS) and are cleared before the first
# visit (#clear_tcs_session), so it starts a fresh one. When HomeController answers with an error page (403), the run
# stops with Forbidden, naming the status and what the page says; its HTML is kept in DUMP_DIR (tcs_<status>_<time>.html).
#
# Part A, the RFQ dump of each SASH entity (#download_dumps):
#   1-2. jdsn.deere.com home → Cost dropdown → "JDSN Collaboration - Quote"   (skipped when COLLAB_URL opens)
#   4.   "Launch Application" (opens in a new tab)                            (skipped when COLLAB_URL opens)
#   5.   Main Menu → "Quote Search / Work Queue"
#   6.   "By RFQ" tab → Supplier = the entity (every other field left as it is: Quote Status Open)
#   7-8. Search → Table Options → Excel Download
#
# Part B, one RFQ (#fetch_rfq): the RFQ found by its number (By RFQ → RFQ Number → Search) and opened → "Download to
# Excel" (the Quote Line Items file) → each Quote # opens its pop-up: its fields are read and every file under Attached
# Files is downloaded (the Deere drawings). A quote line with no attached file has no drawing.
#
# JDSN is read-only for this code (SOP section 1): it clicks only the controls above, found by their visible text, and
# refuses to click anything named in FORBIDDEN (Submit, Save, Paste from Excel, Choose File, No-Quote) wherever it is.
# It types only in the sign-in form and in the RFQ Number search field. The one write the SOP allows is the "no drawing"
# comment (Part B step 6): #fetch_rfq posts it only on the quote lines it is given (each confirmed by an RFQ user,
# RfqLine#comment_status "queued"), and only when the line still has no attached file and no such comment yet; the Save
# it clicks is the pop-up's own (#post_no_drawing_comment), never the Bulk Quote page's.
#
#   JdsnRfqPortal.session do |portal|
#     portal.download_dumps(%w[india inc])                 # => { "india" => path, "inc" => path }; #errors
#     portal.fetch_rfq("india", "721454", comment_on: [])  # => { line_items_path:, lines: [...] }
#   end
class JdsnRfqPortal < SecurePortal
  # Quote Search (HomeController) answered with an error page (403 …).
  class Forbidden < StandardError; end
  # Deere asked for an SMS code in a run nobody is watching (the keep-alive, the standards download, the daily run): it
  # never asks for one by itself. A sync started by a person (`otp: true`) asks instead (#verify_otp).
  class NeedsOtp < StandardError; end
  # The Bulk Quote page opened with no quote line for this supplier (#wait_for_quote_grid).
  class EmptyGrid < StandardError; end

  # The RFQ sync's own SMS code request, apart from the John Deere order sync's (SecurePortal::OTP_KEY): it is asked
  # for only in the RFQs page's own window, never in the Deere sync popup, and nobody else is messaged about it.
  OTP_KEY = "jdsn_rfq".freeze

  HOME_URL = "https://jdsn.deere.com/".freeze
  # The JDSN Collaboration application that "Launch Application" opens (SOP Part A step 5's page).
  COLLAB_URL = "https://jdsn-collab.deere.com/sc/servlet/com.deere.u90242.sc.view.servlet.SupplierCollaborationServlet".freeze
  # Where the dumps and RFQ files land: outside public/ (Deere data), kept.
  DUMP_DIR = Rails.root.join("storage", "jdsn_rfq_dumps").to_s
  DETAILS_DIR = Rails.root.join("storage", "jdsn_rfq_files").to_s
  # Controls that write to JDSN. Never clicked (SOP: "Never click Submit, Save on the Bulk Quote page, Paste from Excel,
  # How to "No-Quote" a Part, or Choose File").
  FORBIDDEN = /\A\s*(submit|save|save comment|paste from excel|choose file|browse|upload|.*no-quote.*|no quote)\s*\z/i
  # What a clickable control is, for click_text: links, buttons, inputs, tabs and menu items.
  CLICKABLE = "self::a or self::button or self::input or self::li or self::span or self::label or self::div or self::td".freeze
  STEP_TIMEOUT = 30
  # Deere's main sign-in (Okta), which Quote Search goes through once that sign-in has ended: its username and password
  # fields and their Next / Verify button (the order sync's sign-in, SecurePortal#login, uses the same page).
  SSO_HOST = "sso.johndeere.com".freeze
  SSO_USERNAME_CSS = 'input[name="identifier"]'.freeze
  SSO_PASSWORD_CSS = 'input[type="password"]'.freeze
  SSO_SUBMIT_CSS = 'input.button.button-primary, input[type="submit"]'.freeze
  # The Bulk Quote page builds its quote grid slowly for big RFQs (through the VPN): 30 s was not always enough.
  GRID_TIMEOUT = 90
  # A Quote # link of the Bulk Quote grid (it opens that quote line's pop-up).
  QUOTE_LINK_XPATH = "//a[contains(@onclick, 'openQuoteNumberScreen')]".freeze
  # Quote Search / Work Queue's site, with its own session cookies.
  TCS_DOMAIN = "jdsn-tcs.deere.com".freeze
  # The comment the SOP has typed on a quote line without a drawing (Part B step 6), exactly.
  NO_DRAWING_COMMENT = "No drawing available, please share drawing for quotation purposes".freeze

  # Signs in, opens Quote Search, yields the portal and always closes the browser. `otp`: a person started the run and
  # can type Deere's SMS code (the RFQs page's OTP box), see #verify_otp.
  def self.session(otp: false)
    portal = new(otp: otp)
    portal.start
    yield portal
  ensure
    portal&.quit
  end

  # How often a long run refreshes Deere's main sign-in in its own browser (#refresh_sign_in_if_due): the keep-alive cron
  # (every 20 minutes) skips while a run holds the Deere lock, and an idle main sign-in ends after a while.
  SIGN_IN_REFRESH = 15.minutes

  def initialize(otp: false)
    super()
    @otp = otp
    @download_to = DUMP_DIR
  end

  # The order sync's sign-in (its page and saved session: an SMS OTP only when it would need one too), then Quote Search.
  def start
    ensure_logged_in
    open_quote_search
    @signed_in_at = Time.current
  end

  # Called by a long run between two of its steps (an RFQ, a standard, a part's price): every SIGN_IN_REFRESH, the
  # sign-in is refreshed (#refresh_sign_in), as the keep-alive cron would do if the run did not hold the lock.
  def refresh_sign_in_if_due
    return if @signed_in_at && @signed_in_at > SIGN_IN_REFRESH.ago

    refresh_sign_in
  end

  # In a new tab of this same browser (the run's own tab, on Quote Search, is left as it is): the page behind Deere's
  # sign-in (JdsnKeepAliveJob::CHECK_URL), Deere's sign-in passed again if it shows (#sign_in_again), the refreshed
  # cookies saved; then the tab is closed and the run goes on where it was. Deere asking for an SMS code stops the run
  # (NeedsOtp) unless a person started it (#verify_otp); any other failure is only logged, and tried again later.
  def refresh_sign_in
    main = @driver.window_handle
    @driver.switch_to.new_window(:tab)
    begin
      open_page(JdsnKeepAliveJob::CHECK_URL)
      sign_in_again if sso_page?
      @session_store.capture_storage(@driver)
      @session_store.save(@driver)
      JdsnKeepAliveJob.checked!("during a long JDSN run")
      puts "[jdsn_rfq] sign-in refreshed during the run"
    ensure
      @driver.close
      @driver.switch_to.window(main)
    end
  rescue NeedsOtp, OtpHandoff::TimedOut, OtpRejected
    raise
  rescue StandardError => e
    puts "[jdsn_rfq] sign-in refresh failed (#{e.class}: #{e.message.lines.first&.strip}): tried again later"
  ensure
    @signed_in_at = Time.current
  end

  def quit
    @driver.quit
  end

  # Keeps the refreshed Deere cookies in the saved session (JdsnKeepAliveJob, after #start).
  def save_session
    @session_store.capture_storage(@driver)
    @session_store.save(@driver)
  end

  # Part A for each entity: { entity => saved file }; an entity whose download failed is left out (#errors says why).
  def download_dumps(entities = Rfq::ENTITY_KEYS)
    entities.each_with_object({}) do |entity, files|
      files[entity] = download_dump(entity)
    rescue StandardError => e
      @errors[entity] = "Download failed: #{e.message.lines.first&.strip}"
      puts "[jdsn_rfq] #{entity}: download failed (#{e.class}: #{e.message.lines.first&.strip})"
    end
  end

  # The quote due dates (SOP Part C tracker, "Due Date: quote due date from JDSN"), which the By RFQ dump does not have:
  # By Part tab → Supplier = the entity (Quote Status Open, as it opens) → Search → Table Options → Excel Download, the
  # same read-only steps as the dump. { entity => saved file }; an entity whose download failed is left out (logged).
  def download_due_dates(entities = Rfq::ENTITY_KEYS)
    entities.each_with_object({}) do |entity, files|
      files[entity] = download_due_date_file(entity)
    rescue StandardError => e
      puts "[jdsn_rfq] #{entity}: due dates download failed (#{e.class}: #{e.message.lines.first&.strip})"
    end
  end

  # Part B for one RFQ. `comment_on`: quote numbers to post the no-drawing comment on. Returns
  #   { line_items_path:, line_items_error:, lines: [{ quote_number:, fields: { label => value }, attachments: [{ name:, path: } | { name:, error: }],
  #                                                    comment: "posted" | "already" | "has_drawing" | nil, comment_error: }] }
  def fetch_rfq(entity, rfq_number, comment_on: [])
    dir = File.join(DETAILS_DIR, "#{entity}-#{rfq_number}-#{Time.now.strftime('%Y%m%d%H%M%S')}")
    FileUtils.mkdir_p(dir)
    search_rfq(entity, rfq_number)
    step("open RFQ #{rfq_number}") { click_text(rfq_number, links_only: true) }
    # The Bulk Quote page builds its quote grid after it loads; Download to Excel clicked before that gives no file.
    step("Bulk Quote grid") { wait_for_quote_grid }

    result = { lines: [] }
    begin
      path = download_file(dir) { step("Download to Excel") { click_text("Download to Excel") } }
      result[:line_items_path] = rename_in(path, "RFQ #{rfq_number} Quote Line Items#{File.extname(path).presence || '.xlsx'}")
    rescue StandardError => e
      result[:line_items_error] = e.message.lines.first&.strip
      back_to_bulk_quote
    end

    quote_numbers = step("Quote # list") { quote_links }
    raise "RFQ #{rfq_number}: no Quote # on the Bulk Quote page" if quote_numbers.empty?

    quote_numbers.each do |quote|
      result[:lines] << read_line(quote, dir, comment: comment_on.include?(quote))
    end
    result
  end

  # Deere asks for an SMS code: the saved JDSN sign-in has expired. In a run a person started (Sync from JDSN, Read
  # again from JDSN): "Remember this device" ticked, the SMS sent, and the run waits for the code in the RFQs page's own
  # OTP window (OtpHandoff under OTP_KEY; no email, Slack or bell to anyone). Once Deere
  # takes it, the sign-in is saved (tmp/browser_sessions/jdsn.json) and the keep-alive's "expired" mark is cleared, so
  # the next runs need no code until Deere asks again. Any other run stops instead (NeedsOtp): no SMS is ever sent with
  # nobody there to type it.
  def verify_otp(*)
    raise NeedsOtp, "Deere asks for an SMS code: the saved JDSN sign-in has expired. No code was requested. " \
                    "On RFQs, click Sync from JDSN and type the code Deere sends." unless @otp
    raise "Deere's sign-in shows a page the app does not know (#{@driver.title}): no code was requested." unless otp_form?

    handoff = OtpHandoff.new(OTP_KEY, label: "John Deere (JDSN)")
    deadline = Time.now + OtpHandoff::WAIT_TIMEOUT
    tick_remember_device
    unless visible_element(OTP_INPUT_CSS) # the page with "Receive a code via SMS" first
      visible_element(OTP_SEND_CODE_CSS)&.click
      sleep 4
    end
    puts "[jdsn_rfq] Deere sent an SMS code: waiting for it on the RFQs page"
    code = handoff.wait_for_code(deadline: deadline)
    raise OtpHandoff::TimedOut, "No SMS code was entered within #{OtpHandoff::WAIT_TIMEOUT / 60} minutes." unless code

    enter_otp(code)
    handoff.finish
    settle
    raise OtpRejected, "Deere rejected the SMS code. Click Sync from JDSN again to get a new code." if otp_form?

    @session_store.capture_storage(@driver)
    @session_store.save(@driver) # the renewed sign-in, with Deere's "remember this device" cookie
    JdsnKeepAliveJob.renewed!
    puts "[jdsn_rfq] SMS code accepted: JDSN sign-in saved"
  end

  private

  # The JDSN session file (tmp/browser_sessions/jdsn.json), kept apart from the order sync's (SecurePortal#session_key).
  def session_key
    "jdsn"
  end

  def download_dir
    @download_to
  end

  # A persistent Chrome profile for the JDSN browsers (this one, the standards download, the keep-alive and
  # bin/jdsn_otp_session) when AppConfig.jdsn_chrome_profile_dir is set, alongside the saved-session file (SecurePortal).
  # One Chrome at a time can open it: every JDSN run holds the PortalSync lock.
  def chrome_profile_dir
    AppConfig.jdsn_chrome_profile_dir
  end

  # jdsn.deere.com shows its public home page (Sign In, no Cost menu) until it is signed in, even with a valid Deere
  # sign-in: Sign In there, which the saved session usually completes at once; a password or SMS OTP page that shows is
  # handled as for the order sync (SecurePortal#login / #verify_otp).
  def sign_in_to_jdsn
    open_page(HOME_URL)
    return unless jdsn_signed_out?

    puts "[jdsn_rfq] JDSN shows Sign In: signing in"
    step("Sign In") { click_text("Sign In") }
    sleep 5
    if login_form?
      login # types the password, then goes back to JDSN's home: Sign In again to reach the SMS OTP page, if Deere asks
      if jdsn_signed_out?
        step("Sign In after the password") { click_text("Sign In") }
        sleep 5
      end
    end
    verify_otp if otp_form?
    open_page(HOME_URL) unless @driver.current_url.start_with?(HOME_URL)
    raise "JDSN still shows Sign In after signing in (on #{@driver.current_url})" if jdsn_signed_out?

    @session_store.capture_storage(@driver)
    @session_store.save(@driver) # keep the JDSN sign-in for the next run
  end

  def jdsn_signed_out?
    @driver.find_elements(xpath: "//*[(self::a or self::button) and normalize-space(.)='Sign In']").any?(&:displayed?)
  end

  # Part A steps 1 to 5, then the By RFQ tab.
  # The JDSN Collaboration menu straight away (COLLAB_URL); when it does not open, the SOP's route from jdsn.deere.com.
  # Then Quote Search / Work Queue (with its own session cleared first) and the By RFQ tab.
  def open_quote_search
    step("JDSN Collaboration") { open_page(COLLAB_URL) }
    unless collab_menu?
      puts "[jdsn_rfq] JDSN Collaboration did not open directly (on #{@driver.current_url}): the SOP's route from jdsn.deere.com"
      sign_in_to_jdsn
      step("Cost dropdown") { click_text("Cost") }
      step("JDSN Collaboration - Quote") { click_text("JDSN Collaboration - Quote") }
      step("Launch Application") { click_text("Launch Application", new_window: true) }
    end
    # Keeps JDSN Collaboration's own sign-in (jdsn-collab.deere.com's AWSELBAuthSessionCookie, about 7 days) in the saved
    # session: without it every run needs Deere's main sign-in (Okta), which expires within hours and then asks for the
    # password and an SMS code. The order sync restores and saves the same file, so it keeps the cookie too.
    @session_store.save(@driver)
    clear_tcs_session
    open_tcs_home
    sign_in_on_sso_page
    step("By RFQ tab") { click_text("By RFQ") }
  end

  # When Deere's main sign-in has ended, Quote Search opens on Deere's sign-in page (sso.johndeere.com) instead: signs in
  # there with the password only, so Deere goes on to Quote Search (the "remember this device" cookie from the last SMS
  # check usually spares a code). It types only in the username and password fields and clicks only their Next / Verify
  # button; any other page there (an SMS code, a choice of how to verify) goes to #verify_otp: in a run a person started
  # it asks for the code, else it stops the run with NeedsOtp. Saves the session once signed in.
  def sign_in_on_sso_page
    settle
    return unless sso_page?

    puts "[jdsn_rfq] Quote Search shows Deere's sign-in: signing in with the password"
    3.times do
      if (field = visible_element(SSO_USERNAME_CSS))
        field.clear
        field.send_keys(AppConfig.portal_username)
        box = visible_element('input[name="rememberMe"]') || @driver.find_elements(css: 'input[name="rememberMe"]').first
        @driver.execute_script("arguments[0].click();", box) if box && !box.selected?
      elsif (field = visible_element(SSO_PASSWORD_CSS))
        field.send_keys(AppConfig.portal_password)
      else
        verify_otp # not a username or password page: the SMS code (a person's run), else the run stops
        break unless sso_page?

        next
      end
      (visible_element(SSO_SUBMIT_CSS) or raise "no Next / Verify button on Deere's sign-in page (#{@driver.title})").click
      sleep 6
      settle
      break unless sso_page?
    end
    raise "Deere's sign-in page still shows after the password (#{@driver.title})" if sso_page?

    puts "[jdsn_rfq] signed in: #{@driver.title}"
    @session_store.capture_storage(@driver)
    @session_store.save(@driver)
  end

  # Deere's sign-in page shown again during a run (#refresh_sign_in): the password (and the SMS code, in a person's run).
  def sign_in_again
    sign_in_on_sso_page
  end

  def sso_page?
    URI.parse(@driver.current_url).host.to_s == SSO_HOST
  rescue URI::InvalidURIError
    false
  end

  def visible_element(css)
    @driver.find_elements(css: css).find(&:displayed?)
  end

  # SOP step 5: "Quote Search / Work Queue" (Main Menu, or the Collab Navigation on a Quote Search page), which opens
  # jdsn-tcs.deere.com/HomeController in the same tab. An error page there raises Forbidden.
  def open_tcs_home
    step("Quote Search / Work Queue") do
      before = page_time_origin
      click_text("Quote Search / Work Queue", new_window: true)
      raise_if_forbidden(before)
    end
  end

  # Deletes the browser's jdsn-tcs.deere.com cookies (Quote Search's JSESSIONID, XSRF-TOKEN …), so the next visit to
  # Quote Search starts its own session. The Deere sign-in cookies (.deere.com, Okta) are kept.
  def clear_tcs_session
    @driver.execute_cdp("Network.enable")
    cookies = @driver.execute_cdp("Network.getAllCookies")["cookies"].select { |c| c["domain"].to_s.end_with?(TCS_DOMAIN) }
    cookies.each { |c| @driver.execute_cdp("Network.deleteCookies", name: c["name"], domain: c["domain"], path: c["path"]) }
    puts "[jdsn_rfq] cleared #{cookies.size} #{TCS_DOMAIN} cookie(s)" if cookies.any?
  end

  # After the Quote Search click: waits for the new page (its performance.timeOrigin differs from `before`), then reads
  # its HTTP status. A status of 400 or more, or a title such as "403 Forbidden" / "Access Denied", keeps the page's
  # HTML in DUMP_DIR and raises Forbidden with the status, the title and the start of the page's text (an Akamai
  # "Access Denied … Reference #" or AWS load balancer page is Deere's gate, reported as it is).
  def raise_if_forbidden(before)
    begin
      Selenium::WebDriver::Wait.new(timeout: 15, ignore: Selenium::WebDriver::Error::JavascriptError).until { page_time_origin != before }
      settle
    rescue Selenium::WebDriver::Error::TimeoutError
      nil # no new page: the screen as it is
    end
    status = @driver.execute_script("const n = performance.getEntriesByType('navigation')[0]; return n ? n.responseStatus : null;").to_i
    title = @driver.title.to_s.squish
    return unless status >= 400 || title.match?(/denied|forbidden/i)

    FileUtils.mkdir_p(DUMP_DIR)
    file = File.join(DUMP_DIR, "tcs_#{status}_#{ist_now.strftime('%Y%m%d%H%M%S')}.html")
    File.write(file, @driver.page_source)
    text = @driver.execute_script("return document.body ? document.body.innerText : '';").to_s.squish[0, 300]
    puts "[jdsn_rfq] Quote Search answered #{status} on #{@driver.current_url}; page kept in #{file}"
    raise Forbidden, "HomeController #{status}: #{title} | #{text}"
  end

  def page_time_origin
    @driver.execute_script("return performance.timeOrigin;")
  end

  # The Collaboration application's Main Menu (its Quote Search / Work Queue link) is on the page.
  def collab_menu?
    Selenium::WebDriver::Wait.new(timeout: 15).until do
      @driver.find_elements(xpath: "//*[normalize-space(.)='Quote Search / Work Queue']").any?(&:displayed?)
    end
  rescue Selenium::WebDriver::Error::TimeoutError
    false
  end

  # Part A steps 6 to 8 for one entity. Returns the saved file.
  # A Download to Excel that gave no file can leave the tab on JDSN's download address (ExcelDownloadController) instead
  # of the Bulk Quote page: goes back to it, so the quote lines can still be read.
  def back_to_bulk_quote
    return unless @driver.current_url.include?("ExcelDownloadController")

    @driver.navigate.back
    settle
    step("Bulk Quote grid") { wait_for_quote_grid }
  end

  def download_dump(entity)
    choose_supplier(entity)
    step("RFQ Number left empty") { fill_rfq_number("") }
    step("Search") { click_text("Search") }
    step("Table Options") { click_text("Table Options") }
    path = download_file(DUMP_DIR) { step("Excel Download") { click_text("Excel Download") } }
    # The SOP's name (Part A step 9): "JDSN RFQ Dump - SASH India - YYYY-MM-DD.xlsx". A second download the same day
    # replaces that day's file here; every download the app imports is kept with its RFQ dump anyway.
    label = entity == "india" ? "SASH India" : "SASH Inc"
    target = File.join(DUMP_DIR, "JDSN RFQ Dump - #{label} - #{ist_now.strftime('%Y-%m-%d')}#{File.extname(path).presence || '.xlsx'}")
    FileUtils.rm_f(target) unless target == path
    File.rename(path, target)
    path = target
    puts "[jdsn_rfq] #{entity}: downloaded #{path} (#{File.size(path)} bytes)"
    path
  end

  def download_due_date_file(entity)
    choose_supplier(entity, tab: "By Part")
    step("Search") { click_text("Search") }
    step("Table Options") { click_text("Table Options") }
    path = download_file(DUMP_DIR) { step("Excel Download") { click_text("Excel Download") } }
    label = entity == "india" ? "SASH India" : "SASH Inc"
    target = File.join(DUMP_DIR, "JDSN Quote Due Dates - #{label} - #{ist_now.strftime('%Y-%m-%d')}#{File.extname(path).presence || '.xlsx'}")
    FileUtils.rm_f(target) unless target == path
    File.rename(path, target)
    puts "[jdsn_rfq] #{entity}: due dates downloaded #{target} (#{File.size(target)} bytes)"
    target
  end

  # Back to Quote Search (the Collab Navigation link), By RFQ, the entity, this RFQ Number, Search. Quote Search's
  # session is kept here (it works from #open_quote_search); only when Quote Search refuses the visit is it cleared,
  # and Quote Search opened once more from the Collaboration Main Menu.
  def search_rfq(entity, rfq_number)
    begin
      open_tcs_home
    rescue Forbidden => e
      puts "[jdsn_rfq] #{e.message.lines.first&.strip}: clearing the #{TCS_DOMAIN} session and trying once more"
      clear_tcs_session
      step("JDSN Collaboration") { open_page(COLLAB_URL) }
      open_tcs_home
    rescue Selenium::WebDriver::Error::TimeoutError => e
      # No "Quote Search / Work Queue" link on the page (it did not load: a network blip): from the Main Menu once more.
      puts "[jdsn_rfq] #{e.message.lines.first&.strip}: opening Quote Search once more from the Collaboration Main Menu"
      step("JDSN Collaboration") { open_page(COLLAB_URL) }
      open_tcs_home
    end
    choose_supplier(entity)
    step("RFQ Number #{rfq_number}") { fill_rfq_number(rfq_number) }
    step("Search") { click_text("Search") }
  end

  def choose_supplier(entity, tab: "By RFQ")
    code = Rfq::ENTITIES.fetch(entity)[:code]
    step("#{tab} tab") { click_text(tab) }
    step("Supplier #{code}") do
      select_el = supplier_select(code)
      option = Selenium::WebDriver::Support::Select.new(select_el).options.find { |o| option_label(o).include?(code) }
      unless Selenium::WebDriver::Support::Select.new(select_el).first_selected_option == option
        choose_option(select_el, option.attribute("value")) # the page may reload the form for the supplier
        settle
      end
    end
  end

  # The RFQ Number field of the By RFQ form (a search field: typing in it changes nothing in JDSN).
  def fill_rfq_number(value)
    input = @driver.find_elements(xpath: "//*[normalize-space(text())='RFQ Number']/following::input[not(@type) or @type='text'][1]").find(&:displayed?)
    raise "no RFQ Number field on the page" unless input

    input.clear
    input.send_keys(value) if value.present?
  end

  # The Quote # links of the Bulk Quote page's grid: the links that open a quote line's pop-up (openQuoteNumberScreen).
  # The grid draws each one twice (a fixed and a scrolling copy), so the numbers are made unique. It draws only the rows
  # in view (RFQ 718718: 9 of its 37 quote lines), so the grid is scrolled down to the end and every number seen is kept;
  # the Quote Line Items file is the check (Rfqs::DetailsImport keeps a line it lists but this did not find).
  def quote_links
    found = visible_quote_numbers
    raise "no Quote # links on the Bulk Quote page" if found.empty?

    scroll_grid do
      found |= visible_quote_numbers
      false
    end
    scroll_grid_to_top
    found
  end

  def visible_quote_numbers
    @driver.find_elements(xpath: QUOTE_LINK_XPATH).map { |a| a.attribute("textContent").to_s.squish }.select { |t| t.match?(/\A\d{4,}\z/) }.uniq
  rescue Selenium::WebDriver::Error::StaleElementReferenceError
    []
  end

  # The box the quote grid scrolls in: the nearest parent of a Quote # link whose content is taller than it.
  GRID_HOLDER_JS = <<~JS.freeze
    var link = document.evaluate(arguments[0], document, null, XPathResult.FIRST_ORDERED_NODE_TYPE, null).singleNodeValue;
    for (var el = link && link.parentElement; el; el = el.parentElement) {
      var style = getComputedStyle(el);
      if (el.scrollHeight > el.clientHeight + 4 && /(auto|scroll)/.test(style.overflowY)) return el;
    }
    return null;
  JS

  # Scrolls the grid down a screen at a time from the top, yielding after each step until the block returns true or
  # the end is reached. Returns the block's last answer. Without a scrolling grid (every row drawn) it yields once.
  def scroll_grid
    holder = @driver.execute_script(GRID_HOLDER_JS, QUOTE_LINK_XPATH)
    return yield unless holder

    @driver.execute_script("arguments[0].scrollTop = 0;", holder)
    sleep 0.5
    200.times do
      return true if yield

      before = @driver.execute_script("return arguments[0].scrollTop;", holder)
      @driver.execute_script("arguments[0].scrollTop = arguments[0].scrollTop + Math.max(arguments[0].clientHeight * 0.8, 40);", holder)
      sleep 0.7 # the grid draws the rows now in view
      return yield if @driver.execute_script("return arguments[0].scrollTop;", holder) == before
    end
    false
  end

  def scroll_grid_to_top
    holder = @driver.execute_script(GRID_HOLDER_JS, QUOTE_LINK_XPATH)
    @driver.execute_script("arguments[0].scrollTop = 0;", holder) if holder
  end

  # Brings a Quote # into the grid's view (the grid only draws the rows in view), so it can be clicked.
  def reveal_quote(quote)
    shown = -> { @driver.find_elements(xpath: QUOTE_LINK_XPATH).any? { |a| a.attribute("textContent").to_s.squish == quote && a.displayed? } }
    return if shown.call

    scroll_grid { shown.call }
  rescue Selenium::WebDriver::Error::StaleElementReferenceError
    nil
  end

  # Part B steps 3 to 7 for one quote line: open its pop-up, read it, download its attached files, post the comment
  # when asked, close it.
  def read_line(quote, dir, comment:)
    line = { quote_number: quote, attachments: [] }
    box = open_popup(quote)
    line[:fields] = read_fields(box)
    names = attachment_names(box)
    names.each do |name|
      path = download_file(dir) { click_attachment(name) }
      line[:attachments] << { name: name, path: path }
    rescue StandardError => e
      line[:attachments] << { name: name, error: e.message.lines.first&.strip }
    end
    if comment
      begin
        line[:comment] = post_no_drawing_comment(quote, names)
      rescue StandardError => e
        line[:comment_error] = e.message.lines.first&.strip
      end
    end
    close_popup
    line
  ensure
    @driver.switch_to.default_content
  end

  # Clicks a Quote # and returns its pop-up. A pop-up that does not load (Chrome's "A network change was detected" page
  # after a network blip, or JDSN slow to answer) is closed and the Quote # clicked once more. Nothing has been read or
  # written in that pop-up yet, so trying again changes nothing.
  def open_popup(quote)
    attempts = 0
    begin
      attempts += 1
      @driver.switch_to.default_content
      reveal_quote(quote)
      step("Quote # #{quote}") { click_text(quote, links_only: true) }
      step("pop-up of #{quote}") { popup }
    rescue Selenium::WebDriver::Error::TimeoutError
      raise if attempts > 1

      puts "[jdsn_rfq] quote #{quote}: the pop-up did not load, opening it once more"
      @driver.switch_to.default_content
      begin
        close_popup
      rescue StandardError
        @driver.action.send_keys(:escape).perform
      end
      sleep 3
      retry
    end
  end

  # The quote line pop-up: the deepest visible box whose visible text has its Quote Line Item, Attached Files and
  # Comments sections, in the page or in an iframe (the driver is left in that frame).
  def popup
    found = nil
    Selenium::WebDriver::Wait.new(timeout: STEP_TIMEOUT, ignore: Selenium::WebDriver::Error::StaleElementReferenceError).until do
      @driver.switch_to.default_content
      found = popup_in_page
      found ||= @driver.find_elements(css: "iframe").select(&:displayed?).lazy.filter_map do |frame|
        @driver.switch_to.frame(frame)
        popup_in_page.tap { |el| @driver.switch_to.default_content unless el }
      end.first
    end
    found
  end

  # Text that is in the page but hidden (other quote lines' pop-ups) does not count: only what innerText shows.
  def popup_in_page
    xpath = "//*[(self::div or self::form or self::section or self::table) and contains(normalize-space(.), 'Quote Line Item') " \
            "and contains(normalize-space(.), 'Attached Files') and contains(normalize-space(.), 'Comments')]"
    @driver.find_elements(xpath: xpath).select do |el|
      el.displayed? && (text = el.attribute("innerText").to_s).include?("Quote Line Item") && text.include?("Attached Files") && text.include?("Comments")
    end.last
  end

  # Label → value of every two-cell row of the pop-up (Part Number, Rev, Description; Estimated Annual Usage; Assigned
  # Buyer; Order (release) Quantity …): the first value of a label wins.
  def read_fields(box)
    box.find_elements(xpath: ".//tr[count(td) >= 2]").each_with_object({}) do |tr, fields|
      cells = tr.find_elements(xpath: "./td")
      label = cells[0].attribute("innerText").to_s.squish.delete_suffix(":")
      next if label.empty? || label.length > 80 || fields.key?(label)

      fields[label] = cells[1].attribute("innerText").to_s.strip.gsub(/[ \t]+/, " ")
    end
  end

  # The file names listed under Attached Files (links; never the Choose File button next to them).
  def attachment_names(box)
    section = attachment_section(box) or return []
    section.find_elements(xpath: ".//a").filter_map do |a|
      name = a.attribute("textContent").to_s.squish
      name if name.present? && !name.match?(FORBIDDEN) && !name.casecmp?("Choose File") && a.displayed?
    end.uniq
  end

  def attachment_section(box)
    box.find_elements(xpath: ".//*[(self::fieldset or self::div or self::section or self::table or self::td) and " \
                             ".//*[normalize-space(text())='Attached Files'] and not(contains(normalize-space(.), 'Add Comments'))]").last
  end

  def click_attachment(name)
    link = attachment_section(popup)&.find_elements(xpath: ".//a")&.find { |a| a.attribute("textContent").to_s.squish == name }
    raise "attached file #{name} is no longer listed" unless link

    link.click
  end

  # Part B step 6, the one write: on a quote line with no attached file, types the SOP's comment in Add Comments and
  # clicks the pop-up's Save, then opens the line again to see the comment there. Skipped when the line has a file now
  # ("has_drawing") or already has this comment ("already").
  def post_no_drawing_comment(quote, attachments)
    return "has_drawing" if attachments.any?

    box = popup
    return "already" if box.attribute("innerText").to_s.include?(NO_DRAWING_COMMENT)

    area = box.find_elements(css: "textarea").find(&:displayed?) or raise "no Add Comments box in the pop-up"
    save = box.find_elements(xpath: ".//*[(self::input or self::button or self::a) and (normalize-space(.)='Save' or normalize-space(@value)='Save')]")
              .select(&:displayed?).last or raise "no Save button in the pop-up"
    area.clear
    area.send_keys(NO_DRAWING_COMMENT)
    puts "[jdsn_rfq] quote #{quote}: posting the no-drawing comment"
    save.click
    @driver.switch_to.default_content
    settle
    close_popup if popup_open?
    step("check the comment on #{quote}") { click_text(quote, links_only: true) }
    raise "the comment is not on quote #{quote} after Save" unless popup.attribute("innerText").to_s.include?(NO_DRAWING_COMMENT)

    "posted"
  end

  def popup_open?
    @driver.switch_to.default_content
    !popup_in_page.nil?
  end

  # The pop-up's close control (⊗ / × / an element titled Close), else Escape.
  def close_popup
    @driver.switch_to.default_content
    close = @driver.find_elements(xpath: "//*[(@title or @aria-label) and (contains(translate(@title,'CLOSE','close'),'close') or " \
                                         "contains(translate(@aria-label,'CLOSE','close'),'close'))] | //*[self::a or self::button or self::span][normalize-space(.)='×' or normalize-space(.)='⊗']")
                   .select(&:displayed?).reject { |e| writes?(e) }.last
    close ? close.click : @driver.action.send_keys(:escape).perform
    Selenium::WebDriver::Wait.new(timeout: 10).until { !popup_open? }
  rescue Selenium::WebDriver::Error::TimeoutError
    raise "the quote line pop-up did not close"
  end

  # A control whose text, title or value says it writes to JDSN ("Save & Close", "Submit" …): never clicked to close.
  def writes?(element)
    label = %w[title aria-label value].map { |a| element.attribute(a) }.push(element.text).compact.join(" ")
    label.match?(/save|submit|delete|remove|upload|no.?quote|paste/i)
  end

  # Runs the block (a click that downloads) and waits for the file in `dir`; returns its path. Only a file that was not
  # in `dir` before the click counts (not one merely changed in the last second): a part's second attached file, clicked
  # right after the first, is never taken for the first (Chrome writes a repeated name as "name (1).pdf", a new file).
  def download_file(dir)
    FileUtils.mkdir_p(dir)
    @download_to = dir
    before = Dir.glob(File.join(dir, "*")).to_set
    @driver.execute_cdp("Browser.setDownloadBehavior", behavior: "allow", downloadPath: dir)
    yield
    wait_for_new_file(dir, before)
  end

  def wait_for_new_file(dir, before)
    deadline = Time.now + DOWNLOAD_TIMEOUT
    loop do
      files = Dir.glob(File.join(dir, "*")).reject { |f| before.include?(f) }
      partial = files.any? { |f| f.end_with?(".crdownload", ".tmp") }
      done = files.reject { |f| f.end_with?(".crdownload", ".tmp") || File.basename(f).start_with?(".") }
      return done.max_by { |f| File.mtime(f) } if done.any? && !partial
      raise "SecurePortal: Excel download didn't finish within #{DOWNLOAD_TIMEOUT}s" if Time.now > deadline

      sleep 1
    end
  end

  # Runs one SOP step; a failure names the step and the page it was on, so a JDSN screen that changed is found at once.
  def step(name)
    yield
  rescue StandardError => e
    raise e.class, "JDSN step \"#{name}\" failed on #{@driver.current_url}: #{e.message.lines.first&.strip}"
  end

  # Clicks the visible control whose text (or an input's value) is `text`, icons and arrows aside ("Table Options ▾"),
  # waiting up to STEP_TIMEOUT for it; the deepest one when a wrapper has the same text. `links_only`: only a link (an
  # RFQ or Quote # number, never the search field holding it). `new_window`: the click may open a new tab (Launch
  # Application): the driver moves to it.
  def click_text(text, new_window: false, links_only: false)
    raise ArgumentError, "refusing to click \"#{text}\": it writes to JDSN" if text.match?(FORBIDDEN)

    literal = xpath_literal(text)
    kinds = links_only ? "self::a" : CLICKABLE
    xpath = "//*[(#{kinds}) and (contains(normalize-space(.), #{literal}) or normalize-space(@value)=#{literal})]"
    windows = @driver.window_handles
    attempts = 0
    begin
      attempts += 1
      element = nil
      Selenium::WebDriver::Wait.new(timeout: STEP_TIMEOUT, ignore: Selenium::WebDriver::Error::StaleElementReferenceError).until do
        element = @driver.find_elements(xpath: xpath).select { |e| e.displayed? && control_label(e) == text }.last
      end
      label = control_label(element)
      raise ArgumentError, "refusing to click \"#{label}\": it writes to JDSN" if label.match?(FORBIDDEN)

      @driver.execute_script("arguments[0].scrollIntoView({block: 'center'});", element)
      begin
        element.click
      rescue Selenium::WebDriver::Error::ElementClickInterceptedError, Selenium::WebDriver::Error::ElementNotInteractableError
        @driver.execute_script("arguments[0].click();", element)
      end
    rescue Selenium::WebDriver::Error::StaleElementReferenceError
      # The page redrew the control between finding and clicking it (a pop-up closing refreshes the grid): the click did
      # not happen, so it is found again and clicked, up to three times.
      raise if attempts >= 3

      sleep 1
      retry
    end
    switch_to_new_window(windows) if new_window
    settle
  end

  # After a click that may open a tab: the newest tab, when one opened within a few seconds.
  def switch_to_new_window(before)
    opened = nil
    begin
      Selenium::WebDriver::Wait.new(timeout: 5).until { (opened = @driver.window_handles - before).any? }
    rescue Selenium::WebDriver::Error::TimeoutError
      return # it opened in the same tab
    end
    @driver.switch_to.window(opened.last)
  end

  def settle
    @wait.until { @driver.execute_script("return document.readyState") == "complete" }
    sleep 2 # the JDSN pages still build their forms and tables after readyState
  end

  # Waits up to STEP_TIMEOUT for the Bulk Quote page's quote grid (its Quote # links, which open each line's pop-up).
  # Some RFQs open on an empty grid: no quote lines for this supplier and no Download to Excel (seen on RFQ 716763,
  # 8 Dec 2026). Once the grid's headers have shown for EMPTY_GRID_AFTER seconds with no line, that is reported plainly.
  EMPTY_GRID_AFTER = 20

  def wait_for_quote_grid
    headers_since = nil
    Selenium::WebDriver::Wait.new(timeout: GRID_TIMEOUT, interval: 1, ignore: Selenium::WebDriver::Error::StaleElementReferenceError).until do
      next true if @driver.find_elements(xpath: QUOTE_LINK_XPATH).any?(&:displayed?)

      if @driver.find_elements(xpath: "//span[contains(@class,'colHeader') and normalize-space(.)='Quote #']").any?(&:displayed?)
        headers_since ||= Time.now
        if Time.now - headers_since > EMPTY_GRID_AFTER && @driver.find_elements(xpath: "//*[normalize-space(.)='Download to Excel']").none?(&:displayed?)
          raise EmptyGrid, "Deere's Bulk Quote page has no quote lines for this supplier (empty grid, no Download to Excel), checked #{Date.current.iso8601}"
        end
      end
      false
    end
    sleep 2 # the rest of the page's scripts (Download to Excel among them) settle after the grid shows
  end

  # The Supplier dropdown of the By RFQ form: the visible <select> with an option for this supplier code (the By Part
  # form has one too, hidden while By RFQ is open). A fresh Quote Search session fills its options a few seconds after
  # the page loads: waits up to STEP_TIMEOUT for them.
  def supplier_select(code)
    selects = []
    Selenium::WebDriver::Wait.new(timeout: STEP_TIMEOUT, interval: 1, ignore: Selenium::WebDriver::Error::StaleElementReferenceError).until do
      selects = @driver.find_elements(css: "select").select do |s|
        Selenium::WebDriver::Support::Select.new(s).options.any? { |o| option_label(o).include?(code) }
      end
      selects.any?
    end
    selects.find(&:displayed?) || selects.first
  rescue Selenium::WebDriver::Error::TimeoutError
    raise "no Supplier dropdown with #{code} on the page"
  end

  def option_label(option)
    "#{option.attribute('value')} #{option.attribute('textContent')}".squish
  end

  # Renames a download in its folder (a "-ab12" suffix when the name is taken); returns the new path.
  def rename_in(path, name)
    target = File.join(File.dirname(path), name.tr("/\\", "--"))
    target = target.sub(/(\.\w+)?\z/) { "-#{SecureRandom.hex(2)}#{Regexp.last_match(1)}" } if File.exist?(target) && target != path
    File.rename(path, target)
    target
  end

  def ist_now
    Time.find_zone!(AppConfig.ageing_time_zone).now
  end

  # A control's text as a person reads it: an input's value, else its text without icon and arrow characters.
  def control_label(element)
    raw = element.tag_name == "input" ? element.attribute("value") : element.attribute("textContent")
    raw.to_s.gsub(%r{[^\p{L}\p{N}\s\-/&.,()'"!:]}, "").squish
  end

  def xpath_literal(text)
    return "'#{text}'" unless text.include?("'")
    return "\"#{text}\"" unless text.include?('"')

    "concat('#{text.gsub("'", "', \"'\", '")}')"
  end
end
