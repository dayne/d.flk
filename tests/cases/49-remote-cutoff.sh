# A deploy sent to another host whose flk here is killed part-way
# (../spaceengineers.flk BUGS.flk.md #3 asked what happens). During the
# build it stops there too, build and all, with machines unchanged; during
# the roll it stops where it is and says so in an event. Same stand-in
# peer as 48-remote.sh.
TIER=vm

R="$WORK/cutoff-$RUN_ID"
export FLK_FAKE_PEERS="$R/peers" FLK_SSH="$TESTS/lib/fake-ssh"

here() { (cd "$APP_DIR" && unset FLK_HOST && FLK_HOME="$R/here-home" FLK_HOST_CONFIG="$R/here-host.toml" "$FLK_BIN" "$@"); }
# the same in the background, as one process to signal: sets BG; its output is in $R/out.log
here_bg() {
  (cd "$APP_DIR" && unset FLK_HOST && FLK_HOME="$R/here-home" FLK_HOST_CONFIG="$R/here-host.toml" exec "$FLK_BIN" "$@") </dev/null >"$R/out.log" 2>&1 &
  BG=$!
}
said() { grep -q -- "$1" "$R/out.log"; }
cut_off() { kill -TERM "$BG"; wait "$BG" 2>/dev/null || true; }
# The peer's flk deploy of this app and its build (told by the directory
# and the tag, both this run's). Listed; signalled only when a test failed.
peer_deploys() {
  local p
  for p in $(pgrep -u "$(id -u)" -f -- 'flk (-a [^ ]+ )?deploy' || true); do
    [[ $(readlink "/proc/$p/cwd" 2>/dev/null) == "$FLK_HOME/src/$APP" ]] && echo "$p"
  done
  return 0
}
builds() { pgrep -u "$(id -u)" -f -- "build .*flk.local/$APP:" || true; }
nothing_left() { [[ -z $(peer_deploys)$(builds) ]]; }
# podman's working containers (a build stopped by a signal leaves its own
# mounted; flk prints the command and never removes them itself)
build_containers() { podman ps -a --external --format '{{.ID}} {{.Status}}' 2>/dev/null | awk 'tolower($0) ~ /storage/ { print $1 }' | sort; }
releases() { flk releases --json | ruby -rjson -e 'puts JSON.parse($stdin.read).size'; }

setup_file() {
  mkdir -p "$FLK_FAKE_PEERS" "$R/here-home" "$R/peer-home" "$R/bin"
  ln -s "$FLK_BIN" "$R/bin/flk"
  echo 'name = "here"' >"$R/here-host.toml"
  echo 'name = "peer1"' >"$R/peer-host.toml"
  cat >"$FLK_FAKE_PEERS/peer1.env" <<ENV
export FLK_HOME="$FLK_HOME" FLK_HOST_CONFIG="$R/peer-host.toml" PEER_HOME="$R/peer-home" PATH="$R/bin:$PATH"
ENV
  stage_app hello
  toml_append '[flk]' '  host = "peer1"'
  sed -i 's/^CMD.*/CMD ["sleep", "3600"]/' "$APP_DIR/Dockerfile"   # a machine that stays up
  here launch
}

teardown_file() {
  local left; left="$(peer_deploys) $(builds)"
  [[ -z ${left// /} ]] || kill $left 2>/dev/null || true
  destroy_app; rm -rf "$R"
}

test_cut_off_during_the_build_stops_the_build_there() {
  local pid; pid=$(flk machine list --json | json_get 0.pid)
  local had; had=$(build_containers)
  echo "RUN echo slow-step; sleep 120" >>"$APP_DIR/Dockerfile"
  here_bg deploy
  wait_until 60 said "slow-step" || fail "the build never reached its slow step: $(cat "$R/out.log")"
  [[ -n $(peer_deploys) && -n $(builds) ]] || fail "no deploy or build to be seen on the peer"
  cut_off
  wait_until 15 nothing_left || fail "15s after flk here was killed, on the peer: deploy '$(peer_deploys)' build '$(builds)'"
  assert_contains "$(cat "$R/out.log")" "build stopped; machines unchanged (still on v1)"
  # the stopped build's containers: removed here, unless another build is running (they'd look the same)
  local left; left=$(comm -13 <(echo "$had") <(build_containers))
  assert_contains "$(cat "$R/out.log")" "The interrupted build left"
  if [[ -n $left ]] && ! pgrep -u "$(id -u)" -f '^(\S*/)?podman build ' >/dev/null; then buildah rm $left >/dev/null 2>&1 || podman rm --force --storage $left >/dev/null 2>&1 || true; fi
  assert_eq "$pid" "$(flk machine list --json | json_get 0.pid)" "the machine was never stopped"
  assert_eq 1 "$(releases)" "no release recorded"
  [[ ! -e $FLK_HOME/apps/$APP/images/v2.ext4 ]] || fail "the rootfs of the release that wasn't made is still there"
}

test_cut_off_during_the_roll_says_so() {
  sed -i '/slow-step/d' "$APP_DIR/Dockerfile"
  toml_append '' '[checks.never]' '  type = "tcp"' '  port = 9' '  grace_period = "60s"'
  here_bg deploy
  wait_until 90 said "check never" || fail "the roll never reached its check: $(cat "$R/out.log")"
  cut_off
  wait_until 15 nothing_left || fail "the deploy on the peer outlived flk here: $(peer_deploys)"
  local ev; ev=$(flk events --json -n 5)
  assert_contains "$ev" "deploy.failed"
  assert_contains "$ev" "interrupted during the roll (SIGTERM); machines left as they were: $(machine_id) running on v2"
  assert_contains "$(cat "$R/out.log")" "Interrupted during the roll"
  # nothing is put back, and the next deploy carries on from there
  assert_eq 2 "$(flk machine list --json | json_get 0.release)" "the machine stays where the roll left it"
  sed -i '/^\[checks.never\]/,$d' "$APP_DIR/flk.toml"
  here deploy >/dev/null 2>&1 || fail "the deploy after the interrupted one failed"
  assert_eq 3 "$(flk machine list --json | json_get 0.release)"
}
