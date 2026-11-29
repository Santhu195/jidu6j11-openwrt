#!/usr/bin/env bash
# Confirm that pinned Linux 6.18.65 already provides ST1202 hardware blink.
set -euo pipefail

source_file="${1:?usage: verify-st1202-blink.sh prepared-leds-st1202-source}"
require() {
  local marker="$1" label="$2"
  if [ ! -s "$source_file" ] || ! grep -Fq "$marker" "$source_file"; then
    echo "::error::ST1202 hardware-blink verification failed: $label"
    exit 1
  fi
}

require '#define ST1202_BLINK_DEFAULT_DELAY' "default blink delay"
require 'static int st1202_blink_set(' "hardware blink callback"
require 'led->led_cdev.blink_set = st1202_blink_set;' "LED classdev callback registration"
require 'on = clamp_val(on, ST1202_MILLIS_PATTERN_DUR_MIN, ST1202_MILLIS_PATTERN_DUR_MAX);' "on-time hardware range clamping"
require 'off = clamp_val(off, ST1202_MILLIS_PATTERN_DUR_MIN, ST1202_MILLIS_PATTERN_DUR_MAX);' "off-time hardware range clamping"
require 'for (int pattern = 1; pattern < ST1202_MAX_PATTERNS; pattern++) {' "all remaining PWM pattern slots are cleared"
require 'ST1202_CONFIG_REG_PATSR | ST1202_CONFIG_REG_PATS |' "pattern engine activation"

echo "::notice::ST1202 hardware blink is already implemented in pinned Linux 6.18.65"
