# Volumes, builds and images without a machine: external volumes, volumes
# from a directory, failed builds and their logs, the image's user,
# images prune. No VMs, no root.
TIER=fast

setup_file() {
  stage_app hello
  flk launch --no-deploy
}

teardown_file() { destroy_app; }

# A deploy that can't place its machines fails before the (slow) build and
# records no release, so the next deploy doesn't inherit an empty vN.
test_deploy_checks_volumes_before_building() {
  stage_app hello own
  trap destroy_app EXIT
  toml_append '[[mounts]]' '  source = "data"' '  destination = "/data"'
  flk launch --no-deploy >/dev/null
  local out
  out=$(cd "$WORK" && "$FLK_BIN" -a "$APP" deploy 2>&1) && fail "deployed without the volume [[mounts]] needs"
  assert_contains "$out" "not enough free volumes for [[mounts]] source 'data'"
  assert_contains "$out" "flk volumes create data --size 1"
  [[ $out != *"==> Building"* && $out != *"==> Release"* ]] || fail "started building before checking volumes"
  assert_eq "[]" "$(flk releases --json | tr -d ' \n')" "releases after the failed deploy"
  [[ -z $(ls "$FLK_HOME/apps/$APP/images" 2>/dev/null) ]] || fail "left an image behind"
}

# Ubuntu/Debian podman has no search registries: FROM ruby:3.3 fails to
# resolve. doctor warns, and deploy turns podman's error into the fix.
no_registries() { CONTAINERS_REGISTRIES_CONF=/dev/null "$@"; }

test_short_image_names_explained() {
  command -v podman >/dev/null && [[ ${FLK_ENGINE:-podman} == podman ]] || skip_test "podman only"
  no_registries podman info --format '{{json .Registries}}' | grep -q '"search"' &&
    skip_test "can't hide this host's search registries (drop-in dir?)"
  assert_contains "$(no_registries "$FLK_BIN" doctor --json)" "can't resolve short image names" "doctor warning"

  stage_app hello own
  trap destroy_app EXIT
  echo 'FROM ruby:3.3' >"$APP_DIR/Dockerfile"
  flk launch --no-deploy >/dev/null
  local out
  out=$(cd "$APP_DIR" && no_registries "$FLK_BIN" deploy 2>&1) && fail "deploy resolved ruby:3.3 without registries"
  assert_contains "$out" 'short image name "ruby:3.3"'
  assert_contains "$out" "registries.conf.d/50-flk-docker-io.conf"
  assert_contains "$out" "FROM docker.io/library/ruby:3.3"
  assert_eq "[]" "$(flk releases --json | tr -d ' \n')" "no release from the failed build"
}

# Volumes outside flk's state dir: created with --path, filled --from-dir,
# or imported. flk never deletes their files unless told to.
test_external_volumes() {
  local d; d=$(mktemp -d "$WORK/vols.XXXX")
  flk volumes create ext --size 1 --path "$d/ext.ext4" >/dev/null
  [[ -f $d/ext.ext4 ]] || fail "--path didn't create the file"
  assert_contains "$(flk volumes list)" "$d/ext.ext4" "volumes list shows the external file"
  assert_eq true "$(flk volumes list --json | json_get 0.external)" "external flag"

  local out
  touch "$d/other.ext4"
  out=$(flk volumes create ext2 --path "$d/other.ext4" 2>&1) && fail "overwrote an existing file"
  assert_contains "$out" "already exists"
  out=$(flk volumes import again --path "$d/ext.ext4" 2>&1) && fail "registered one file twice"
  assert_contains "$out" "is already volume"
  out=$(flk volumes create inroot --path "$FLK_HOME/x.ext4" 2>&1) && fail "accepted a --path inside FLK_HOME"
  assert_contains "$out" "inside flk's state dir"

  out=$(flk volumes destroy ext)
  assert_contains "$out" "file kept at $d/ext.ext4"
  [[ -f $d/ext.ext4 ]] || fail "destroy deleted an external file"

  flk volumes import ext --path "$d/ext.ext4" >/dev/null
  assert_eq 1 "$(flk volumes list --json | json_get 0.size_gb)" "imported size"
  flk volumes destroy ext --delete-data >/dev/null
  [[ ! -e $d/ext.ext4 ]] || fail "--delete-data kept the file"

  head -c 1M /dev/zero >"$d/junk.img"
  out=$(flk volumes import junk --path "$d/junk.img" 2>&1) && fail "imported a non-ext4 file"
  assert_contains "$out" "isn't an ext4 image"
}

test_volume_from_dir() {
  local d; d=$(mktemp -d "$WORK/fromdir.XXXX")
  mkdir -p "$d/src/world" && echo level >"$d/src/world/level.dat"
  flk volumes create seeded --size 1 --path "$d/seeded.ext4" --from-dir "$d/src" >/dev/null
  debugfs -R "cat /world/level.dat" "$d/seeded.ext4" 2>/dev/null | grep -q level || fail "level.dat not in the volume"
  flk volumes destroy seeded --delete-data >/dev/null
  truncate -s 2G "$d/src/big" # sparse: 2GB to du -b, nothing on disk
  local out
  out=$(flk volumes create toobig --size 1 --from-dir "$d/src" 2>&1) && fail "filled a 1GB volume from 2GB"
  assert_contains "$out" "too much for a 1GB volume"
}

# flk machine extend on a stopped machine's root disk: grows the file and
# the filesystem, keeps its files, never shrinks. No VM: a made-up machine.
test_machine_extend_grows_the_root_disk() {
  local d="$FLK_HOME/apps/$APP/machines/fakeroot" out
  mkdir -p "$d" "$WORK/root-$RUN_ID"
  echo kept >"$WORK/root-$RUN_ID/installed"
  printf '{"id":"fakeroot","name":"fakeroot","tap_index":98,"created_at":"2000-01-01T00:00:00Z","config":{"mounts":[]}}' >"$d/machine.json"
  truncate -s 16M "$d/rootfs.ext4"
  PATH=$PATH:/sbin:/usr/sbin mkfs.ext4 -q -F -d "$WORK/root-$RUN_ID" "$d/rootfs.ext4" 2>/dev/null
  assert_eq 16 "$(flk machine list --json | json_get 0.root_disk_mb)" "root_disk_mb"
  out=$(flk machine extend 2>&1) && fail "extended without an ID"
  assert_contains "$out" "usage: flk machine extend ID"
  out=$(flk machine extend fakeroot 2>&1) && fail "extended without --size"
  assert_contains "$out" "--size GB is required"
  out=$(flk machine extend fakeroot --size 1) || fail "extend failed: $out"
  assert_contains "$out" "root disk 0GB -> 1GB"
  assert_contains "$out" "rootfs_extra_mb"
  assert_contains "$out" "Next: flk machine start fakeroot"
  assert_eq $((1024 ** 3)) "$(stat -c %s "$d/rootfs.ext4")" "image size"
  assert_eq 1024 "$(flk machine list --json | json_get 0.root_disk_mb)" "root_disk_mb after"
  assert_eq $((1024 ** 3 / 4096)) "$(PATH=$PATH:/sbin:/usr/sbin dumpe2fs -h "$d/rootfs.ext4" 2>/dev/null | awk '/^Block count:/ {print $3 * 1}')" "filesystem blocks (4K)"
  assert_eq kept "$(PATH=$PATH:/sbin:/usr/sbin debugfs -R 'cat /installed' "$d/rootfs.ext4" 2>/dev/null)" "files kept"
  out=$(flk machine extend fakeroot --size 1 2>&1) && fail "extended to the size it has"
  assert_contains "$out" "it only grows (--size 2 or more)"
  rm -rf "$d"
}

# A volume whose file lives outside flk's state dir is external even
# without the flag (hand-edited volumes.json): destroy must not delete it.
test_hand_edited_volume_path_is_external() {
  local d; d=$(mktemp -d "$WORK/hand.XXXX")
  flk volumes create hand --size 1 >/dev/null
  local vj="$FLK_HOME/apps/$APP/volumes.json"
  local old; old=$(json_get 0.path <"$vj")
  mv "$old" "$d/hand.ext4"
  ruby -rjson -e 'v = JSON.parse(File.read(ARGV[0])); v[0]["path"] = ARGV[1]; File.write(ARGV[0], JSON.generate(v))' "$vj" "$d/hand.ext4"
  assert_contains "$(flk volumes destroy hand)" "file kept at $d/hand.ext4"
  [[ -f $d/hand.ext4 ]] || fail "deleted a hand-placed volume file"
}

# G13: a build that fails says, last, that no machine changed, and logs it.
test_failed_build_says_machines_unchanged() {
  stage_app hello build
  trap destroy_app EXIT
  printf 'FROM scratch\nRUN false\n' >"$APP_DIR/Dockerfile" # no shell: fails at once, no pull
  flk launch --no-deploy >/dev/null
  local out
  out=$(flk deploy 2>&1) && fail "a broken Dockerfile deployed"
  assert_contains "$(tail -n 2 <<<"$out" | head -n 1)" "Error: build failed; machines unchanged (no machines yet)" "error is the last thing said"
  assert_contains "$(tail -n 1 <<<"$out")" "Next: flk deploy (after fixing the build)" "then the next step"
  assert_contains "$out" 'failed at STEP 2/3 (RUN false): exit status 1' "the failing step, short"
  assert_contains "$out" "Build log: " "where the whole output is"
  local ev; ev=$(flk events --json | grep -F '"deploy.failed"' | tail -n 1)
  assert_contains "$(json_get detail <<<"$ev")" "build failed; machines unchanged (no machines yet): " "deploy.failed event"
  assert_eq 1 "$(json_get detail <<<"$ev" | wc -l)" "detail is one line"
  assert_eq "[]" "$(flk releases --json | tr -d ' \n')" "no release from the failed build"
}

# valheim BUGS #2: the cause of a failed build was 40 lines up and then
# gone. The build's own error line is shown just above flk's, it's in the
# event, and the whole output is kept.
test_failed_build_shows_its_error_and_keeps_a_log() {
  command -v podman >/dev/null && [[ ${FLK_ENGINE:-podman} == podman ]] || skip_test "podman only"
  podman image exists docker.io/library/alpine:3.20 || skip_test "needs docker.io/library/alpine:3.20 pulled"
  stage_app hello buildlog
  trap destroy_app EXIT
  printf 'FROM docker.io/library/alpine:3.20\nRUN for i in $(seq 50); do echo noise $i; done; echo "ERROR: pin is stale" >&2; exit 1\n' \
    >"$APP_DIR/Dockerfile"
  flk launch --no-deploy >/dev/null
  local out
  out=$(flk deploy 2>&1) && fail "a failing build deployed"
  assert_contains "$(tail -n 8 <<<"$out")" "ERROR: pin is stale" "the build's error, near the end"
  assert_contains "$(tail -n 8 <<<"$out")" "The build said:" "labelled"
  local ev log; ev=$(flk events --json | grep -F '"deploy.failed"' | tail -n 1)
  assert_contains "$(json_get detail <<<"$ev")" "ERROR: pin is stale" "the cause in the event"
  log=$(json_get log <<<"$ev")
  [[ $log == */builds/v1-failed-*.log && -f $log ]] || fail "event's log isn't a kept failed-build log: $log"
  assert_eq 50 "$(grep -c '^noise' "$log")" "the whole output in the log"
  assert_contains "$out" "Build log: $log" "the error names the same file"
  # lazyflk reads it through the CLI: no release yet, only the failed build
  assert_eq 50 "$(flk releases log | grep -c '^noise')" "releases log: the newest build, a failed one"
  assert_eq 50 "$(flk releases log --failed v1 | grep -c '^noise')" "releases log --failed v1"
  assert_eq 50 "$(flk releases log "$(basename "$log")" | grep -c '^noise')" "releases log FILE (the event's)"
  out=$(flk releases log v2 2>&1) && fail "releases log of a release that doesn't exist passed"
  assert_contains "$out" "Error: no build log of v2"
}

test_explain_failure_reads_the_failing_step() {
  local got; got=$(ruby -I"$FLK_SRC/lib" -rflk -e '
    out = ["[1/2] STEP 1/2: FROM steamcmd AS steam", "error: an earlier warning", "[1/2] STEP 2/2: RUN for try in 1 2 3; do steamcmd +app_update 896660 validate; done && check-the-pin",
           "Update state (0x61) downloading", "ERROR: Steam served build 25909431 but flk.toml pins 25730807", "",
           "Error: building at STEP \"RUN for try in 1 2 3; do steamcmd +app_update 896660 validate; done && check-the-pin\": while running runtime: exit status 1"].join("\n")
    said, step = Flk::Image.explain_failure(out, "fallback")
    puts said, step')
  assert_eq "ERROR: Steam served build 25909431 but flk.toml pins 25730807
failed at STEP 2/2 (RUN for try in 1 2 3; do steamcmd +app_update 896660 validat…): exit status 1" "$got" "explain_failure"
  got=$(ruby -I"$FLK_SRC/lib" -rflk -e 'said, step = Flk::Image.explain_failure("line 1\nflk: not enough space to build the rootfs in /x\n", "converting failed"); puts said, step')
  assert_eq "flk: not enough space to build the rootfs in /x
converting failed" "$got" "a step without podman's markers"
}

test_failed_build_logs_are_capped() {
  local d="$WORK/buildlogs-$RUN_ID"; mkdir -p "$d/builds"
  for t in 20261101T000000000Z 20261102T000000000Z 20261103T000000000Z 20261104T000000000Z 20261105T000000000Z; do
    touch "$d/builds/v4-failed-$t.log"
  done
  touch "$d/builds/v3.log"
  ruby -I"$FLK_SRC/lib" -rflk -e 'Flk::Image.prune_failed_logs(Struct.new(:dir).new(ARGV[0]))' "$d"
  assert_eq "v3.log v4-failed-20261103T000000000Z.log v4-failed-20261104T000000000Z.log v4-failed-20261105T000000000Z.log" \
    "$(cd "$d/builds" && echo *)" "the 3 newest failed logs (and release logs) kept"
}

test_build_hint_for_taken_ids() {
  local h; h=$(ruby -I"$FLK_SRC/lib" -rflk -e 'puts Flk::Image.build_hint(ARGV[0])' "groupadd: GID '1000' already exists")
  assert_contains "$h" "ubuntu:23.04 and later ship user \`ubuntu\` as 1000:1000"
  assert_eq "" "$(ruby -I"$FLK_SRC/lib" -rflk -e 'print Flk::Image.build_hint("all good")')" "no hint otherwise"
}

# G14: volumes create --owner sets the root's owner; without it the root
# waits for the image's mount point (owner_from_image).
test_volume_create_owner() {
  local d; d=$(mktemp -d "$WORK/owner.XXXX")
  flk volumes create owned --size 1 --path "$d/owned.ext4" --owner 1234:2345 >/dev/null
  assert_contains "$(debugfs -R "stat /" "$d/owned.ext4" 2>/dev/null)" "User:  1234   Group:  2345" "root owner"
  local v; v=$(flk volumes list --json | ruby -rjson -e 'puts JSON.generate(JSON.parse($stdin.read).find { _1["name"] == "owned" })')
  assert_eq null "$(json_get owner_from_image <<<"$v")" "--owner: nothing left to do"
  flk volumes destroy owned --delete-data >/dev/null
  flk volumes create plain --size 1 --path "$d/plain.ext4" --owner 77 >/dev/null
  assert_contains "$(debugfs -R "stat /" "$d/plain.ext4" 2>/dev/null)" "User:    77   Group:    77" "GID defaults to UID"
  flk volumes destroy plain --delete-data >/dev/null
  flk volumes create fresh --size 1 --path "$d/fresh.ext4" >/dev/null
  v=$(flk volumes list --json | ruby -rjson -e 'puts JSON.generate(JSON.parse($stdin.read).find { _1["name"] == "fresh" })')
  assert_eq true "$(json_get owner_from_image <<<"$v")" "no --owner: owner from the image later"
  flk volumes destroy fresh --delete-data >/dev/null
  assert_fails flk volumes create bad --owner developer
}

# valheim BUGS #4: who a release's app runs as, read from its rootfs the
# way /flk/init does (names from the image's /etc/passwd and /etc/group).
test_image_user_from_the_rootfs() {
  local d="$WORK/imguser-$RUN_ID"; mkdir -p "$d/root/flk" "$d/root/etc"
  printf 'root:x:0:0::/root:/bin/sh\nubuntu:x:1000:1000::/home/ubuntu:/bin/sh\n' >"$d/root/etc/passwd"
  printf 'root:x:0:\nstaff:x:50:\nubuntu:x:1000:\n' >"$d/root/etc/group"
  local u got
  for u in "" ubuntu ubuntu:staff 1234 1000 ghost ubuntu:nogroup; do
    printf '%s' "$u" >"$d/root/flk/user"
    rm -f "$d/img"; truncate -s 8M "$d/img"; mkfs.ext4 -q -F -d "$d/root" "$d/img" 2>/dev/null || PATH=$PATH:/sbin mkfs.ext4 -q -F -d "$d/root" "$d/img"
    got+="$u=$(ruby -I"$FLK_SRC/lib" -rflk -e 'u = Flk::ImageReport.user(ARGV[0]); print "#{u[:uid].inspect}:#{u[:gid].inspect}:#{u[:root]}"' "$d/img") "
  done
  assert_eq "=0:0:true ubuntu=1000:1000:false ubuntu:staff=1000:50:false 1234=1234:1234:false 1000=1000:1000:false ghost=nil:nil:false ubuntu:nogroup=nil:nil:false " \
    "$got" "ImageReport.user"
}

# mud BUGS #5: flk images prune removes only what flk doesn't keep. A fake
# engine stands in (the host's real store is left alone): one destroyed
# app's tags and a dangling image go; nothing else is touched.
test_images_prune() {
  local bin="$WORK/fakeeng-$RUN_ID" gone="flk.local/flkt-gone-$RUN_ID"
  mkdir -p "$bin"
  cat >"$bin/podman" <<SH
#!/bin/sh
echo "\$*" >>"$bin/calls"
case "\$*" in
  "images --format {{.Tag}} $gone") printf 'v1\nv2\n' ;;
  "images --format {{.Repository}}") echo "$gone" ;;
  "images --format {{.Repository}} {{.Tag}}") printf '%s v1\n%s v2\n' "$gone" "$gone" ;;
  "images -q --filter dangling=true") echo abc123 ;;
  "images -q --filter dangling=true --filter label=flk.app=flkt-old") printf 'd1\nd2\n' ;;
  "image inspect"*) echo '[{"Id":"sha256:abc123","Size":5368709120,"RootFS":{"Layers":["sha256:l1"]}}]' ;;
esac
exit 0
SH
  chmod +x "$bin/podman"
  local out
  out=$(FLK_ENGINE="$bin/podman" flk images prune --dry-run 2>&1) || fail "dry run failed: $out"
  assert_contains "$out" "Would remove 2 image tags:"
  assert_contains "$out" "$gone:v1"
  assert_contains "$out" "Would remove 1 dangling image"
  assert_contains "$out" "Would free about 5.0GB at most (shared layers counted) in podman's store"
  # lazyflk: the same as JSON, with bytes
  out=$(FLK_ENGINE="$bin/podman" flk images prune --dry-run --json) || fail "dry run --json failed: $out"
  assert_eq "true 2 5368709120 sizes abc123 true" \
    "$(json_get dry_run <<<"$out") $(json_get tags <<<"$out" | ruby -rjson -e 'puts JSON.parse($stdin.read).size') $(json_get bytes <<<"$out") $(json_get estimate <<<"$out") $(json_get images.0.id <<<"$out") $(json_get images.0.dangling <<<"$out")"
  grep -qE '^(rmi|image prune)' "$bin/calls" && fail "the dry run removed something: $(cat "$bin/calls")"
  out=$(FLK_ENGINE="$bin/podman" flk images prune 2>&1) || fail "prune failed: $out"
  assert_eq "rmi $gone:v1
rmi $gone:v2
image prune -f" "$(grep -E '^(rmi|image prune)' "$bin/calls")" "what it removed"
  # a deploy's own leftovers: only the untagged images with the app's label
  : >"$bin/calls"
  assert_eq 2 "$(FLK_ENGINE="$bin/podman" ruby -I"$FLK_SRC/lib" -rflk -e 'puts Flk::Image.prune_app_dangling!("flkt-old").first')" "removed"
  assert_eq "rmi d1
rmi d2" "$(grep -E '^(rmi|image prune)' "$bin/calls")" "only that app's untagged images"
}

# flk build: can init switch to the image's USER? Read from the rootfs as
# /flk/init would try it: util-linux setpriv, coreutils chroot, or neither
# (busybox applets know neither flag); the static init always can.
test_image_user_switch() {
  local d="$WORK/imgswitch-$RUN_ID" got="" c
  for c in setpriv chroot busybox busybox+agent static root; do
    rm -rf "$d"; mkdir -p "$d/root/flk" "$d/root/etc" "$d/root/bin" "$d/root/usr/bin"
    printf 'app:x:1100:1100::/home/app:/bin/sh\n' >"$d/root/etc/passwd"
    printf app >"$d/root/flk/user"
    [[ $c == root ]] && printf '' >"$d/root/flk/user"
    [[ $c == static ]] || printf 'stand-in shell\n' >"$d/root/bin/sh"
    [[ $c == busybox+agent ]] && printf 'agent\n' >"$d/root/flk/agent"
    printf 'busybox\n' >"$d/root/bin/busybox"
    ln -s /bin/busybox "$d/root/usr/bin/setpriv"; ln -s /bin/busybox "$d/root/usr/bin/chroot"
    case $c in
      setpriv) rm "$d/root/usr/bin/setpriv"; printf 'usage: setpriv --reuid UID\n' >"$d/root/usr/bin/setpriv" ;;
      chroot) rm "$d/root/usr/bin/chroot"; printf 'usage: chroot --userspec=USER:GROUP\n' >"$d/root/usr/bin/chroot" ;;
    esac
    truncate -s 8M "$d/img"; mkfs.ext4 -q -F -d "$d/root" "$d/img" 2>/dev/null || PATH=$PATH:/sbin mkfs.ext4 -q -F -d "$d/root" "$d/img"
    got+="$c=$(ruby -I"$FLK_SRC/lib" -rflk -e 'i = ARGV[0]; s = Flk::VolFS.stat(i, "/bin/sh").nil?
      print Flk::ImageReport.switch(i, Flk::ImageReport.user(i), s).inspect' "$d/img") "
  done
  assert_eq 'setpriv="setpriv" chroot="chroot" busybox="none" busybox+agent="agent" static="agent" root=nil ' \
    "$got" "ImageReport.switch"
}

# flk doctor every few minutes was a CPU blip on mud: `podman info` (0.6s)
# is asked once and its answer kept until podman or a registries file
# changes; destroyed apps' images come from one listing.
test_doctor_asks_podman_little() {
  local d="$WORK/fakepodman-$RUN_ID" got; mkdir -p "$d/home"
  cat >"$d/podman" <<SH
#!/bin/sh
echo "\$1" >>"$d/calls"
case \$1 in
  info) cat "$d/registries" ;;
  images) printf 'flk.local/flkt-gone-a v1\nflk.local/flkt-gone-a v2\nflk.local/flkt-gone-b build\ndocker.io/library/alpine 3.20\n' ;;
esac
SH
  chmod +x "$d/podman"; echo '{"search":["docker.io"]}' >"$d/registries"; echo x >"$d/conf"
  ask() { FLK_HOME="$d/home" FLK_ENGINE="$d/podman" CONTAINERS_REGISTRIES_CONF="$d/conf" ruby -I"$FLK_SRC/lib" -rflk -e "$1"; }
  got=$(ask 'puts [Flk::Image.short_names_resolve?, Flk::Image.short_names_resolve?, Flk::Image.orphan_repos.join(",")].join(" ")')
  assert_eq "true true flkt-gone-a" "$got"
  assert_eq "true" "$(ask 'puts Flk::Image.short_names_resolve?')" "from the kept answer"
  assert_eq "1 1" "$(grep -c info "$d/calls") $(grep -c images "$d/calls")" "podman info once, one image listing"
  echo '{"search":[]}' >"$d/registries"; echo changed-and-longer >"$d/conf"
  assert_eq "false" "$(ask 'puts Flk::Image.short_names_resolve?')" "asked again when a registries file changed"
  assert_eq 2 "$(grep -c info "$d/calls")"
}
