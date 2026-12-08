module Flk
  # The commands flk needs on a host and the package that brings each, per
  # package manager: share/packages.tsv, the one list flk-sanity.sh and
  # setup-host.sh read too.
  module Packages
    FILE = File.join(SHARE, "packages.tsv")
    MANAGERS = %w[apt pacman dnf].freeze

    module_function

    # [{ "command", "apt", "pacman", "dnf", "need", "for" }]
    def all(file = ENV["FLK_PACKAGES_TSV"] || FILE)
      File.readlines(file, chomp: true).reject { _1.empty? || _1.start_with?("#") }.map do |l|
        cmd, apt, pacman, dnf, need, what = l.split("\t")
        { "command" => cmd, "apt" => apt, "pacman" => pacman, "dnf" => dnf, "need" => need, "for" => what }
      end
    end

    # apt, pacman or dnf, from /etc/os-release; nil elsewhere.
    def manager(os_release = (File.read("/etc/os-release") rescue ""))
      ids = os_release.scan(/^ID(?:_LIKE)?=(.*)$/).flatten.flat_map { _1.delete('"').split }
      return "apt" if ids.intersect?(%w[debian ubuntu])
      return "pacman" if ids.include?("arch")
      "dnf" if ids.intersect?(%w[fedora rhel])
    end

    # The package that brings a command here (the command's own name when
    # the list doesn't have it, or the distro is none we know).
    def package_for(command, mgr = manager)
      row = all.find { _1["command"] == command }
      (row && row[mgr || "apt"]) || command
    end

    def install_command(packages, mgr = manager)
      list = packages.uniq.join(" ")
      case mgr
      when "apt" then Util.root_cmd("apt install -y #{list}")
      when "pacman" then Util.root_cmd("pacman -S --needed #{list}")
      when "dnf" then Util.root_cmd("dnf install -y #{list}")
      else "install: #{list}"
      end
    end

    # "install tmux" for one command: what doctor shows as the fix.
    def hint(command) = install_command([package_for(command)])
  end
end
