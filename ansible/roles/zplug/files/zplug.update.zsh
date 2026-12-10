command -v zplug >/dev/null 2>&1 || return 0

# zplug updates plugins in parallel background jobs. In an interactive shell
# (MONITOR on by default) that makes zsh print "[N] PID" job-control
# notifications, which race with zplug's own \r-driven progress spinner and
# garble the output. Suppress those notifications for this call only.
#
# Also run it with group/other write masked off (see _zplug_run_umask_022 in
# 60-zplug-init.zsh): git creates any directory a plugin update adds under the
# caller's umask, and a world-writable one in fpath makes compaudit complain.
() {
  setopt local_options no_monitor
  _zplug_run_umask_022 zplug update
}
