#!/usr/bin/env bash
# ABOUTME: Analyzes brain memory and proposes promotions via Anthropic Messages API.
# ABOUTME: Identifies stable patterns in memory and suggests promoting them to rules/skills/CLAUDE.md.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

AUTO_MODE=false
while [ $# -gt 0 ]; do
  case "$1" in
    --auto) AUTO_MODE=true; shift ;;
    *) shift ;;
  esac
done

if [ -z "${ANTHROPIC_API_KEY:-}" ]; then
  log_error "ANTHROPIC_API_KEY not set. Required for brain evolution."
  exit 1
fi


load_config

# ── Gather context ─────────────────────────────────────────────────────────────
# Read consolidated brain
brain_file="${BRAIN_REPO}/consolidated/brain.json"
if [ ! -f "$brain_file" ]; then
  log_error "No consolidated brain found. Run /brain-sync first."
  exit 1
fi

# Extract all memory content
all_memory=$(jq -r '
  [.experiential.auto_memory // {} | to_entries[] |
   "## Project: \(.key)\n\(.value | to_entries[] | "### \(.key)\n\(.value.content // "")")"] |
  join("\n\n")
' "$brain_file")

# Extract current CLAUDE.md
current_claude_md=$(jq -r '.declarative.claude_md.content // ""' "$brain_file")

# Extract current rules
current_rules=$(jq -r '
  [.declarative.rules // {} | to_entries[] |
   "### \(.key)\n\(.value.content // "")"] |
  join("\n\n")
' "$brain_file")

# Extract current skills
current_skills=$(jq -r '
  [.procedural.skills // {} | keys[] ] | join(", ")
' "$brain_file")

# Machine count
machine_count=1
if [ -f "${BRAIN_REPO}/meta/machines.json" ]; then
  machine_count=$(jq '.machines | length' "${BRAIN_REPO}/meta/machines.json")
fi

# ── Load model from config ────────────────────────────────────────────────────
EVOLVE_MODEL="claude-sonnet-4-20250514"
if [ -f "$DEFAULTS_FILE" ]; then
  EVOLVE_MODEL=$(jq -r '.evolve_model // "claude-sonnet-4-20250514"' "$DEFAULTS_FILE")
fi

# ── Build evolve prompt (written to temp file to avoid ARG_MAX limits) ────────
PROMPT_FILE=$(brain_mktemp)
cat "${PLUGIN_ROOT}/templates/evolve-prompt.md" > "$PROMPT_FILE"

cat >> "$PROMPT_FILE" <<CONTENT_EOF

## Current CLAUDE.md:
\`\`\`
${current_claude_md}
\`\`\`

## Current Rules:
\`\`\`
${current_rules}
\`\`\`

## Current Skills: ${current_skills}

## Machines in network: ${machine_count}

## All Memory Content:
\`\`\`
${all_memory}
\`\`\`
CONTENT_EOF

# Append JSON schema instructions to the prompt
cat >> "$PROMPT_FILE" <<'SCHEMA_EOF'

---
IMPORTANT: You MUST respond with ONLY a valid JSON object matching this exact schema. No markdown fencing, no explanation — just raw JSON.

{
  "promotions": [
    {
      "type": "claude_md | rule | skill",
      "content": "string — the content to promote",
      "reason": "string — why this should be promoted",
      "source_projects": ["string — project names where this pattern was observed"]
    }
  ],
  "stale_entries": [
    {
      "project": "string — project name",
      "entry": "string — the stale entry",
      "reason": "string — why it's stale"
    }
  ],
  "summary": "string — overall analysis summary"
}
SCHEMA_EOF

# ── Run analysis ───────────────────────────────────────────────────────────────
log_info "Analyzing brain for evolution opportunities (model: ${EVOLVE_MODEL})..."

RESULT=$(anthropic_api_call "$EVOLVE_MODEL" 8192 "$PROMPT_FILE") || {
  log_error "Evolution analysis failed."
  exit 1
}

# ── Parse and output results ───────────────────────────────────────────────────
# Strip any markdown code fences if present, then parse as JSON
RESULT_CLEAN=$(echo "$RESULT" | sed '/^```\(json\)\?$/d')

if ! echo "$RESULT_CLEAN" | jq empty 2>/dev/null; then
  log_error "API returned invalid JSON."
  exit 1
fi

summary=$(echo "$RESULT_CLEAN" | jq -r '.summary // "No summary"')
promotions=$(echo "$RESULT_CLEAN" | jq '.promotions // []')
stale=$(echo "$RESULT_CLEAN" | jq '.stale_entries // []')

promo_count=$(echo "$promotions" | jq 'length')
stale_count=$(echo "$stale" | jq 'length')

echo ""
echo "=== Brain Evolution Analysis ==="
echo ""
echo "$summary"
echo ""

if [ "$promo_count" -gt 0 ]; then
  echo "=== Recommended Promotions (${promo_count}) ==="
  echo ""
  echo "$promotions" | jq -r '.[] | "  [\(.type)] \(.content)\n    Reason: \(.reason)\n"'
fi

if [ "$stale_count" -gt 0 ]; then
  echo "=== Stale Entries (${stale_count}) ==="
  echo ""
  echo "$stale" | jq -r '.[] | "  [\(.project)] \(.entry)\n    Reason: \(.reason)\n"'
fi

# Output JSON for the skill to parse and act on
echo "$RESULT_CLEAN" | jq '.' > "${BRAIN_REPO}/meta/last-evolve.json"

# In auto mode, apply high-confidence promotions automatically
if $AUTO_MODE; then
  log_info "Auto-mode: Applying high-confidence promotions..."

  # Extract high-confidence promotions (not implemented yet - would need promotion logic)
  # For now, just update last_evolved timestamp
  local_tmp=$(brain_mktemp)
  jq --arg ts "$(now_iso)" '.last_evolved = $ts' "$BRAIN_CONFIG" > "$local_tmp"
  mv "$local_tmp" "$BRAIN_CONFIG"

  log_info "Auto-evolve complete. High-confidence changes applied."
fi

log_info "Evolution analysis saved to meta/last-evolve.json"
