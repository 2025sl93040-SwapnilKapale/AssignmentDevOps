#!/usr/bin/env bash
# =============================================================================
#  agent.sh - AI-Powered Predictive Shell Agent
#  Powered by OpenRouter (gpt-oss-120b)
#
#  Usage:
#    bash agent.sh           # normal mode
#    bash agent.sh --debug   # debug mode (shows raw API calls & responses)
#    bash agent.sh --reset-config  # wipe saved config and re-run setup
# =============================================================================

# ── Colors & Styles ───────────────────────────────────────────────────────────
RESET="\033[0m";   BOLD="\033[1m";  DIM="\033[2m";  ITALIC="\033[3m"
RED="\033[31m";    GREEN="\033[32m"; YELLOW="\033[33m"; BLUE="\033[34m"
CYAN="\033[36m";   WHITE="\033[37m"; MAGENTA="\033[35m"; BG_DARK="\033[48;5;234m"
CYAN_BRIGHT="\033[96m"; WHITE_BRIGHT="\033[97m"; GREEN_BRIGHT="\033[92m"
YELLOW_BRIGHT="\033[93m"; RED_BRIGHT="\033[91m"

# ── Config ────────────────────────────────────────────────────────────────────
CONFIG_FILE="$HOME/.agent_config"
HISTORY_FILE="$HOME/.agent_history"
MEMORY_FILE="$HOME/.agent_memory.txt"
OR_MODEL="openai/gpt-oss-120b:free"
OR_API_URL="https://openrouter.ai/api/v1/chat/completions"
MAX_CONTEXT_LINES=30
MAX_HISTORY=5
REACT_MAX_RETRIES=2
DEBUG=0

# ── Runtime State ─────────────────────────────────────────────────────────────
declare -a CMD_HISTORY=()
declare -a OUT_HISTORY=()
OR_API_KEY=""
LAST_SUGGESTIONS=()

# ==============================================================================
#  DYNAMIC LAYOUT — all widths calculated from terminal at render time
# ==============================================================================

# Returns current terminal width (fallback 80)
tw() { tput cols 2>/dev/null || echo 80; }

# Repeat a character N times
repeat_char() {
  local char="$1" count="$2" out=""
  local i; for ((i=0; i<count; i++)); do out+="$char"; done
  echo "$out"
}

# Print a full-width horizontal rule using given char
hr() {
  local char="${1:--}" color="${2:-$DIM$CYAN}"
  local w; w=$(tw)
  echo -e "${color}$(repeat_char "$char" "$w")${RESET}"
}

# Print a top border:    ╭────────────────────╮
box_top() {
  local label="$1" color="${2:-$CYAN}"
  local w; w=$(tw)
  local inner=$((w - 2))
  if [[ -n "$label" ]]; then
    local label_clean; label_clean=$(echo -e "$label" | sed 's/\x1b\[[0-9;]*m//g')
    local llen=${#label_clean}
    local dashes_left=2
    local dashes_right=$((inner - dashes_left - llen - 2))
    [[ $dashes_right -lt 0 ]] && dashes_right=0
    echo -e "${color}╭$(repeat_char '─' $dashes_left) ${label} ${color}$(repeat_char '─' $dashes_right)╮${RESET}"
  else
    echo -e "${color}╭$(repeat_char '─' $inner)╮${RESET}"
  fi
}

# Print a bottom border: ╰────────────────────╯
box_bottom() {
  local color="${1:-$CYAN}"
  local w; w=$(tw)
  local inner=$((w - 2))
  echo -e "${color}╰$(repeat_char '─' $inner)╯${RESET}"
}

# Print a middle divider: ├────────────────────┤
box_mid() {
  local color="${1:-$DIM$CYAN}"
  local w; w=$(tw)
  local inner=$((w - 2))
  echo -e "${color}├$(repeat_char '─' $inner)┤${RESET}"
}

# Print a box row:  │  content (padded to width)  │
# Usage: box_row "content_with_colors" [color]
box_row() {
  local content="$1" border_color="${2:-$CYAN}"
  local w; w=$(tw)
  local inner=$((w - 2))
  # Strip ANSI to measure real visible length
  local plain; plain=$(echo -e "$content" | sed 's/\x1b\[[0-9;]*m//g')
  local plen=${#plain}
  local pad=$((inner - plen))
  [[ $pad -lt 0 ]] && pad=0
  echo -e "${border_color}│${RESET}${content}$(repeat_char ' ' $pad)${border_color}│${RESET}"
}

# Print a blank box row (just padding)
box_empty() {
  local border_color="${1:-$CYAN}"
  local w; w=$(tw)
  local inner=$((w - 2))
  echo -e "${border_color}│$(repeat_char ' ' $inner)│${RESET}"
}

# Pad a string on left by N spaces (for indented box content)
indent() { echo -e "$(repeat_char ' ' "${1:-2}")${2}"; }

# ==============================================================================
#  DEBUG HELPERS
# ==============================================================================

dbg() {
  [[ "$DEBUG" -eq 1 ]] && echo -e "${MAGENTA}[DEBUG] $*${RESET}" >&2
}

dbg_block() {
  local label="$1" content="$2"
  if [[ "$DEBUG" -eq 1 ]]; then
    echo -e "${MAGENTA}[DEBUG] ┌─ ${label} ─┐${RESET}" >&2
    echo -e "${DIM}${content}${RESET}" >&2
    echo -e "${MAGENTA}[DEBUG] └─ END ${label} ─┘${RESET}" >&2
  fi
}

# ==============================================================================
#  HEADER & CHROME
# ==============================================================================

print_header() {
  clear
  local w; w=$(tw)
  local title=" ⚡ AI Shell Agent "
  local subtitle="OpenRouter · gpt-oss-120b"
  local debug_tag=""
  [[ "$DEBUG" -eq 1 ]] && debug_tag="  ${YELLOW_BRIGHT}● DEBUG${RESET}"

  echo ""
  box_top "" "$CYAN_BRIGHT"
  box_empty "$CYAN_BRIGHT"

  # Title line — centered
  local title_plain=" ⚡ AI Shell Agent  ·  ${subtitle}"
  local title_colored=" ${BOLD}${WHITE_BRIGHT}⚡ AI Shell Agent${RESET}  ${DIM}·  ${CYAN}${subtitle}${RESET}"
  local tlen=${#title_plain}
  local side=$(( (w - 2 - tlen) / 2 ))
  [[ $side -lt 0 ]] && side=0
  box_row "$(repeat_char ' ' $side)${title_colored}${debug_tag}" "$CYAN_BRIGHT"

  box_empty "$CYAN_BRIGHT"
  box_bottom "$CYAN_BRIGHT"
  echo ""
}

print_help_bar() {
  local w; w=$(tw)
  hr "─" "$DIM$CYAN"
  local hints="${DIM}  ${CYAN_BRIGHT}1/2/3${RESET}${DIM} run suggestion  ${CYAN_BRIGHT}exit${RESET}${DIM} quit  ${CYAN_BRIGHT}history${RESET}${DIM} audit log  ${CYAN_BRIGHT}memory${RESET}${DIM} preferences  ${CYAN_BRIGHT}--help${RESET}${DIM} more${RESET}"
  echo -e "$hints"
  hr "─" "$DIM$CYAN"
  echo ""
}

# ==============================================================================
#  EXTRACT JSON ARRAY (robust, greedy)
# ==============================================================================

extract_json_array() {
  local raw="$1"
  raw=$(echo "$raw" | tr -d '\r' | sed 's/```json//g' | sed 's/```//g')
  dbg_block "RAW AFTER FENCE STRIP" "$raw"

  local result=""

  if command -v python3 &>/dev/null; then
    result=$(python3 -c "
import sys, re
text = sys.stdin.read()
m = re.search(r'\[.*\]', text, re.DOTALL)
if m:
    print(m.group(0).strip())
" <<< "$raw" 2>/dev/null)
    dbg_block "PYTHON3 EXTRACTED" "$result"
    [[ -n "$result" ]] && { echo "$result"; return; }
  fi

  if command -v perl &>/dev/null; then
    result=$(echo "$raw" | perl -0777 -ne 'if (/(\[.*\])/s) { print $1 }')
    dbg_block "PERL EXTRACTED" "$result"
    [[ -n "$result" ]] && { echo "$result"; return; }
  fi

  dbg "extract_json_array: all methods failed, passing raw"
  echo "$raw"
}

# ==============================================================================
#  SETUP WIZARD
# ==============================================================================

run_setup() {
  print_header
  local w; w=$(tw)

  box_top "${BOLD}${YELLOW_BRIGHT} ✦ First-Time Setup ${RESET}" "$YELLOW"
  box_empty "$YELLOW"
  box_row "$(indent 3 "${DIM}Welcome! This only needs to be done once.${RESET}")" "$YELLOW"
  box_empty "$YELLOW"
  box_bottom "$YELLOW"
  echo ""

  # Step 1
  box_top "${BOLD}${WHITE} Step 1 of 2 — OpenRouter API Key ${RESET}" "$CYAN"
  box_empty "$CYAN"
  box_row "$(indent 3 "${DIM}Get your free key at: ${CYAN_BRIGHT}https://openrouter.ai/settings/keys${RESET}")" "$CYAN"
  box_empty "$CYAN"
  box_bottom "$CYAN"
  echo ""

  local key=""
  while [[ -z "$key" ]]; do
    read -rs -p "  $(echo -e "${CYAN_BRIGHT}❯${RESET}") Enter OpenRouter API key: " key
    echo ""
    [[ -z "$key" ]] && echo -e "  ${RED_BRIGHT}✗ Key cannot be empty.${RESET}"
  done
  echo ""

  # Step 2
  box_top "${BOLD}${WHITE} Step 2 of 2 — Personal Preferences (optional) ${RESET}" "$CYAN"
  box_empty "$CYAN"
  box_row "$(indent 3 "${DIM}Teach the agent your environment. Examples:${RESET}")" "$CYAN"
  box_row "$(indent 5 "${DIM}My preferred editor is vim${RESET}")" "$CYAN"
  box_row "$(indent 5 "${DIM}I use DNF to install packages${RESET}")" "$CYAN"
  box_row "$(indent 5 "${DIM}My projects are in ~/projects${RESET}")" "$CYAN"
  box_empty "$CYAN"
  box_bottom "$CYAN"
  echo ""

  if [[ ! -f "$MEMORY_FILE" ]]; then
    read -rp "  $(echo -e "${CYAN_BRIGHT}❯${RESET}") Add a preference now (or Enter to skip): " pref
    if [[ -n "$pref" ]]; then
      echo "$pref" >> "$MEMORY_FILE"
      echo -e "  ${GREEN_BRIGHT}✓ Saved to ${MEMORY_FILE}${RESET}"
    fi
    echo -e "  ${DIM}Tip: edit ${CYAN}~/.agent_memory.txt${RESET}${DIM} anytime to add more.${RESET}"
  else
    echo -e "  ${GREEN_BRIGHT}✓ Found existing preferences at ${MEMORY_FILE}${RESET}"
  fi

  mkdir -p "$(dirname "$CONFIG_FILE")"
  printf 'OR_API_KEY=%s\n' "$key" > "$CONFIG_FILE"
  chmod 600 "$CONFIG_FILE"

  echo ""
  hr
  echo -e "  ${GREEN_BRIGHT}${BOLD}✓ Setup complete!${RESET}  ${DIM}Config saved to ${CONFIG_FILE}${RESET}"
  echo ""
  sleep 1
}

load_config() {
  [[ ! -f "$CONFIG_FILE" ]] && run_setup
  # shellcheck source=/dev/null
  source "$CONFIG_FILE"
  # Migrate old Gemini key to new key name automatically
  if [[ -z "$OR_API_KEY" && -n "$GEMINI_API_KEY" ]]; then
    OR_API_KEY="$GEMINI_API_KEY"
    printf 'OR_API_KEY=%s\n' "$OR_API_KEY" > "$CONFIG_FILE"
    chmod 600 "$CONFIG_FILE"
    echo -e "  ${YELLOW}Migrated old config to OpenRouter key format.${RESET}"
  fi
  if [[ -z "$OR_API_KEY" ]]; then
    echo -e "${RED}No API key found. Re-running setup...${RESET}"
    run_setup; source "$CONFIG_FILE"
  fi
  dbg "Loaded API key: ${OR_API_KEY:0:8}...(truncated)"
}

# ==============================================================================
#  OPENROUTER API
# ==============================================================================

get_memory_context() {
  [[ -f "$MEMORY_FILE" && -s "$MEMORY_FILE" ]] && {
    echo "User preferences and environment notes:"
    cat "$MEMORY_FILE"
  }
}

call_llm() {
  local user_prompt="$1"
  local memory_ctx; memory_ctx=$(get_memory_context)
  local os_name; os_name=$(uname -s)
  local os_hint
  [[ "$os_name" == "Darwin" ]] \
    && os_hint="User is on macOS. Use BSD-compatible commands. Package manager is Homebrew (brew)." \
    || os_hint="User is on Linux (Rocky Linux/RHEL). Use GNU commands. Package manager is DNF."

  local system_prompt="You are a cautious, expert DevOps assistant embedded in a terminal session.
${os_hint}
Hard rules:
1. Prefer non-destructive, read-only commands whenever possible.
2. Never suggest commands that delete or overwrite system files unless explicitly asked.
3. Never use sudo unless the user explicitly asks.
4. Output ONLY valid bash — no markdown, no backticks, no inline explanations.
5. Use command history context to give relevant, smart suggestions.
${memory_ctx}"

  local payload
  payload=$(jq -n \
    --arg model "$OR_MODEL" \
    --arg sys "$system_prompt" \
    --arg usr "$user_prompt" \
    '{
      "model": $model,
      "messages": [
        {"role": "system", "content": $sys},
        {"role": "user",   "content": $usr}
      ]
    }')

  dbg_block "REQUEST PAYLOAD" "$payload"

  local response
  response=$(curl -s -X POST "$OR_API_URL" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer ${OR_API_KEY}" \
    -d "$payload" 2>&1)

  dbg_block "RAW RESPONSE" "$response"

  # Check for API-level error
  local api_err
  api_err=$(echo "$response" | jq -r '.error.message // empty' 2>/dev/null)
  if [[ -n "$api_err" ]]; then
    echo "ERROR: $api_err"; return 1
  fi

  # OpenRouter uses OpenAI-compatible response format
  local text
  text=$(echo "$response" | jq -r '.choices[0].message.content // empty' 2>/dev/null)
  dbg_block "EXTRACTED TEXT" "$text"

  if [[ -z "$text" ]]; then
    dbg "Empty text — full response: $response"
    echo "ERROR: Empty response from OpenRouter"; return 1
  fi
  echo "$text"
}

# ==============================================================================
#  SUGGESTIONS ENGINE
# ==============================================================================

build_history_context() {
  local len=${#CMD_HISTORY[@]}
  if [[ $len -eq 0 ]]; then echo "No commands run yet."; return; fi
  echo "Recent commands (oldest first):"
  local i; for ((i=0; i<len; i++)); do
    echo "  cmd: ${CMD_HISTORY[$i]}"
    [[ -n "${OUT_HISTORY[$i]}" ]] && echo "  out: ${OUT_HISTORY[$i]}"
  done
}

fetch_suggestions() {
  local ctx; ctx=$(build_history_context)
  local cwd; cwd=$(pwd)
  local prompt="CWD: ${cwd}
${ctx}

Suggest exactly 3 useful next bash commands.
YOU MUST respond with ONLY a raw JSON array — no preamble, no markdown, no backticks.
Each of the 3 objects must have:
  \"cmd\": the bash command
  \"why\": one sentence ≤10 words describing what it does
Begin with [ and end with ] — nothing else."

  dbg_block "SUGGESTIONS PROMPT" "$prompt"
  local raw; raw=$(call_llm "$prompt")
  dbg_block "SUGGESTIONS RAW" "$raw"
  echo "$raw"
}

display_suggestions() {
  local raw="$1"
  local json_array
  dbg_block "display_suggestions INPUT" "$raw"
  json_array=$(extract_json_array "$raw")
  dbg_block "display_suggestions EXTRACTED" "$json_array"

  local count
  count=$(echo "$json_array" | jq 'length' 2>/dev/null)
  dbg "jq count: '$count'"

  local w; w=$(tw)
  echo ""

  if [[ -z "$count" || ! "$count" =~ ^[0-9]+$ || "$count" -eq 0 ]]; then
    box_top "${BOLD}${CYAN_BRIGHT} AI Suggestions ${RESET}" "$CYAN"
    box_empty "$CYAN"
    box_row "$(indent 3 "${DIM}Suggestions unavailable — retrying next command.${RESET}")" "$CYAN"
    [[ "$DEBUG" -eq 1 ]] && box_row "$(indent 3 "${MAGENTA}[DEBUG] raw: ${raw:0:120}${RESET}")" "$CYAN"
    box_empty "$CYAN"
    box_bottom "$CYAN"
    echo ""
    LAST_SUGGESTIONS=()
    return 1
  fi

  box_top "${BOLD}${CYAN_BRIGHT} AI Suggestions ${RESET}${DIM}  press 1 · 2 · 3 to run${RESET}" "$CYAN"
  box_empty "$CYAN"

  LAST_SUGGESTIONS=()
  local i; for ((i=0; i<count && i<3; i++)); do
    local cmd why num
    cmd=$(echo "$json_array" | jq -r ".[$i].cmd" 2>/dev/null)
    why=$(echo "$json_array" | jq -r ".[$i].why" 2>/dev/null)
    num=$((i+1))
    LAST_SUGGESTIONS+=("$cmd")

    # Number badge + command
    local badge="${BOLD}${BG_DARK} ${YELLOW_BRIGHT}[${num}]${RESET}${BG_DARK} ${RESET}"
    local cmd_line="${badge} ${BOLD}${WHITE_BRIGHT}${cmd}${RESET}"
    box_row "$(indent 2 "$cmd_line")" "$CYAN"
    # Explanation indented under command
    box_row "$(indent 7 "${DIM}${ITALIC}↳ ${why}${RESET}")" "$CYAN"
    [[ $i -lt $((count-1)) ]] && box_empty "$CYAN"
  done

  box_empty "$CYAN"
  box_bottom "$CYAN"
  echo ""
}

# ==============================================================================
#  NL → COMMAND  +  EXPLAIN
# ==============================================================================

nl_to_command() {
  local intent="$1"
  local ctx; ctx=$(build_history_context)
  local cwd; cwd=$(pwd)
  local prompt="CWD: ${cwd}
${ctx}
User wants: ${intent}
Respond ONLY with the raw bash command. No markdown, no backticks, no explanation."
  dbg_block "NL_TO_CMD PROMPT" "$prompt"
  local r; r=$(call_llm "$prompt")
  dbg_block "NL_TO_CMD RESULT" "$r"
  echo "$r"
}

nl_explain_command() {
  local cmd="$1"
  call_llm "Explain this bash command in one sentence (max 15 words): ${cmd}
Respond with ONLY the sentence. No markdown."
}

# ==============================================================================
#  EXECUTE WITH ReAct SELF-CORRECTION
# ==============================================================================

execute_with_react() {
  local cmd="$1" intent="$2" attempt=0

  while [[ $attempt -le $REACT_MAX_RETRIES ]]; do
    local tmpfile; tmpfile=$(mktemp)
    echo ""
    echo -e "  ${DIM}${CYAN}▶ Running:${RESET}  ${BOLD}${WHITE}${cmd}${RESET}"
    hr "·" "$DIM$CYAN"

    local output exit_code stderr_out
    output=$(eval "$cmd" 2>"$tmpfile")
    exit_code=$?
    stderr_out=$(cat "$tmpfile"); rm -f "$tmpfile"
    dbg "exit=$exit_code  stderr=$stderr_out"

    if [[ $exit_code -eq 0 ]]; then
      echo "$output"
      log_audit "$intent" "$cmd" "SUCCESS"
      CMD_HISTORY+=("$cmd")
      OUT_HISTORY+=("$(truncate_output "$output")")
      if [[ ${#CMD_HISTORY[@]} -gt $MAX_HISTORY ]]; then
        local nc=() no=() si
        for ((si=1; si<${#CMD_HISTORY[@]}; si++)); do
          nc+=("${CMD_HISTORY[$si]}"); no+=("${OUT_HISTORY[$si]}")
        done
        CMD_HISTORY=("${nc[@]}"); OUT_HISTORY=("${no[@]}")
      fi
      hr "·" "$DIM$CYAN"
      echo ""
      return 0
    fi

    hr "·" "$DIM$RED"
    echo -e "  ${RED_BRIGHT}✗ Failed (exit ${exit_code})${RESET}"
    [[ -n "$stderr_out" ]] && echo -e "  ${DIM}${RED}  ${stderr_out}${RESET}"
    log_audit "$intent" "$cmd" "FAILED(exit=${exit_code})"

    if [[ $attempt -lt $REACT_MAX_RETRIES ]]; then
      attempt=$((attempt+1))
      echo ""
      echo -e "  ${YELLOW_BRIGHT}⟳ Self-correcting (attempt ${attempt}/${REACT_MAX_RETRIES})...${RESET}"

      local fixed_cmd
      fixed_cmd=$(call_llm "Command failed:
cmd: ${cmd}
exit: ${exit_code}
err: ${stderr_out}
intent: ${intent}
Provide corrected command ONLY. No markdown, no backticks.")
      fixed_cmd=$(echo "$fixed_cmd" | tr -d '`' \
        | sed 's/^bash[[:space:]]*//' \
        | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
      dbg "fixed_cmd: $fixed_cmd"

      if [[ -z "$fixed_cmd" || "$fixed_cmd" == ERROR* ]]; then
        echo -e "  ${RED}✗ Could not generate a fix.${RESET}"; return 1
      fi

      echo ""
      box_top "${YELLOW_BRIGHT} Corrected Command ${RESET}" "$YELLOW"
      box_row "$(indent 3 "${BOLD}${WHITE_BRIGHT}${fixed_cmd}${RESET}")" "$YELLOW"
      box_bottom "$YELLOW"
      echo ""
      read -rp "  $(echo -e "${CYAN_BRIGHT}❯${RESET}") Run corrected command? [y/n]: " yn
      [[ "$yn" != "y" && "$yn" != "Y" ]] && { echo -e "  ${DIM}Skipped.${RESET}"; return 1; }
      cmd="$fixed_cmd"
    else
      echo -e "  ${RED}✗ Max retries reached.${RESET}"; return 1
    fi
  done
}

log_audit() {
  local goal="$1" cmd="$2" status="$3"
  local ts; ts=$(date "+%Y-%m-%d %H:%M:%S")
  echo "[${ts}] GOAL=\"${goal}\" CMD=\"${cmd}\" STATUS=${status}" >> "$HISTORY_FILE"
}

truncate_output() { echo "$1" | head -n "$MAX_CONTEXT_LINES"; }

# ==============================================================================
#  MAIN SHELL LOOP
# ==============================================================================

run_agent_shell() {
  print_header
  print_help_bar

  echo -e "  ${DIM}${CYAN_BRIGHT}⟳ Loading initial suggestions...${RESET}"
  local suggestions_raw
  suggestions_raw=$(fetch_suggestions)
  display_suggestions "$suggestions_raw"

  while true; do
    # Dynamic prompt: cwd fits terminal width
    local cwd_short; cwd_short=$(pwd | sed "s|$HOME|~|g")
    local w; w=$(tw)
    # Truncate cwd if too long
    local max_cwd=$(( w - 20 ))
    [[ ${#cwd_short} -gt $max_cwd ]] && cwd_short="…${cwd_short: -$max_cwd}"

    echo -ne "  ${BOLD}${CYAN}agent${RESET}${DIM}:${RESET}${BOLD}${BLUE}${cwd_short}${RESET} ${BOLD}${GREEN_BRIGHT}❯${RESET} "
    read -r user_input
    [[ -z "$user_input" ]] && continue

    case "$user_input" in

      exit|quit)
        echo ""
        hr "─" "$CYAN"
        echo -e "  ${CYAN_BRIGHT}${BOLD}Goodbye!${RESET}  ${DIM}Session ended.${RESET}"
        hr "─" "$CYAN"
        echo ""
        break
        ;;

      history)
        echo ""
        box_top "${BOLD}${WHITE} Audit Log ${RESET}${DIM} ~/.agent_history ${RESET}" "$CYAN"
        if [[ -f "$HISTORY_FILE" ]]; then
          box_empty "$CYAN"
          tail -20 "$HISTORY_FILE" | while IFS= read -r line; do
            # Truncate long lines to fit terminal
            local w2; w2=$(tw)
            local maxlen=$((w2 - 6))
            [[ ${#line} -gt $maxlen ]] && line="${line:0:$maxlen}…"
            box_row "$(indent 3 "${DIM}${line}${RESET}")" "$CYAN"
          done
        else
          box_empty "$CYAN"
          box_row "$(indent 3 "${DIM}No history yet.${RESET}")" "$CYAN"
        fi
        box_empty "$CYAN"
        box_bottom "$CYAN"
        echo ""
        continue
        ;;

      memory)
        echo ""
        echo -e "  ${DIM}Opening memory file...${RESET}"
        "${EDITOR:-nano}" "$MEMORY_FILE"
        echo ""
        continue
        ;;

      1|2|3)
        local idx=$((user_input - 1))
        if [[ ${#LAST_SUGGESTIONS[@]} -gt $idx && -n "${LAST_SUGGESTIONS[$idx]}" ]]; then
          local chosen="${LAST_SUGGESTIONS[$idx]}"
          execute_with_react "$chosen" "$chosen"
        else
          echo -e "  ${YELLOW}No suggestion for that number.${RESET}"
        fi
        ;;

      *)
        local first_word
        first_word=$(echo "$user_input" | awk '{print $1}')

        if command -v "$first_word" &>/dev/null \
          || [[ "$first_word" =~ ^(cd|export|source|echo|unset|\.)$ ]]; then

          dbg "Direct bash command: $first_word"
          echo ""
          if [[ "$first_word" == "cd" ]]; then
            eval "$user_input" 2>&1
            local ec=$?
            log_audit "$user_input" "$user_input" "$([ $ec -eq 0 ] && echo SUCCESS || echo FAILED)"
            CMD_HISTORY+=("$user_input"); OUT_HISTORY+=("")
          else
            execute_with_react "$user_input" "$user_input"
          fi

        else
          dbg "Natural language intent"
          echo ""
          echo -e "  ${DIM}${CYAN_BRIGHT}⟳ Translating intent...${RESET}"
          local proposed_cmd
          proposed_cmd=$(nl_to_command "$user_input")
          proposed_cmd=$(echo "$proposed_cmd" | tr -d '`' \
            | sed 's/^bash[[:space:]]*//' \
            | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')

          if [[ -z "$proposed_cmd" || "$proposed_cmd" == ERROR* ]]; then
            echo -e "  ${RED_BRIGHT}✗ Could not translate intent. Try rephrasing.${RESET}"
            echo ""; continue
          fi

          echo -e "  ${DIM}${CYAN_BRIGHT}⟳ Explaining...${RESET}"
          local explanation
          explanation=$(nl_explain_command "$proposed_cmd")

          echo ""
          box_top "${BOLD}${WHITE_BRIGHT} Proposed Command ${RESET}" "$CYAN"
          box_empty "$CYAN"
          box_row "$(indent 3 "${BOLD}${WHITE_BRIGHT}${proposed_cmd}${RESET}")" "$CYAN"
          box_row "$(indent 3 "${DIM}${ITALIC}↳ ${explanation}${RESET}")" "$CYAN"
          box_empty "$CYAN"
          box_bottom "$CYAN"
          echo ""

          read -rp "  $(echo -e "${CYAN_BRIGHT}❯${RESET}") Execute? [y/n]: " yn
          if [[ "$yn" == "y" || "$yn" == "Y" ]]; then
            execute_with_react "$proposed_cmd" "$user_input"
          else
            echo -e "  ${DIM}Skipped.${RESET}"
            log_audit "$user_input" "$proposed_cmd" "SKIPPED"
          fi
        fi
        ;;
    esac

    echo -e "  ${DIM}${CYAN_BRIGHT}⟳ Updating suggestions...${RESET}"
    suggestions_raw=$(fetch_suggestions)
    display_suggestions "$suggestions_raw"

  done
}

# ==============================================================================
#  ENTRY POINT
# ==============================================================================

main() {
  for arg in "$@"; do
    case "$arg" in
      --debug|-d)   DEBUG=1 ;;
      --reset-config)
        rm -f "$CONFIG_FILE" "$MEMORY_FILE"
        echo -e "${GREEN}Config and memory cleared. Re-run agent.sh to set up again.${RESET}"
        exit 0 ;;
      --help|-h)
        echo "Usage: bash agent.sh [OPTIONS]"
        echo "  --debug, -d        Show API calls and raw responses"
        echo "  --reset-config     Wipe saved API key and memory, re-run setup"
        echo "  --help, -h         This message"
        exit 0 ;;
    esac
  done

  # Bash version warning (Mac ships 3.2)
  if [[ "${BASH_VERSINFO[0]}" -lt 4 ]]; then
    echo -e "${YELLOW}Warning: bash ${BASH_VERSION} — recommend bash 4+.${RESET}"
    echo -e "${DIM}Mac: brew install bash${RESET}"; echo ""
  fi

  local os_type; os_type=$(uname -s)
  for dep in curl jq; do
    if ! command -v "$dep" &>/dev/null; then
      echo -e "${RED_BRIGHT}✗ Missing required tool: ${dep}${RESET}"
      [[ "$os_type" == "Darwin" ]] \
        && echo -e "${DIM}  brew install ${dep}${RESET}" \
        || echo -e "${DIM}  sudo dnf install ${dep}${RESET}"
      exit 1
    fi
  done

  [[ "$DEBUG" -eq 1 ]] && {
    echo -e "${MAGENTA}[DEBUG] enabled — stderr shows all API traffic${RESET}"
    echo -e "${MAGENTA}[DEBUG] capture with:  bash agent.sh --debug 2>debug.log${RESET}"
    echo ""
  }

  load_config
  run_agent_shell
}

main "$@"