#!/bin/bash
# Audited login shell. Interactive sessions are recorded by script(1) and every
# executed command is appended to /var/log/bastion/<session>.cmds so the audit
# list can report a command count and a recording path.
set -u
export SHELL=/bin/bash
LOG=/var/log/bastion
mkdir -p "$LOG" 2>/dev/null || true
AUDIT_ENABLED=$(cat /etc/bastion/audit_enabled 2>/dev/null || echo 1)

if [ "$AUDIT_ENABLED" != "1" ]; then
  exec /bin/bash -l "$@"
fi

sid="${USER}-$(date +%s)-$$"
export BASTION_SESSION_ID="$sid"
cmdfile="$LOG/$sid.cmds"
recfile="$LOG/$sid.typescript"
: > "$cmdfile"

log_cmd() {
  local c="$1"
  [ -z "$c" ] && return
  printf "%s|%s|%s\n" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$sid" "$c" >> "$cmdfile"
}

if [ $# -ge 2 ] && [ "$1" = "-c" ]; then
  log_cmd "$2"
  script -q -e -c "$2" "$recfile" </dev/null
  rc=$?
  echo "$sid|$USER|command|$(wc -l < "$cmdfile")" >> "$LOG/sessions.log"
  exit $rc
fi

rcfile=$(mktemp /tmp/bastion-rc.XXXXXX)
cat > "$rcfile" <<EOF
export HISTFILE="$LOG/$sid.history"
export HISTSIZE=10000
export HISTFILESIZE=10000
export PS1="\u@bastion:\w\$ "
__b_last=""
__b_log() {
  local last
  last=\$(HISTTIMEFORMAT= history 1 2>/dev/null | sed "s/^ *[0-9]* *//")
  [ -z "\$last" ] && return
  [ "\$last" = "\$__b_last" ] && return
  printf "%s|%s|%s\\n" "\$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$sid" "\$last" >> "$cmdfile"
  __b_last="\$last"
}
PROMPT_COMMAND=__b_log
EOF
script -q -e -c "/bin/bash --rcfile $rcfile -i" "$recfile"
rc=$?
echo "$sid|$USER|interactive|$(wc -l < "$cmdfile")" >> "$LOG/sessions.log"
rm -f "$rcfile"
exit $rc