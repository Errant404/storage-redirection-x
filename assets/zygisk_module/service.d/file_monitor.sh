stop_file_monitor_service() {
  stop_collector_by_pid_file "$FILE_MONITOR_PID_FILE" "org.srx.monitor.MonitorServer"
  stop_collector_by_pid_file "/dev/srx_file_monitor.pid" "org.srx.monitor.MonitorServer"
}

start_file_monitor_service() {
  ensure_log_files
  stop_file_monitor_service
  (
    umask 077
    export CLASSPATH="$MODDIR/monitor.dex"
    exec /system/bin/app_process /system/bin org.srx.monitor.MonitorServer "$MODDIR"
  ) >>"$LOGS_DIR/monitor-service.log" 2>&1 &
  echo "$!" > "$FILE_MONITOR_PID_FILE"
  chmod 644 "$FILE_MONITOR_PID_FILE"
}
