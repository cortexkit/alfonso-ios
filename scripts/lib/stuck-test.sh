# Sourced by the scripts that watch a test run. A test that waits for something that never comes would hold the run until
# an outer timeout, which also throws away every test after it. Ending the app makes Xcode count that test as failed,
# start the app anew and go on with the next one.

# Whether a line of a run's output comes from a test. The app's own log goes on while a test is stuck, so it isn't a sign of life.
is_test_line() {
  case "$1" in *"◇ "*|*"✔ "*|*"✘ "*) return 0 ;; esac
  return 1
}

# end_stuck_app <simulator> <folder>: saves the stacks of the app under test into the folder, because a hang that doesn't come
# back leaves no other evidence of what it waited for, and ends the app. Fails if there is no app to end.
end_stuck_app() {
  local pid out
  [ -n "$1" ] || return 1
  pid="$(pgrep -n -f "Devices/$1/data/Containers/Bundle/Application/[^ ]*/Alfonso\.app/Alfonso" || true)"
  if [ -z "$pid" ]; then
    echo "==> found no app process in simulator $1" >&2
    return 1
  fi
  mkdir -p "$2" 2>/dev/null || true
  out="$2/stuck-$(date +%Y%m%dT%H%M%S)-$pid.sample.txt"
  if /usr/bin/sample "$pid" 3 -file "$out" > /dev/null 2>&1; then
    echo "==> saved the stuck app's stacks (process $pid) to $out" >&2
  else
    echo "==> could not sample the stuck app (process $pid)" >&2
  fi
  kill -KILL "$pid" 2>/dev/null
}
