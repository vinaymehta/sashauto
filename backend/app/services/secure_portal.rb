class SecurePortal
  # Deere rejected the SMS code typed in the popup (the run fails; Sync again asks for a new code).
  class OtpRejected < StandardError; end

  LOGIN_URL  = "https://sso.johndeere.com/".freeze          # TODO: login page URL
  TARGET_URL = "https://jdsnofi.deere.com/jdsnofi/servlet/com.deere.jdsnofi.view.servlet.WebServiceServlet".freeze  # TODO: page that requires being logged in
  # Username field, or a password field (Okta uses name="credentials.passcode"
  # for both the password and the OTP, so type=password is what tells them apart).
  LOGIN_FORM_CSS = 'input#input28, input[name="identifier"], input#input63, input[type="password"]'.freeze

  # TODO: confirm these against the real OTP page (paste @driver.page_source
  # when it shows) -- they're generic guesses covering Okta and most SMS forms.
  OTP_SEND_CODE_CSS = 'input.button.button-primary'.freeze
  OTP_INPUT_CSS = 'input[name="credentials.passcode"]'.freeze
  OTP_SUBMIT_CSS = 'input.button.button-primary'.freeze
  # The "Remember this device" box of Deere's SMS code page: ticked, Deere trusts this browser (its DT cookie, kept in
  # the saved session) and skips the SMS code at the next sign-ins for the period Deere allows. Found by its label's
  # words, else by an Okta-style name (never the sign-in page's "Keep me signed in", rememberMe).
  REMEMBER_DEVICE_LABEL = /remember\s+(this\s+)?device|don.?t\s+(challenge|ask)/i
  REMEMBER_DEVICE_CSS = "input[type=checkbox][name*=rememberDevice i], input[type=checkbox][name*=remember_device i]".freeze
  # The OtpHandoff request the Deere sync popup shows (Api::PortalSyncController).
  OTP_KEY = 'secure_portal'.freeze

  DOWNLOAD_DIR = Rails.root.join('public', 'secure_portal').to_s
  DOWNLOAD_TIMEOUT = 180
  EXCEL_BUTTON_CSS = 'a.aButton[onclick*="excelReport"]'.freeze

  # business => why its download failed (the last call).
  attr_reader :errors

  def initialize
    @errors = {}
    profile = chrome_profile_dir
    @webdriversetup = WebdriverSetup.new('secure_portal', user_data_dir: profile)
    @driver = @webdriversetup.driver
    @wait = @webdriversetup.wait
    # With a Chrome profile the saved-session file is still restored and saved: Chrome keeps the device's own cookies and
    # storage in the profile, but drops session-only cookies when it closes (Deere's sign-in, idx, is one of them).
    @session_store = BrowserSessionStore.new(session_key)
  end

  # Downloads the requirement report of each business, in one sign-in: `suppliers` maps a business to its Supplier
  # option (supplier number or part of the name; nil: the 2nd option). Returns { business => path }; a business whose download fails is
  # logged and left out. Every download is kept in DOWNLOAD_DIR, named with the business and the date and time it was
  # downloaded (IST), e.g. SupplierRequirements_DTP_16-10-26_13-05.xlsx.
  def call(suppliers = { 'dtp' => nil })
    ensure_logged_in
    suppliers.each_with_index.each_with_object({}) do |((business, supplier), i), files|
      open_page(TARGET_URL) if i.positive? # back to a fresh requirement screen for the next supplier
      files[business] = download_requirement_report(supplier, business)
    rescue StandardError => e
      @errors[business] = "Download failed: #{e.message.lines.first&.strip}"
      puts "[secure_portal] #{business}: download failed (#{e.class}: #{e.message.lines.first&.strip})"
    end
  ensure
    @driver.quit
  end

  # Requirement screen: Supplier = the option whose number or name contains `supplier_text` (else the 2nd option),
  # Type = "All", then "Download to Excel". Blocks until the file has fully landed on disk.
  def download_requirement_report(supplier_text = nil, business = nil)
    supplier_el = @driver.find_element(id: 'supplierNum')
    supplier = Selenium::WebDriver::Support::Select.new(supplier_el)
    wanted = if supplier_text.present?
      supplier.options.find { |o| "#{o.attribute('value')} #{option_text(o)}".downcase.include?(supplier_text.downcase) } ||
        raise("SecurePortal: no Supplier option contains \"#{supplier_text}\" (options: #{supplier.options.map { |o| option_text(o) }.join(' | ')})")
    else
      supplier.options[1]
    end
    second_value = wanted.attribute('value')
    unless supplier.first_selected_option.attribute('value') == second_value
      choose_option(supplier_el, second_value) # onchange -> selectSupplier(..., 'refresh') reloads the form
      wait_for_form_refresh(supplier_el)
    end
    puts "Supplier: -> #{selected_text('supplierNum')}"

    choose_option(@driver.find_element(id: 'type'), 'All')
    puts "Type: -> #{selected_text('type')}"

    FileUtils.mkdir_p(DOWNLOAD_DIR)
    clicked_at = Time.now - 1
    # Headless Chrome doesn't always honour the download prefs from WebdriverSetup.
    @driver.execute_cdp('Browser.setDownloadBehavior', behavior: 'allow', downloadPath: DOWNLOAD_DIR)

    excel_button = @driver.find_element(css: EXCEL_BUTTON_CSS)
    @driver.execute_script("arguments[0].click();", excel_button)
    file_path = timestamped(wait_for_download(clicked_at), business)
    puts "Downloaded: -> #{file_path} (#{File.size(file_path)} bytes)"
    file_path
  end

  # Replays the saved cookies/storage (SSO session + the 30-day "device
  # verified" OTP cookie) into this fresh driver, then only does whichever
  # step the site still asks for: password login, SMS OTP, or neither.
  def ensure_logged_in
    restored = @session_store.restore(@driver)
    open_page(target_url)
    puts restored ? "Restored saved session" : "No saved session, logging in from scratch"

    # Not clearing the saved session here on purpose: the SSO session may have
    # expired while the OTP device-trust cookie is still valid, and wiping it
    # would force an OTP that isn't actually needed.
    sleep 10
    login if login_form?
    sleep 5
    verify_otp if otp_form?
    # raise "SecurePortal: not logged in, still on #{@driver.current_url}" if login_form? || otp_form?
    @session_store.capture_storage(@driver)
    @session_store.save(@driver) # refresh rotated cookies/tokens so the session keeps sliding forward
  end

  def login
    open_page(LOGIN_URL)
    sleep 3
    input_email = @driver.find_element(css: 'input[name="identifier"]')
    input_email.send_keys(AppConfig.portal_username)
    sleep 3
    remember_me = @driver.find_element(css: 'input[name="rememberMe"]')
    @driver.execute_script("arguments[0].click();", remember_me)
    sleep 3
    submit_button = @driver.find_element(css: 'input.button.button-primary')
    submit_button.click
    sleep 3
    input_password = @driver.find_element(css: 'input[type="password"]')
    input_password.send_keys(AppConfig.portal_password)
    sleep 3
    submit_button = @driver.find_element(css: 'input.button.button-primary')
    submit_button.click
    sleep 5
    puts "First title: -> #{@driver.title}"
    @session_store.capture_storage(@driver)
    @session_store.save(@driver) # keep the SSO session even if the OTP step below times out
    open_page(target_url)
    sleep 3
    puts "Second title: -> #{@driver.title}"
    @session_store.capture_storage(@driver)
  end

  # Asks a person for the SMS code (the OTP box of the Deere sync popup in the app; the people who look after the sync
  # are alerted as soon as it opens, PortalAlerts.otp_needed) and types it in. Raises
  # OtpHandoff::TimedOut when nobody enters it in time, and fails the run when Deere rejects it: the popup then offers
  # Sync again, which asks for a new code.
  def verify_otp
    handoff = OtpHandoff.new(OTP_KEY, label: 'John Deere')
    deadline = Time.now + OtpHandoff::WAIT_TIMEOUT
    tick_remember_device
    send_code = @driver.find_elements(css: OTP_SEND_CODE_CSS).find(&:displayed?)
    if send_code
      send_code.click
      sleep 3
    end

    code = handoff.wait_for_code(deadline: deadline, alert: true)
    raise OtpHandoff::TimedOut, "No OTP was entered within #{OtpHandoff::WAIT_TIMEOUT / 60} minutes." unless code

    puts "OTP received, submitting"
    enter_otp(code)
    handoff.finish
    raise OtpRejected, "Deere rejected the OTP. Click Sync again to get a new code." if otp_form?

    @session_store.capture_storage(@driver)
    @session_store.save(@driver) # this is what persists the 30-day device-trust cookie
    open_page(target_url) unless @driver.current_url.start_with?(target_url)
  end

  def logged_in?
    !login_form? && !otp_form?
  end

  private

  # The saved-session file (tmp/browser_sessions/<key>.json). The JDSN jobs (JdsnRfqPortal) keep their own, so the order
  # sync's daily password sign-in never replaces the JDSN sign-in (which passed Deere's SMS check).
  def session_key
    'secure_portal'
  end

  # The page the sign-in steps open and come back to, and the folder downloads land in: JdsnRfqPortal (the RFQ list)
  # gives its own.
  def target_url
    TARGET_URL
  end

  def download_dir
    DOWNLOAD_DIR
  end

  # A persistent Chrome profile folder, or nil for the saved-session file: the order sync uses the file; JdsnRfqPortal
  # may give a folder (AppConfig.jdsn_chrome_profile_dir).
  def chrome_profile_dir
    nil
  end

  # Ticks "Remember this device" on the SMS code page when it is there and not ticked yet (it may sit on the Send code
  # step or on the code step: called on both). Without it Deere asks for a code every time its sign-in session ends.
  def tick_remember_device
    box = @driver.find_elements(css: REMEMBER_DEVICE_CSS).find { |b| b.displayed? || b.attribute("id").present? }
    box ||= @driver.find_elements(xpath: "//label").filter_map do |label|
      next unless label.text.to_s.squish.match?(REMEMBER_DEVICE_LABEL)

      target = label.attribute("for").presence
      (target && @driver.find_elements(id: target).first) || label.find_elements(css: "input[type=checkbox]").first
    end.first
    return puts("No \"Remember this device\" box on this page") unless box
    return if box.selected?

    @driver.execute_script("arguments[0].click();", box) # Okta hides the real box behind a styled one
    puts box.selected? ? "Ticked \"Remember this device\"" : "Could not tick \"Remember this device\""
  rescue Selenium::WebDriver::Error::WebDriverError => e
    puts "Remember this device: #{e.class.name.demodulize}"
  end

  def enter_otp(code)
    input = @driver.find_elements(css: OTP_INPUT_CSS).find(&:displayed?)
    raise "SecurePortal: OTP input not found on #{@driver.current_url} -- update OTP_INPUT_CSS" unless input

    input.clear
    input.send_keys(code)
    tick_remember_device
    @driver.find_elements(css: OTP_SUBMIT_CSS).find(&:displayed?)&.click
    sleep 8
    @wait.until { @driver.execute_script('return document.readyState') == 'complete' }
  end

  # The supplier "refresh" either reloads the page (old element goes stale) or
  # rebuilds the form via AJAX; wait for whichever happens, then for it to settle.
  def wait_for_form_refresh(old_element)
    begin
      Selenium::WebDriver::Wait.new(timeout: 15, ignore: []).until { stale?(old_element) }
    rescue Selenium::WebDriver::Error::TimeoutError
      nil # no full reload happened -- the settle wait below covers an AJAX refresh
    end
    @wait.until { @driver.execute_script('return document.readyState') == 'complete' }
    @wait.until { @driver.find_elements(id: 'type').any? }
    sleep 3
  end

  # Picks an option of a <select>. Waits up to 15s for it to be visible and picks it like a user; when Chrome still
  # refuses (ElementNotInteractableError: the portal hides the real <select> behind its own dropdown, which broke most
  # scheduled runs), logs the <select>'s state and sets the value with JavaScript, firing the change event the page
  # listens to (its onchange).
  def choose_option(select_el, value)
    begin
      Selenium::WebDriver::Wait.new(timeout: 15).until { select_el.displayed? }
    rescue Selenium::WebDriver::Error::TimeoutError
      nil # still hidden: the fallback below handles it
    end
    Selenium::WebDriver::Support::Select.new(select_el).select_by(:value, value)
  rescue Selenium::WebDriver::Error::ElementNotInteractableError
    state = @driver.execute_script(<<~JS, select_el)
      const s = arguments[0], st = getComputedStyle(s), r = s.getBoundingClientRect(), n = s.nextElementSibling;
      return `display=${st.display} visibility=${st.visibility} size=${Math.round(r.width)}x${Math.round(r.height)} ` +
             `next=${n ? n.tagName + '.' + n.className : 'none'} ready=${document.readyState}`;
    JS
    puts "#{select_el.attribute('id')}: not clickable (#{state}); setting it with JavaScript"
    @driver.execute_script(<<~JS, select_el, value)
      arguments[0].value = arguments[1];
      arguments[0].dispatchEvent(new Event('change', { bubbles: true }));
    JS
  end

  def stale?(element)
    element.enabled?
    false
  rescue Selenium::WebDriver::Error::StaleElementReferenceError
    true
  end

  def selected_text(select_id)
    option_text(Selenium::WebDriver::Support::Select.new(@driver.find_element(id: select_id)).first_selected_option)
  end

  # An option's text. The portal hides the real <select> (display: none), so Selenium's `text` (visible text only) is
  # always ""; textContent is the text in the page.
  def option_text(option)
    option.attribute('textContent').to_s.strip
  end

  # Renames the download to "<name>_<BUSINESS>_<dd-mm-yy>_<HH-MM>.<ext>" (IST), so each download is kept and shows
  # whose it is, e.g. SupplierRequirements.xlsx -> SupplierRequirements_DTP_16-10-26_13-05.xlsx. Returns the new path.
  def timestamped(path, business = nil)
    stamp = Time.find_zone!(AppConfig.ageing_time_zone).now.strftime('%d-%m-%y_%H-%M')
    ext = File.extname(path)
    name = File.basename(path, ext).sub(/ \(\d+\)\z/, '') # Chrome's "(1)" when the name was taken
    name = "#{name}_#{business.to_s.upcase}" if business.present?
    target = File.join(File.dirname(path), "#{name}_#{stamp}#{ext}")
    target = File.join(File.dirname(path), "#{name}_#{stamp}-#{SecureRandom.hex(2)}#{ext}") if File.exist?(target)
    File.rename(path, target)
    target
  end

  # Chrome writes "<name>.crdownload" while downloading and renames it when done.
  # Only files written after the click (`since`) count: earlier downloads are kept, and Chrome may overwrite a file
  # of the same name.
  def wait_for_download(since)
    deadline = Time.now + DOWNLOAD_TIMEOUT
    loop do
      files = Dir.glob(File.join(download_dir, '*')).select { |f| File.mtime(f) >= since }
      done = files.reject { |f| f.end_with?('.crdownload', '.tmp') || File.basename(f).start_with?('.') }
      return done.max_by { |f| File.mtime(f) } if done.any? && files.none? { |f| f.end_with?('.crdownload') }
      raise "SecurePortal: Excel download didn't finish within #{DOWNLOAD_TIMEOUT}s" if Time.now > deadline

      sleep 2
    end
  end

  def login_form?
    @driver.find_elements(css: LOGIN_FORM_CSS).any?(&:displayed?)
  end

  def otp_form?
    @driver.find_elements(css: OTP_INPUT_CSS).any?(&:displayed?) ||
      @driver.find_elements(css: OTP_SEND_CODE_CSS).any?(&:displayed?)
  end

  def open_page(url)
    @driver.get(url)
    @wait.until { @driver.execute_script('return document.readyState') == 'complete' }
    sleep 3 # SSO redirects (app -> IdP -> app) can still be in flight after readyState
  end
end