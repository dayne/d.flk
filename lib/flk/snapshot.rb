require "digest"

module Flk
  # Machine snapshots (docs/snapshot-design.md): `flk machine suspend`
  # writes a machine's memory and device state to machines/ID/snapshot/
  # and ends its Firecracker; the next start loads them and the guest
  # goes on where it was paused. A snapshot holds what the disks don't
  # have yet, so flk never drops one quietly: it restores it, or refuses
  # and says what to do (`flk machine start ID --cold` drops it).
  #
  #   snapshot/state      Firecracker's device and CPU state
  #   snapshot/mem        the guest's memory: memory_mb in size, with holes
  #                       dug where it was zeros; mode 0600 (secrets)
  #   snapshot/meta.json  written last: the file that makes it count, with
  #                       what the snapshot depends on (see facts)
  #
  # A snapshot is used once: the disks move on as soon as the guest runs
  # again, so a load that worked unlinks the files. Firecracker keeps mem
  # open and mapped (pages come in as the guest touches them), so its
  # space is held until that machine next stops.
  module Snapshot
    MARGIN = 1024**3 # free space left over after the memory file

    module_function

    def dir(m)   = m.path("snapshot")
    def state(m) = File.join(dir(m), "state")
    def mem(m)   = File.join(dir(m), "mem")
    def meta_path(m) = File.join(dir(m), "meta.json")
    def meta(m)  = Util.read_json(meta_path(m), nil)
    def exist?(m) = File.exist?(meta_path(m))

    # What a snapshot of m depends on, as it is now: the release, the
    # Firecracker binary, the machine as deployed, and every disk (size
    # and mtime: nothing may write them while the machine is suspended).
    def facts(m)
      bin = VM.firecracker_bin
      { "release" => m.release,
        "firecracker" => Digest::SHA256.file(bin).hexdigest,
        "machine" => Digest::SHA256.hexdigest(JSON.generate([m.config, m.ip, m.mac, m.tap_index])),
        "disks" => VM.drives(m).to_h { |d| [d["path_on_host"], disk_fact(d["path_on_host"])] } }
    end

    def disk_fact(path)
      st = File.stat(path)
      { "size" => st.size, "mtime" => st.mtime.utc.iso8601(6) }
    rescue SystemCallError
      nil
    end

    # Why m's snapshot can't be loaded any more, or nil when it fits.
    def unfit(m)
      was = meta(m) or return "it has no record (snapshot/meta.json)"
      return "its files are missing" unless File.exist?(state(m)) && File.exist?(mem(m))
      now = facts(m)
      return "the machine is on release v#{now['release']} now, the snapshot is of v#{was['release']}" if now["release"] != was["release"]
      return "the machine's configuration changed since" if now["machine"] != was["machine"]
      return "Firecracker was replaced since (flk setup)" if now["firecracker"] != was["firecracker"]
      changed = was["disks"].keys.find { now["disks"][_1] != was["disks"][_1] }
      return "#{changed} #{now['disks'][changed] ? 'was written' : 'is missing'} since the snapshot" if changed
      return "the machine's disks changed since" if now["disks"].keys != was["disks"].keys
      nil
    end

    # Why m can't be suspended right now, or nil. The machine keeps
    # running either way.
    def refusal(m)
      return "it isn't running" unless m.running?
      if m.config["huge_pages"]
        return "it has huge_pages, and a snapshot of huge pages can't be loaded from a file"
      end
      return "a backup of its volume is running" if VM.backup_pid(m)
      return "it is paused (a pause-mode backup?)" if (VM.api(m.path("fc.sock"), "GET", "/")&.dig("state") rescue nil) == "Paused"
      need = m.config["memory_mb"].to_i * 1024**2 + MARGIN
      free = Backup.free_bytes(m.dir)
      if free < need
        return "no room for its memory: #{m.config['memory_mb']}MB plus a margin is needed in #{m.dir}, #{Backup.gb(free)} is free"
      end
      ready = begin
        Agent.snapshot_ready?(m)
      rescue Error => e
        return "its agent isn't answering (#{e.message})"
      end
      unless ready
        return "its release was built before flk could suspend (the agent in it can't set the clock afterwards): " \
               "deploy the app once more (flk deploy), then suspend"
      end
      nil
    end

    # Pause, write state and memory, and leave the guest paused. On any
    # failure the guest runs again, nothing is left, and Error is raised.
    def write!(m)
      drop!(m) # what a failed suspend left (no meta.json: it never counted)
      FileUtils.mkdir_p(dir(m), mode: 0o700)
      sock = m.path("fc.sock")
      VM.api(sock, "PATCH", "/vm", { "state" => "Paused" })
      begin
        VM.api(sock, "PUT", "/snapshot/create", { "snapshot_type" => "Full", "snapshot_path" => state(m), "mem_file_path" => mem(m) },
               timeout: 600)
        File.chmod(0o600, state(m), mem(m))
      rescue StandardError => e
        (VM.api(sock, "PATCH", "/vm", { "state" => "Resumed" }) rescue nil)
        drop!(m)
        raise Error, "writing the snapshot failed, the machine runs on: #{e.message}"
      end
    end

    # The process is gone: dig the holes, record what the snapshot
    # depends on, and make it count.
    def seal!(m)
      system("fallocate", "--dig-holes", mem(m), err: File::NULL) if Util.which("fallocate")
      Util.write_json(meta_path(m), facts(m).merge("at" => Util.now, "memory_mb" => m.config["memory_mb"]), mode: 0o600)
    end

    # { at, bytes (on disk), apparent_bytes, fits, why } for JSON; nil
    # when m has no snapshot.
    def info(m)
      was = meta(m) or return nil
      why = unfit(m)
      st = (File.stat(mem(m)) rescue nil)
      { "at" => was["at"], "bytes" => st ? st.blocks * 512 : nil, "apparent_bytes" => st&.size, "fits" => why.nil?, "why" => why }
    end

    def drop!(m) = FileUtils.rm_rf(dir(m))
  end
end
