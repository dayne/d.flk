module Flk
  # Host networking: one bridge, a pre-created pool of user-owned taps
  # (setup-host.sh), so day-to-day flk never needs sudo.
  module Net
    BRIDGE  = ENV.fetch("FLK_BRIDGE", "flkbr0")
    SUBNET  = ENV.fetch("FLK_SUBNET", "172.30.0") # /24
    GATEWAY = "#{SUBNET}.1".freeze
    POOL    = Integer(ENV.fetch("FLK_TAPS", "16"))
    DNS     = ENV.fetch("FLK_DNS", "1.1.1.1 9.9.9.9")

    module_function

    def tap(i) = "flktap#{i}"
    def ip(i)  = "#{SUBNET}.#{10 + i}"
    def mac(i) = format("06:00:ac:1e:00:%02x", 10 + i)
    def tap_exists?(i) = File.exist?("/sys/class/net/#{tap(i)}")
    def bridge_up? = File.exist?("/sys/class/net/#{BRIDGE}")

    # The host's address on the default route: where forwarded host ports
    # answer (from the host itself too). Not 127.0.0.1: the DNAT rules skip
    # loopback.
    def host_lan_ip
      out, st = Open3.capture2e("ip", "-o", "route", "get", "1.1.1.1")
      st.success? ? out[/\bsrc (\S+)/, 1] : nil
    rescue SystemCallError
      nil
    end

    # Where people should connect: the host setting `address`, else the
    # default route's source (host_lan_ip).
    def host_address
      Host.settings["address"] || host_lan_ip
    rescue Error
      host_lan_ip
    end

    # IPv4 addresses on this host's interfaces (not loopback).
    def local_addresses
      out, st = Open3.capture2e("ip", "-o", "-4", "addr", "show")
      st.success? ? out.scan(%r{\binet (\d+\.\d+\.\d+\.\d+)/}).flatten.reject { _1.start_with?("127.") } : []
    rescue SystemCallError
      []
    end

    # Kernel-level IP config: works even in images without iproute2.
    def kernel_ip_arg(i, hostname) = "ip=#{ip(i)}::#{GATEWAY}:255.255.255.0:#{hostname}:eth0:off"

    def used = Dir.glob(File.join(ROOT, "apps/*/machines/*/machine.json")).filter_map { Util.read_json(_1)&.dig("tap_index") }
    def free_count = (0...POOL).count { !used.include?(_1) && tap_exists?(_1) }

    def allocate!
      taken = used
      i = (0...POOL).find { !taken.include?(_1) } or
        raise Error, "tap pool exhausted (#{POOL}); re-run: #{Util.setup_host_cmd("FLK_TAPS=#{POOL * 2}")}"
      raise Error, "#{tap(i)} doesn't exist; run: #{Util.setup_host_cmd}" unless tap_exists?(i)
      i
    end
  end

  class App
    NAME_RE = /\A[a-z0-9][a-z0-9-]{0,62}\z/

    attr_reader :name

    def self.all = Dir.glob(File.join(ROOT, "apps", "*")).select { File.directory?(_1) }.sort.map { new(File.basename(_1)) }

    def initialize(name)
      raise Error, "invalid app name '#{name}' (lowercase letters, digits, dashes)" unless name.to_s.match?(NAME_RE)
      @name = name
    end

    def dir     = File.join(ROOT, "apps", name)
    def exists? = File.directory?(dir)
    def create! = FileUtils.mkdir_p(%w[machines volumes images].map { File.join(dir, _1) })

    def meta_path = File.join(dir, "app.json")
    def meta      = Util.read_json(meta_path, { "name" => name, "releases" => [], "created_at" => Util.now })
    def save_meta(m) = Util.write_json(meta_path, m)
    # The newest release that didn't fail its health checks.
    def current_release = meta["releases"].reject { _1["status"] == "failed" }.last
    def release(version) = meta["releases"].find { _1["version"] == version }

    def machines
      Dir.glob(File.join(dir, "machines", "*", "machine.json"))
         .map { Machine.new(self, Util.read_json(_1)) }.sort_by(&:created_at)
    end

    # Accepts an ID prefix or a machine name, like fly.
    def machine!(ref)
      found = machines.select { |m| m.id.start_with?(ref) || m.name == ref }
      raise Error, "no machine matching '#{ref}' in app #{name}" if found.empty?
      raise Error, "'#{ref}' is ambiguous: #{found.map(&:id).join(', ')}" if found.size > 1
      found.first
    end

    def secrets_path = File.join(dir, "secrets.json")
    def secrets      = Util.read_json(secrets_path, {})
    def save_secrets(h) = Util.write_json(secrets_path, h, mode: 0o600)

    # A volume flk didn't create in its own state dir (--path, import, or a
    # path edited by hand): flk never deletes its file.
    def self.external_volume?(v) = v["external"] || !File.expand_path(v["path"].to_s).start_with?("#{ROOT}/")

    def volumes_path = File.join(dir, "volumes.json")
    def volumes      = Util.read_json(volumes_path, [])
    def save_volumes(v) = Util.write_json(volumes_path, v)

    def volume!(ref)
      volumes.find { _1["id"] == ref } || volumes.find { _1["name"] == ref } ||
        raise(Error, "no volume '#{ref}' in app #{name}")
    end
  end

  class Machine
    ADJ  = %w[frosty quiet rapid amber silent misty bold lucky gentle crimson hidden swift lively mellow polar sunny].freeze
    NOUN = %w[river spruce otter raven glacier ember comet meadow falcon harbor tundra cedar lynx canyon willow aurora].freeze

    attr_reader :app, :h

    def self.generate_name = "#{ADJ.sample}-#{NOUN.sample}-#{rand(1000..9999)}"

    def initialize(app, h)
      @app = app
      @h = h
    end

    %w[id name tap_index ip mac release config created_at updated_at].each { |k| define_method(k) { h[k] } }

    def dir     = File.join(app.dir, "machines", id)
    def path(f) = File.join(dir, f)
    def session = "flk-#{id}"

    def save!
      h["updated_at"] = Util.now
      Util.write_json(path("machine.json"), h)
    end

    def pid = File.exist?(path("pid")) ? File.read(path("pid")).to_i : nil

    # Its pid must be *its* firecracker: a pid file left by a reboot can name
    # another machine's new one (or a tmux server, whose command line can
    # hold the one that started it). Matched on the API socket's tail, not
    # its full path, so a differently spelled FLK_HOME still matches.
    def running?
      p = pid or return false
      argv = File.read("/proc/#{p}/cmdline").split("\0")
      argv[0].to_s.end_with?("firecracker") && argv.any? { _1.end_with?("/machines/#{id}/fc.sock") }
    rescue SystemCallError
      false
    end

    # Firecracker went away without flk stopping it: the app exited, the
    # guest powered off, or it crashed. Its pid file (and host ports) linger.
    def exited? = !pid.nil? && !running? && !stopping?

    # Its pid file is from before the host booted: the host went down with
    # it running (a crash, power loss, or shutdown that didn't stop it). Not
    # the app's exit: flk resume brings it back, not its restart policy.
    def exited_before_boot?
      File.mtime(path("pid")) < Util.boot_time
    rescue SystemCallError
      false
    end

    # flk is stopping it (VM.stop): its exit is expected, so the exit hook
    # must neither reap nor restart it. A marker left by a crashed flk
    # expires after the longest possible stop.
    def stopping?
      t = File.mtime(path("stopping"))
      Time.now - t < (config["kill_timeout"] || 10).to_i + 60
    rescue SystemCallError
      false
    end

    # The restart policy it was deployed with (older machines: the default).
    def restart_policy = config["restart"] || { "policy" => "on-failure", "retries" => 10 }

    # The app's exit status from its last boot, from init's log line; nil if
    # it never got that far (crash, kernel panic, killed).
    def last_exit_status
      tail = File.open(path("console.log"), "rb") do |f|
        f.seek([f.size - 65_536, 0].max)
        f.read
      end
      boot = tail.rindex("--- flk: booting") || 0
      tail[boot..][/.*\[flk-init\] app exited with status (\d+)/m, 1]&.to_i
    rescue SystemCallError
      nil
    end

    # No process, and a snapshot to go on from (Snapshot): flk machine
    # suspend, or stop-all for an app with [flk] on_host_stop = "suspend".
    def suspended? = !running? && File.exist?(path("snapshot/meta.json"))

    def state = running? ? "started" : (suspended? ? "suspended" : "stopped")

    # What the user last asked for: start/restart/deploy/scale say "started",
    # `machine stop` says "stopped"; exiting on its own changes nothing. flk
    # resume brings back "started" machines. Machines from before this field
    # count as started if a pid file says they were running when the host
    # went down. `machine suspend` says "suspended": it stays so over a
    # reboot, until someone starts it.
    def desired_state = h["desired_state"] || (pid ? "started" : "stopped")
  end
end
