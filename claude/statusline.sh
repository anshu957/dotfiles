#!/bin/bash
input=$(cat)

MODEL=$(echo "$input" | jq -r '.model.display_name')
DIR=$(echo "$input" | jq -r '.workspace.current_dir')
COST=$(echo "$input" | jq -r '.cost.total_cost_usd // 0')
PCT=$(echo "$input" | jq -r '.context_window.used_percentage // 0' | cut -d. -f1)
DURATION_MS=$(echo "$input" | jq -r '.cost.total_duration_ms // 0')

CYAN='\033[36m'; GREEN='\033[32m'; YELLOW='\033[33m'; RED='\033[31m'; RESET='\033[0m'

# Pick bar color based on context usage
if [ "$PCT" -ge 90 ]; then BAR_COLOR="$RED"
elif [ "$PCT" -ge 70 ]; then BAR_COLOR="$YELLOW"
else BAR_COLOR="$GREEN"; fi

FILLED=$((PCT / 10)); EMPTY=$((10 - FILLED))
BAR=$(printf "%${FILLED}s" | tr ' ' '█')$(printf "%${EMPTY}s" | tr ' ' '░')

MINS=$((DURATION_MS / 60000)); SECS=$(((DURATION_MS % 60000) / 1000))

BRANCH=""
git rev-parse --git-dir > /dev/null 2>&1 && BRANCH=" | 🌿 $(git branch --show-current 2>/dev/null)"

LINE1="${CYAN}[$MODEL]${RESET} 📁 ${DIR##*/}$BRANCH"

# Usage limits (5-hour and weekly), on the first row, stretched to fill the terminal width.
# 🔥 = used 10%+ and more than 5 points ahead of the time elapsed in that window.
# rate_limits is only sent on Pro/Max, after the session's first reply.
usage_bar() { # label used_pct resets_at window_seconds bar_width
  awk -v label="$1" -v pct="$2" -v reset="$3" -v win="$4" -v W="$5" -v now="$(date +%s)" 'BEGIN {
    E = "\033["; R = E "0m"
    split("48 84 120 156 190 226 220 214 208 202 197 196", G, " ")
    split("▏ ▎ ▍ ▌ ▋ ▊ ▉", P, " ")
    left = reset - now
    if (reset > 0 && left <= 0) { pct = 0; reset = 0 }   # window already rolled over
    if (pct > 100) pct = 100
    if (pct < 0) pct = 0
    eighths = int(pct / 100 * W * 8 + 0.5)
    if (pct > 0 && eighths < 1) eighths = 1
    for (i = 0; i < W; i++) {
      c = G[int(i * 11 / (W - 1)) + 1]; f = eighths - i * 8
      if (f >= 8)     out = out E "38;5;" c "m█"
      else if (f > 0) out = out E "38;5;" c ";48;5;238m" P[f] R
      else            out = out E "48;5;238m " R
    }
    out = label " " out R " " E "1;38;5;" G[int(pct * 11 / 100) + 1] "m" int(pct + 0.5) "%" R
    if (reset > 0) {
      d = int(left / 86400); h = int(left % 86400 / 3600); m = int(left % 3600 / 60)
      t = d > 0 ? d "d" h "h" : (h > 0 ? h "h" m "m" : m "m")
      out = out E "2m ↻" t R
      if (pct >= 10 && pct > 100 * (1 - left / win) + 5) out = out " 🔥"
    }
    printf "%s", out
  }'
}

LIMIT_DATA=$(echo "$input" | jq -r '.rate_limits // {} | to_entries[]
  | select(.key == "five_hour" or .key == "seven_day")
  | select(.value.used_percentage? != null)
  | "\(.key) \(.value.used_percentage) \(.value.resets_at // 0)"' 2>/dev/null)
if [ -n "$LIMIT_DATA" ]; then
  COUNT=$(echo "$LIMIT_DATA" | wc -l)
  PLAIN="[$MODEL] 📁 ${DIR##*/}$BRANCH"
  LEN=$(LC_ALL=en_US.UTF-8; echo $((${#PLAIN} + 2)))    # +2: emoji are two cells wide
  # 24 = separator, label, percent, countdown and 🔥 around each bar; 6 = right margin
  W=$(( (${COLUMNS:-100} - LEN - 6) / COUNT - 24 ))
  SEP=" | "
  if [ "$W" -lt 6 ]; then W=10; LINE1="$LINE1\n"; SEP=""; fi   # too narrow: own row
  [ "$W" -gt 40 ] && W=40
  while read -r KEY USED RESET_AT; do
    if [ "$KEY" = five_hour ]; then PART=$(usage_bar "⚡5h" "$USED" "$RESET_AT" 18000 "$W")
    else PART=$(usage_bar "wk" "$USED" "$RESET_AT" 604800 "$W"); fi
    LINE1="$LINE1$SEP$PART"; SEP=" | "
  done <<< "$LIMIT_DATA"
fi
echo -e "$LINE1"
# Prompt cache status: hot if the last reply used the cache and its TTL hasn't run out.
# TTL comes from the most recent cache write (1h or 5m); reads refresh it.
CACHE=""
TRANSCRIPT=$(echo "$input" | jq -r '.transcript_path // empty')
if [ -f "$TRANSCRIPT" ]; then
  CACHE=$(tail -n 400 "$TRANSCRIPT" | jq -rs '
    [ .[] | select(.type=="assistant" and .message.usage != null) ] as $a
    | if ($a|length)==0 then "" else
      ($a[-1]) as $last
      | ([ $a[] | .message.usage.cache_creation // {} | select((.ephemeral_1h_input_tokens//0)+(.ephemeral_5m_input_tokens//0) > 0) ] | last) as $w
      | (if $w == null then 300 elif ($w.ephemeral_1h_input_tokens//0) > 0 then 3600 else 300 end) as $ttl
      | ($last.timestamp | sub("\\.[0-9]+Z$";"Z") | fromdateiso8601) as $t
      | ($ttl - (now - $t)) as $left
      | ((($last.message.usage.cache_read_input_tokens//0) + ($last.message.usage.cache_creation_input_tokens//0)) > 0) as $used
      | if $used and $left > 0 then "hot \(($left/60)|floor)m" else "cold" end
    end' 2>/dev/null)
fi
case "$CACHE" in
  hot*) CACHE=" | ${RED}🔥 cache ${CACHE#hot }${RESET}" ;;
  cold) CACHE=" | ${CYAN}🧊 cache cold${RESET}" ;;
  *)    CACHE="" ;;
esac
COST_FMT=$(printf '$%.2f' "$COST")
echo -e "${BAR_COLOR}${BAR}${RESET} ${PCT}% | ${YELLOW}${COST_FMT}${RESET} | ⏱️ ${MINS}m ${SECS}s$CACHE"
