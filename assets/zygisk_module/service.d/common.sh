ensure_log_files() {
  touch "$RUNNING_LOG_FILE" "$STATS_FILE"
  if [ ! -s "$STATS_FILE" ]; then
    echo "0" > "$STATS_FILE"
  fi
  chmod 666 "$RUNNING_LOG_FILE" "$STATS_FILE"
}

now_epoch_seconds() {
  date '+%s' 2>/dev/null || echo 0
}

list_child_pids() {
  local parent_pid="$1"
  local children_file="/proc/$parent_pid/task/$parent_pid/children"
  local stat_file stat_line rest ppid pid_dir
  if [ -r "$children_file" ]; then
    cat /proc/"$parent_pid"/task/*/children 2>/dev/null
    return 0
  fi

  # Fall back to /proc/*/stat when CONFIG_PROC_CHILDREN is unavailable.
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

wait_for_process_exit() {
  local target_pid="$1"
  local attempts=0
  while kill -0 "$target_pid" 2>/dev/null && [ "$attempts" -lt 25 ]; do
    sleep 0.2 2>/dev/null || sleep 1
    attempts=$((attempts + 1))
  done
  if kill -0 "$target_pid" 2>/dev/null; then
    kill -9 "$target_pid" 2>/dev/null
    attempts=0
    while kill -0 "$target_pid" 2>/dev/null && [ "$attempts" -lt 10 ]; do
      sleep 0.1 2>/dev/null || sleep 1
      attempts=$((attempts + 1))
    done
  fi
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

  # Snapshot the process tree before signaling so reparented pipeline children are not missed.
  descendants=$(collect_descendant_pids "$target_pid")
  kill "$target_pid" 2>/dev/null
  for child_pid in $descendants; do
    kill "$child_pid" 2>/dev/null
  done
  wait_for_process_exit "$target_pid"
  for child_pid in $descendants; do
    wait_for_process_exit "$child_pid"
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

refresh_uid_map() {
  force_refresh="$1"
  now_sec=$(now_epoch_seconds)
  last_sec=$(cat "$UID_MAP_LAST_REFRESH_FILE" 2>/dev/null)
  last_sec=${last_sec:-0}
  if [ "$force_refresh" != "force" ] && [ -f "$SYSTEM_WRITER_UIDS_FILE" ] && [ $((now_sec - last_sec)) -lt 60 ]; then
    return 0
  fi

  mkdir -p "$CONFIG_DIR"
  tmp_uids_file="${SYSTEM_WRITER_UIDS_FILE}.tmp"

  {
    echo "# package:uid"
    cmd package list packages -U 2>/dev/null |
      sed -n 's/^package:\([^ ]*\).* uid:\([0-9][0-9]*\).*/\1:\2/p' |
      sort -u
  } > "$tmp_uids_file"

  entry_count=$(grep -c '^[^#].*:[0-9][0-9]*$' "$tmp_uids_file" 2>/dev/null)
  if [ "$entry_count" -gt 0 ]; then
    mv "$tmp_uids_file" "$SYSTEM_WRITER_UIDS_FILE"
    chmod 644 "$SYSTEM_WRITER_UIDS_FILE"
    echo "$now_sec" > "$UID_MAP_LAST_REFRESH_FILE"
  else
    rm -f "$tmp_uids_file"
  fi
}

sync_shared_config_dir() {
  shared_config_dir="${SHARED_CONFIG_DIR:-/dev/srx_config}"
  shared_apps_dir="$shared_config_dir/apps"

  mkdir -p "$shared_apps_dir" 2>/dev/null || {
    log -p w -t Boot "shared config sync mkdir failed: $shared_apps_dir"
    return 1
  }
  chmod 755 "$shared_config_dir" "$shared_apps_dir" 2>/dev/null
  chcon -R u:object_r:shell_data_file:s0 "$shared_config_dir" 2>/dev/null

  if [ -f "$CONFIG_DIR/global.json" ]; then
    tmp_global="$shared_config_dir/global.json.tmp"
    cp "$CONFIG_DIR/global.json" "$tmp_global" 2>/dev/null && \
      chmod 644 "$tmp_global" 2>/dev/null && \
      chcon u:object_r:shell_data_file:s0 "$tmp_global" 2>/dev/null && \
      mv "$tmp_global" "$shared_config_dir/global.json" 2>/dev/null
  else
    rm -f "$shared_config_dir/global.json" "$shared_config_dir/global.json.tmp" 2>/dev/null
  fi

  if [ -f "$SYSTEM_WRITER_UIDS_FILE" ]; then
    tmp_uid="$shared_config_dir/system_writer_uids.list.tmp"
    cp "$SYSTEM_WRITER_UIDS_FILE" "$tmp_uid" 2>/dev/null && \
      chmod 644 "$tmp_uid" 2>/dev/null && \
      chcon u:object_r:shell_data_file:s0 "$tmp_uid" 2>/dev/null && \
      mv "$tmp_uid" "$shared_config_dir/system_writer_uids.list" 2>/dev/null
  fi

  for shared_file in "$shared_apps_dir"/*.json; do
    [ -f "$shared_file" ] || continue
    shared_name=$(basename "$shared_file")
    [ -f "$APPS_CONFIG_DIR/$shared_name" ] || rm -f "$shared_file" 2>/dev/null
  done

  if [ -d "$APPS_CONFIG_DIR" ]; then
    for config_file in "$APPS_CONFIG_DIR"/*.json; do
      [ -f "$config_file" ] || continue
      config_name=$(basename "$config_file")
      tmp_app="$shared_apps_dir/$config_name.tmp"
      cp "$config_file" "$tmp_app" 2>/dev/null && \
        chmod 644 "$tmp_app" 2>/dev/null && \
        chcon u:object_r:shell_data_file:s0 "$tmp_app" 2>/dev/null && \
        mv "$tmp_app" "$shared_apps_dir/$config_name" 2>/dev/null
    done
  fi

  chcon -R u:object_r:shell_data_file:s0 "$shared_config_dir" 2>/dev/null

  return 0
}
