# Sourced by the scripts that get a simulator ready for the tests. An app reads
# these settings when it starts, so set them before the tests, while the
# simulator is running.
#
# Accessibility: iOS gives an app's accessibility elements to a test only while
# the simulator has application accessibility switched on, and a new simulator
# has it off. The tests that compare a page with its recorded elements then find
# none, or fewer with other frames, and report a page that lost its content.
#
# Region: the recorded pages come from a simulator set to English with the region
# Spain, so a file has "2,15 GB" there. A new simulator takes the region of the
# computer it was made on.
prepare_simulator() {
  local u="$1" failed=0
  xcrun simctl spawn "$u" defaults write com.apple.Accessibility ApplicationAccessibilityEnabled -bool true || failed=1
  xcrun simctl spawn "$u" defaults write com.apple.Accessibility AccessibilityEnabled -bool true || failed=1
  xcrun simctl spawn "$u" defaults write -g AppleLocale -string en_US@rg=eszzzz || failed=1
  # Draws the pages in another language, to see whether longer words still fit. The tests themselves expect English.
  if [ -n "${ALFONSO_SIM_LANGUAGE:-}" ]; then
    xcrun simctl spawn "$u" defaults write -g AppleLanguages -array "$ALFONSO_SIM_LANGUAGE" || failed=1
    xcrun simctl spawn "$u" defaults write -g AppleLocale -string "${ALFONSO_SIM_LANGUAGE%%-*}@rg=eszzzz" || failed=1
  fi
  if [ "$failed" = 1 ]; then
    echo "warning: couldn't set up $u for the tests; its accessibility reads can come back empty" >&2
  fi
} >/dev/null
