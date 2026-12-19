#!/system/bin/sh

MODDIR="/data/adb/modules/storage.redirect.x"
LOGD_PID_FILE="$MODDIR/logs/.logd.pid"
FILE_MONITOR_PID_FILE="$MODDIR/logs/.file_monitor.pid"
CONFIG_EVENT_COLLECTOR_PID_FILE="$MODDIR/logs/.config_event_collector.pid"
PACKAGE_EVENT_COLLECTOR_PID_FILE="$MODDIR/logs/.package_event_collector.pid"

list_child_pids() {
  local parent_pid="$1"
  local children_file="/proc/$parent_pid/task/$parent_pid/children"
  local stat_file stat_line rest ppid pid_dir
  if [ -r "$children_file" ]; then
    cat /proc/"$parent_pid"/task/*/children 2>/dev/null
    return 0
  fi

  for stat_file in /proc/[0-9]*/stat; do
    [ -r "$stat_file" ] || continue
    read -r stat_line < "$stat_file" 2>/dev/null || continue
    rest="${stat_line##*) }"
    rest="${rest#* }"
    ppid="${rest%% *}"
    if [ "$ppid" = "$parent_pid" ]; then
      pid_dir="${stat_file%/stat}"
      echo "${pid_dir#/proc/}"
    fi
  done
}

collect_descendant_pids() {
  local parent_pid="$1"
  local child_pid
  for child_pid in $(list_child_pids "$parent_pid"); do
    [ -n "$child_pid" ] || continue
    echo "$child_pid"
    collect_descendant_pids "$child_pid"
  done
}

matches_process_cmdline() {
  local target_pid="$1"
  local expected="$2"
  [ -z "$expected" ] && return 0
  [ -r "/proc/$target_pid/cmdline" ] || return 1
  case "$(tr '\0' ' ' < "/proc/$target_pid/cmdline" 2>/dev/null)" in
    *"$expected"*) return 0 ;;
  esac
  return 1
}

stop_background_process() {
  local target_pid="$1"
  local descendants child_pid
  if [ -z "$target_pid" ] || ! kill -0 "$target_pid" 2>/dev/null; then
    return 0
  fi

  descendants=$(collect_descendant_pids "$target_pid")
  kill "$target_pid" 2>/dev/null
  for child_pid in $descendants; do
    kill "$child_pid" 2>/dev/null
  done
}

stop_collector_by_pid_file() {
  local pid_file="$1"
  local expected_cmdline="$2"
  local pid
  if [ ! -f "$pid_file" ]; then
    return 0
  fi

  pid=$(cat "$pid_file" 2>/dev/null)
  if [ -n "$pid" ] && matches_process_cmdline "$pid" "$expected_cmdline"; then
    stop_background_process "$pid"
  fi
  rm -f "$pid_file"
}

stop_collector_by_pid_file "$FILE_MONITOR_PID_FILE" "org.srx.monitor.MonitorServer"
stop_collector_by_pid_file "/dev/srx_file_monitor.pid" "org.srx.monitor.MonitorServer"
rm -f /dev/srx_file_monitor_health.json
stop_collector_by_pid_file "$LOGD_PID_FILE" "srx_logd"
stop_collector_by_pid_file "$CONFIG_EVENT_COLLECTOR_PID_FILE"
stop_collector_by_pid_file "$PACKAGE_EVENT_COLLECTOR_PID_FILE"

# 清理统计/临时文件
rm -f /data/local/tmp/storage.redirect.x_stats 2>/dev/null
rm -rf /data/local/tmp/storage.redirect.x 2>/dev/null

ui_print "-- Storage Redirect X uninstalled"
ui_print "-- temporary files cleaned"
