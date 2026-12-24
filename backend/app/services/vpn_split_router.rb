# Wraps bin/vpn_split_routing.sh so SSH (:22) and the Rails web server (:80)
# stay reachable while one or more "vpn" queue scraper services below have
# openvpn connected. NordVPN pushes `redirect-gateway def1`,
# which replaces the box's default route with the tunnel the moment openvpn
# connects -- without this, inbound SSH/HTTP replies try to leave via tun0
# and get dropped, and the server goes unresponsive until the VPN
# disconnects. See bin/vpn_split_routing.sh for the full explanation.
#
# The "vpn" Sidekiq queue's concurrency is pinned to 1 (config/sidekiq_vpn.yml)
# -- running 2+ openvpn tunnels at once was found to make the box
# unresponsive, so only one "vpn" queue job connects at a time. But
# .with_vpn is still reference-counted (not just a simple on/off), because
# the pre-existing PythonWebdriverSetup fallback callers
# (individual_urls_scrapper_worker.rb, url_scraper_service.rb,
# articles_controller.rb#preview_url) can call in concurrently from the
# "selenium" queue or straight off a web request, independently of the vpn
# queue's own job. All of .with_vpn's bookkeeping below (the session counter
# and the cached real iface/gateway) lives in STATE_FILE, guarded by flock on
# LOCK_FILE, so it stays correct whichever combination of callers overlaps.
#
# Usage (preferred): wrap the scraping in .with_vpn -- see e.g. insperity.rb.
#   VpnSplitRouter.with_vpn(config: 'nordvpn_usa_new_york_udp.ovpn') do
#     ... scraping ...
#   end
#
# Lower-level primitives (.capture_default_route / .enable! / .disable!) are
# kept for manual/console use; .with_vpn does not use them directly (see
# .reserve!/.release! below) because it must NOT re-run capture_default_route
# for every concurrent caller -- see .reserve!'s comment for why.
require "open3"
require "securerandom"

class VpnSplitRouter
  SCRIPT = Rails.root.join("bin", "vpn_split_routing.sh").to_s
  PORTS = "22 80 443" # nginx serves HTTPS on 443 too -- leaving it out made the site hang
  DEFAULT_CONFIG = "nordvpn_usa_new_york_udp.ovpn"
  STATE_FILE = Rails.root.join("tmp", "vpn_split_router_state.json").to_s
  LOCK_FILE = Rails.root.join("tmp", "vpn_split_router.lock").to_s

  # Set DISABLE_VPN_SPLIT_ROUTING=true (e.g. in the vpn queue's env) to make
  # enable!/disable!/with_vpn's routing exception no-ops without touching any
  # code -- useful for A/B testing whether this routing exception is
  # responsible for some other symptom (e.g. a scraper suddenly getting no
  # data back).
  def self.enabled?
    ENV["DISABLE_VPN_SPLIT_ROUTING"] != "true"
  end

  # Must be called BEFORE openvpn connects -- once connected, the default
  # route points at tun0 and this would capture the VPN's gateway instead of
  # the server's real one.
  def self.capture_default_route
    route = `ip route show default`.lines.first.to_s
    match = route.match(/default via (\S+) dev (\S+)/)
    unless match
      Rails.logger.warn("VpnSplitRouter: couldn't parse default route from #{route.inspect}")
      return [ nil, nil ]
    end

    iface = match[2]
    gateway = match[1]

    # If the box's current default route is already a tunnel interface, a
    # VPN session (ours or someone else's) is already up -- capturing that
    # as "the real gateway" would mean the split-route exception protects
    # SSH/HTTP by routing them back into that tunnel, not out to the
    # internet. Refuse rather than compound an already-bad state.
    if iface.match?(/\A(tun|tap|ppp)/)
      Rails.logger.warn("VpnSplitRouter: default route already points at #{iface} -- a VPN session appears to " \
                         "already be active; refusing to capture it as the real gateway")
      return [ nil, nil ]
    end

    [ iface, gateway ]
  end

  # Reference-counted so several concurrent VPN sessions (see the file
  # header) can share this one exception without stepping on each other:
  # the underlying setup/teardown in bin/vpn_split_routing.sh is a single
  # global exception keyed on ports 22/80, not on any particular tunnel
  # interface, so it only needs to be installed once (first caller) and
  # only torn down once every caller using it has finished -- tearing it
  # down while a sibling session's tunnel is still up would leave that
  # sibling's SSH/HTTP unprotected for the rest of its run.
  #
  # Kept for manual/console use; capture iface/gateway yourself first via
  # .capture_default_route. .with_vpn manages its own counter via
  # .reserve!/.release! instead of calling this, since it can't assume it's
  # safe to re-run capture_default_route once another session is already up.
  def self.enable!(iface, gateway)
    return unless enabled?

    with_lock do |f|
      state = read_state(f)
      count = state["count"].to_i
      if count.zero?
        return unless iface && gateway

        system("sudo #{SCRIPT} setup #{iface} #{gateway} \"#{PORTS}\"")
      end
      write_state(f, state.merge("count" => count + 1))
    end
  end

  def self.disable!
    return unless enabled?

    with_lock do |f|
      state = read_state(f)
      count = [ state["count"].to_i - 1, 0 ].max
      system("sudo #{SCRIPT} teardown") if count.zero?
      write_state(f, count.zero? ? { "count" => 0 } : state.merge("count" => count))
    end
  end

  class UnprotectedRouteError < StandardError; end
  class TunnelError < StandardError; end

  # Connects openvpn + split-routing, yields, then tears both down --
  # safe to call concurrently: each call gets its own openvpn process on its
  # own PID (via --writepid) and its own config, so N services can each run
  # "on their own VPN" at once and only ever kill their own tunnel, never a
  # sibling's. The split-routing exception itself is shared (see .reserve!).
  #
  # Two failure modes this guards against, both of which leave SSH/HTTP
  # unreachable and -- unlike a normal VPN window -- NOT self-healing once
  # the block returns:
  #
  # 1. capture_default_route couldn't parse a real gateway/iface. .reserve!
  #    only needs this from the very first concurrent caller (see its
  #    comment) -- if that first capture fails, this refuses to connect any
  #    VPN at all rather than silently proceeding unprotected.
  # 2. wait_thr.pid (from Open3.popen3("sudo openvpn ...")) is the PID sudo
  #    itself spawned, not necessarily the real openvpn daemon -- depending
  #    on how sudo forks/execs, killing that PID alone can silently fail to
  #    actually stop openvpn. If release! then tears down the routing
  #    exception (once the last session finishes) while a tunnel is still
  #    alive, the box is left with the default route still hijacked and now
  #    zero protection -- permanently unresponsive until someone manually
  #    kills the real process. Fixed by having openvpn write its own true
  #    PID (--writepid) and verifying that PID is actually gone before
  #    kill_openvpn returns.
  def self.with_vpn(config: DEFAULT_CONFIG)
    reserve!

    pid_file = "/tmp/vpn_split_router_#{Process.pid}_#{SecureRandom.hex(6)}.pid"
    log_file = "/tmp/vpn_split_router_#{Process.pid}_#{SecureRandom.hex(6)}.log"
    # openvpn's output goes to a file (not an undrained pipe, which would fill up
    # and block openvpn) and stdin is closed.
    ovpn_pid = Process.spawn("sudo", "openvpn", "--config", config, "--writepid", pid_file,
                             "--log", log_file, in: File::NULL, out: File::NULL, err: File::NULL)
    watchdog = nil
    # If the admin's SSH/console session drops mid-run, SIGHUP would kill this
    # process between "kill openvpn" and "tear down routing", leaving stale routes
    # and a stuck session counter. Ignore it so the ensure below always completes.
    old_hup = Signal.trap("HUP", "IGNORE")
    begin
      wait_for_tunnel(log_file)
      reapply!
      # openvpn can re-push routes on a ping-restart/reconnect; keep the SSH/HTTP
      # exception pinned for as long as the tunnel is up.
      watchdog = Thread.new do
        loop do
          sleep 5
          begin
            reapply!
          rescue StandardError => e
            Rails.logger.warn("VpnSplitRouter: reapply! failed: #{e.message}")
          end
        end
      end
      yield
    ensure
      watchdog&.kill
      Signal.trap("HUP", old_hup || "DEFAULT")
      kill_openvpn(pid_file, ovpn_pid)
      Process.detach(ovpn_pid)
      release!
      [ pid_file, log_file ].each { |f| File.delete(f) if File.exist?(f) }
    end
  end

  # Blocks until openvpn says the tunnel is up (up to 60s), then gives routes a
  # moment to settle. Raises when it does not come up (wrong login, server down):
  # going on would open Deere from this server's own address.
  def self.wait_for_tunnel(log_file, timeout: 60)
    deadline = Time.now + timeout
    loop do
      log = File.exist?(log_file) ? File.read(log_file).scrub : ""
      break if log.include?("Initialization Sequence Completed")
      raise TunnelError, "the VPN refused the login (check auth-user-pass in the .ovpn file)" if log.include?("AUTH_FAILED")
      if Time.now > deadline
        raise TunnelError, "the VPN did not connect in #{timeout}s: #{log.lines.last.to_s.strip}"
      end

      sleep 1
    end
    sleep 3
  end

  # Re-applies the (idempotent) split-routing exception AFTER the tunnel is
  # up. openvpn's redirect-gateway/route pushes and its config can
  # reset routing state when they connect, which silently undoes a setup that
  # only ran beforehand -- the old enable! flow ran after connecting, which is
  # why it kept SSH/HTTP reachable.
  def self.reapply!
    return unless enabled?

    with_lock do |f|
      state = read_state(f)
      iface, gateway = state["iface"], state["gateway"]
      next unless iface && gateway
      next unless state["count"].to_i.positive? # never re-install after teardown

      system("sudo #{SCRIPT} setup #{iface} #{gateway} \"#{PORTS}\"")
    end
  end

  # Increments the shared VPN session counter, installing the split-routing
  # exception on the very first caller (0 -> 1) and reusing it for every
  # concurrent caller after that. Deliberately does NOT call
  # capture_default_route on every call: once the first session's openvpn is
  # up, the box's live default route points at ITS tunnel, so a second
  # caller's own capture_default_route would see a tunnel interface and
  # refuse (capture_default_route's own guard against capturing a VPN's
  # gateway as "the real one") -- which would wrongly fail every session
  # after the first. Instead the real iface/gateway is captured once and
  # cached in STATE_FILE for as long as at least one session stays up.
  def self.reserve!
    return unless enabled?

    with_lock do |f|
      state = read_state(f)
      count = state["count"].to_i
      if count.zero?
        iface, gateway = capture_default_route
        if iface.nil? || gateway.nil?
          raise UnprotectedRouteError, "couldn't determine the box's real default route -- refusing to connect " \
                                        "VPN without a way to protect SSH/HTTP (see capture_default_route)"
        end

        system("sudo #{SCRIPT} setup #{iface} #{gateway} \"#{PORTS}\"")
        state = { "iface" => iface, "gateway" => gateway }
      end
      write_state(f, state.merge("count" => count + 1))
    end
  end

  def self.release!
    return unless enabled?

    with_lock do |f|
      state = read_state(f)
      count = [ state["count"].to_i - 1, 0 ].max
      if count.zero?
        system("sudo #{SCRIPT} teardown")
        state = {}
      end
      write_state(f, state.merge("count" => count))
    end
  end

  # Prefers the PID openvpn wrote about itself (reliable regardless of how
  # sudo forks/execs); falls back to the Open3-reported PID only if that
  # file never showed up. Verifies the process is actually gone -- escalating
  # to SIGKILL if needed -- before returning, since the caller tears down the
  # routing protection immediately after this. Only ever targets the PID
  # this specific call started, so one service's teardown can never kill
  # another concurrently-running service's VPN.
  def self.kill_openvpn(pid_file, fallback_pid)
    real_pid = File.exist?(pid_file) ? File.read(pid_file).strip.presence : nil
    target = real_pid || fallback_pid.to_s
    return if target.blank?

    system("sudo kill -TERM #{target}")
    10.times do
      break unless system("sudo kill -0 #{target} > /dev/null 2>&1")

      sleep 1
    end

    return unless system("sudo kill -0 #{target} > /dev/null 2>&1")

    Rails.logger.warn("VpnSplitRouter: pid #{target} still alive after SIGTERM, escalating to SIGKILL")
    system("sudo kill -KILL #{target}")
  end

  def self.with_lock
    FileUtils.mkdir_p(File.dirname(LOCK_FILE))
    File.open(LOCK_FILE, File::RDWR | File::CREAT, 0o644) do |f|
      f.flock(File::LOCK_EX)
      begin
        yield f
      ensure
        f.flock(File::LOCK_UN)
      end
    end
  end
  private_class_method :with_lock

  def self.read_state(f)
    f.rewind
    raw = f.read
    raw.present? ? JSON.parse(raw) : {}
  rescue JSON::ParserError
    {}
  end
  private_class_method :read_state

  def self.write_state(f, state)
    f.rewind
    f.truncate(0)
    f.write(state.to_json)
    f.flush
  end
  private_class_method :write_state
end
