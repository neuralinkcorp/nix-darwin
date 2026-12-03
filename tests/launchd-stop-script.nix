{ config, lib, pkgs, ... }:

let
  runJob = import ./run-launchd-job.nix { inherit lib pkgs; };

  service = pkgs.writeShellScript "signal-recorder" ''
    trap 'touch "$1-term"' TERM
    trap 'touch "$1-quit"; exit 7' QUIT
    echo $$ > "$1-pid"
    while :; do sleep 0.1; done
  '';
in
{
  launchd.daemons.drain = {
    command = "${service} drain";
    stopScript = ''kill -QUIT "$MAINPID"'';
  };
  launchd.daemons.stuck = {
    command = "${service} stuck";
    stopScript = ":";
    serviceConfig.ExitTimeOut = 1;
  };
  launchd.daemons.plain.command = "${service} plain";

  test = ''
    # Like launchd, run each job in its own process group and signal the group.
    # Leftover processes must not inherit the build log, or a failure hangs.
    start() {
      set -m
      "''${@:2}" > "$1-log" 2>&1 & job=$!
      set +m
      for _ in $(seq 50); do [ -e "$1-pid" ] && return; sleep 0.1; done
      return 1
    }
    gone() {
      for _ in $(seq 50); do kill -0 "$1" 2>/dev/null || return 0; sleep 0.1; done
      return 1
    }

    echo "checking stopScript replaces launchd's SIGTERM" >&2
    start drain ${runJob config.launchd.daemons.drain}
    kill -TERM -- -"$job"
    gone "$job"
    status=0; wait "$job" || status=$?
    [ "$status" = 7 ]
    [ -e drain-quit ]
    [ ! -e drain-term ]
    [ ! -s drain-log ]

    echo "checking the service is killed after ExitTimeOut when launchd kills the job" >&2
    start stuck ${runJob config.launchd.daemons.stuck}
    kill -TERM -- -"$job"
    sleep 0.5
    kill -KILL "$job"
    wait "$job" || :
    gone "$(cat stuck-pid)"

    echo "checking services without stopScript exec their command" >&2
    grep -F '<string>/bin/wait4path /nix/store &amp;&amp; exec ${service} plain</string>' \
      ${config.out}/Library/LaunchDaemons/org.nixos.plain.plist
  '';
}
