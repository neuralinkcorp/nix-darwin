{ config, lib, pkgs, ... }:

let
  user = "test-launchd-user";

  fooLookup = "MAINPID=$(launchctl list 'org.nixos.foo'";
  fooUnload = "launchctl unload '/Library/LaunchDaemons/org.nixos.foo.plist' || true";

  checkPreUnload = name: { lookup, wait, unload }: ''
    echo "checking preUnload of ${name} in /activate" >&2
    block=$(preUnloadBlock ${lib.escapeShellArg lookup} ${lib.escapeShellArg unload})
    assertInOrder "$block" ${lib.escapeShellArgs [ lookup "-${name}-pre-unload || true" wait unload ]}
  '';
in

{
  system.primaryUser = user;

  launchd.daemons.foo = {
    command = "foo";
    preUnload = ''kill -USR1 "$MAINPID"'';
    serviceConfig.ExitTimeOut = 10;
  };
  launchd.agents.bar = {
    command = "bar";
    preUnload = "echo bar";
  };
  launchd.user.agents.baz = {
    command = "baz";
    preUnload = "echo baz";
    serviceConfig.ExitTimeOut = 0;
  };
  launchd.daemons.plain.command = "plain";

  test = ''
    preUnloadBlock() {
      awk -v start="$1" -v end="$2" 'index($0, start) { on = 1 } on { print } on && index($0, end) { exit }' ${config.out}/activate
    }

    assertInOrder() {
      block=$1
      shift
      prev=0
      for needle in "$@"; do
        line=$(printf '%s\n' "$block" | grep -nF -- "$needle" | head -n 1 | cut -d: -f1)
        if [ -z "$line" ] || [ "$line" -le "$prev" ]; then
          echo "expected after line $prev: $needle" >&2
          return 1
        fi
        prev=$line
      done
      if [ "$(printf '%s\n' "$block" | grep -c 'launchctl unload')" != 1 ]; then
        echo "another unload between lookup and unload" >&2
        return 1
      fi
    }

    ${checkPreUnload "foo" {
      lookup = fooLookup;
      wait = ''while kill -0 "$MAINPID" 2>/dev/null && [ "$waited" -lt 10 ]; do'';
      unload = fooUnload;
    }}
    ${checkPreUnload "bar" {
      lookup = "MAINPID=$(launchctl list 'org.nixos.bar'";
      wait = ''while kill -0 "$MAINPID" 2>/dev/null && [ "$waited" -lt 20 ]; do'';
      unload = "launchctl unload '/Library/LaunchAgents/org.nixos.bar.plist' || true";
    }}
    ${checkPreUnload "baz" {
      lookup = "MAINPID=$(launchctl asuser \"$(id -u -- ${user})\" sudo --user=${user} -- launchctl list 'org.nixos.baz'";
      wait = ''while kill -0 "$MAINPID" 2>/dev/null; do'';
      unload = "sudo --user=${user} -- launchctl unload ~${user}/Library/LaunchAgents/org.nixos.baz.plist || true";
    }}

    echo "checking a service without preUnload in /activate" >&2
    if grep -F -e "launchctl list 'org.nixos.plain'" -e "plain-pre-unload" ${config.out}/activate; then
      exit 1
    fi
    grep -B 1 -F "launchctl unload '/Library/LaunchDaemons/org.nixos.plain.plist'" ${config.out}/activate \
      | head -n 1 | grep -F 'echo "reloading service'

    work=$(mktemp -d)
    mkdir "$work/bin"
    cat > "$work/bin/launchctl" <<'EOF'
    #!${pkgs.runtimeShell}
    case "$1" in
      list)
        [ -n "$FAKE_PID" ] || { echo "Could not find service \"$2\" in domain for system" >&2; exit 113; }
        printf '{\n\t"Label" = "%s";\n\t"PID" = %s;\n};\n' "$2" "$FAKE_PID"
        ;;
      unload)
        if [ -n "$FAKE_PID" ] && kill -0 "$FAKE_PID" 2>/dev/null; then echo alive; else echo gone; fi > "$FAKE_STATE"
        ;;
    esac
    EOF
    chmod +x "$work/bin/launchctl"
    preUnloadBlock ${lib.escapeShellArg fooLookup} ${lib.escapeShellArg fooUnload} > "$work/snippet.sh"

    echo "checking the daemon snippet stops it before unload" >&2
    ${pkgs.runtimeShell} -c 'trap "sleep 2; exit 0" USR1; touch "$1/ready"; while :; do sleep 0.1; done' - "$work" &
    pid=$!
    while [ ! -e "$work/ready" ]; do sleep 0.1; done
    PATH="$work/bin:$PATH" FAKE_PID=$pid FAKE_STATE="$work/state" ${pkgs.runtimeShell} -e -o pipefail "$work/snippet.sh"
    kill -9 "$pid" 2>/dev/null || true
    [ "$(cat "$work/state")" = gone ]

    echo "checking the daemon snippet reaches unload when it isn't loaded" >&2
    rm "$work/state"
    PATH="$work/bin:$PATH" FAKE_PID= FAKE_STATE="$work/state" ${pkgs.runtimeShell} -e -o pipefail "$work/snippet.sh"
    [ "$(cat "$work/state")" = gone ]
  '';
}
