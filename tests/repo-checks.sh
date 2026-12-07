#!/usr/bin/env bash
# Repo rules as tests. Each check_* takes a repo root and prints "<check>: <path>: <why>" per
# violation, returning 1 if there was any. They run on the real tree, which must pass, and on
# fixtures planted in a temp dir, each of which must fail with its check's name.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILTIN_NAMES="$ROOT/tests/builtin-names.txt"
DESC_CEILINGS="$ROOT/tests/description-ceilings.txt"
WORK="$(mktemp -d)"
CASES=0
trap 'find "$WORK" -depth -delete' EXIT

# Descriptions are held to 300 chars each; auto-invoked skills are held to DESC_TOTAL_MAX in total
# (manual-only skills with both disable-model-invocation: true and Codex allow_implicit_invocation:
# false stay out of the auto-invoked sum, while still obeying DESC_MAX_CHARS). Over-cap legacy
# descriptions are pinned in description-ceilings.txt. Loaded skill bodies and references are
# measured below; only the always-on rules file has a hard context budget. Its first two lines are
# fixed rules.
DESC_MAX_CHARS=300
DESC_TOTAL_MAX=2710
RULES_MAX_LINES=200
RULES_MAX_BYTES=20480
RULES_LINE1='^- KISS'
RULES_LINE2='^- Your job is not to agree with me'
# Retired policy wording: the old frontier reservation and the human-merge default. "authorized
# owner" alone stays legal: it also names who decides a trade-off, which is not a merge.
RETIRED_WORDING="reserve (the )?frontier|(never|not|don't) (arm|enable) auto-?merge|human'?s? (job|merge|review)"
RETIRED_WORDING+="|owner (merges|has merged)|wait(s|ing)? for a human|awaiting human|authori[sz]ed human|human ownership"
AGENT_BODY_LINES_MAX=40
AGENT_MODELS="sonnet opus haiku fable inherit"
AGENT_EFFORTS="low medium high xhigh max"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; CASES=$((CASES + 1)); }

rep() { echo "$1: ${3#"$2"/}: $4" >&2; }
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
skill_files() { find "$1/skills" -name SKILL.md 2>/dev/null | sort; }

# Folded value of a top-level frontmatter key; status 2 if there is no closed frontmatter block.
fm_field() {
  awk -v key="$2" '
    { sub(/\r$/, "") }
    NR == 1 && $0 != "---" { exit 2 }
    NR == 1 { next }
    $0 == "---" { closed = 1; exit }
    /^[A-Za-z_-]+:/ { cur = $0; sub(/:.*/, "", cur); on = (cur == key)
                      if (on) { v = $0; sub(/^[^:]*:[ \t]*/, "", v) }
                      next }
    on && /^[ \t]/ { t = $0; sub(/^[ \t]+/, "", t); v = (v == "" ? t : v " " t) }
    END {
      if (!closed) exit 2
      sub(/^[>|][-+]?[ \t]*/, "", v)
      if (v ~ /^".*"$/ || v ~ /^\047.*\047$/) v = substr(v, 2, length(v) - 2)
      print v
    }' "$1"
}

body_words() { awk 'NR == 1 && $0 == "---" { fm = 1; next } fm && $0 == "---" { fm = 0; next } !fm' "$1" | wc -w; }
body_lines() { awk 'NR == 1 && $0 == "---" { fm = 1; next } fm && $0 == "---" { fm = 0; next } !fm { n++ } END { print n + 0 }' "$1"; }
in_list() { case " $2 " in *" $1 "*) [ -n "$1" ] ;; *) return 1 ;; esac; }

check_frontmatter() {
  local root="$1" bad=0 file name dir
  while IFS= read -r file; do
    dir="${file%/SKILL.md}"
    dir="${dir##*/}"
    if ! name="$(fm_field "$file" name)"; then
      rep skill-frontmatter "$root" "$file" "missing or unterminated frontmatter"; bad=1; continue
    fi
    [ -n "$name" ] || { rep skill-frontmatter "$root" "$file" "no name:"; bad=1; }
    [ "$name" = "$dir" ] || { rep skill-frontmatter "$root" "$file" "name '$name' is not the directory name '$dir'"; bad=1; }
    [ -n "$(fm_field "$file" description)" ] || { rep skill-frontmatter "$root" "$file" "no description:"; bad=1; }
  done < <(skill_files "$root")
  return "$bad"
}

claude_manual() { [ "$(fm_field "$1" disable-model-invocation 2>/dev/null || true)" = true ]; }
codex_manual() { ! grep -q 'allow_implicit_invocation: *true' "${1%/SKILL.md}/agents/openai.yaml" 2>/dev/null \
  && grep -qx 'policy:' "${1%/SKILL.md}/agents/openai.yaml" 2>/dev/null \
  && grep -qx '  allow_implicit_invocation: false' "${1%/SKILL.md}/agents/openai.yaml"; }
is_manual_only() { claude_manual "$1" && codex_manual "$1"; }

check_manual_parity() {
  local root="$1" bad=0 file cl cx
  while IFS= read -r file; do
    cl=0; cx=0
    claude_manual "$file" && cl=1 || true
    codex_manual "$file" && cx=1 || true
    if [ "$cl" -eq 1 ] && [ "$cx" -eq 0 ]; then
      rep manual-parity "$root" "$file" "disable-model-invocation: true without policy.allow_implicit_invocation: false in agents/openai.yaml"; bad=1
    elif [ "$cl" -eq 0 ] && [ "$cx" -eq 1 ]; then
      rep manual-parity "$root" "$file" "agents/openai.yaml policy.allow_implicit_invocation: false without disable-model-invocation: true"; bad=1
    fi
  done < <(skill_files "$root")
  return "$bad"
}

check_descriptions() {
  local root="$1" bad=0 file name desc cap pinned total=0
  while IFS= read -r file; do
    name="$(fm_field "$file" name)" || continue
    desc="$(fm_field "$file" description)" || continue
    cap="$DESC_MAX_CHARS"
    pinned="$(awk -v n="$name" '$1 == n { print $2 }' "$DESC_CEILINGS")"
    [ -z "$pinned" ] || [ "$pinned" -le "$cap" ] || cap="$pinned"
    if ! is_manual_only "$file"; then
      total=$((total + ${#desc}))
    fi
    [ "${#desc}" -le "$cap" ] || { rep description-length "$root" "$file" "${#desc} chars > $cap"; bad=1; }
  done < <(skill_files "$root")
  [ "$total" -le "$DESC_TOTAL_MAX" ] || { rep description-total "$root" "$root/skills" "$total chars > $DESC_TOTAL_MAX"; bad=1; }
  return "$bad"
}

# A SKILL.md path-like token must exist: ../x and references/x beside the skill, scripts/x beside
# it or at the repo root, and an installed ~/.<tool>/skills/<skill>/x in that skill's directory.
resolves() {
  local root="$1" dir="$2" tok="$3" after skill found
  case "$tok" in
    [~]/.*)
      after="${tok#*/skills*/}"
      skill="${after%%/*}"
      found="$(find "$root/skills" -type d -name "$skill" -exec test -f '{}/SKILL.md' ';' -print | head -1)"
      [ -n "$found" ] && [ -e "$found${after#"$skill"}" ] ;;
    scripts/*) [ -e "$dir/$tok" ] || [ -e "$root/$tok" ] ;;
    *) [ -e "$dir/$tok" ] ;;
  esac
}

check_references() {
  local root="$1" bad=0 file tok
  while IFS= read -r file; do
    while IFS= read -r tok; do
      resolves "$root" "${file%/*}" "$tok" || { rep skill-reference "$root" "$file" "dangling $tok"; bad=1; }
    done < <(tr -c 'A-Za-z0-9_./~-' '\n' < "$file" | sed 's/[.]*$//' \
      | grep -E '^(~/\.[a-z]+/skills[a-z-]*/[^/]+/.|\.\./|references/.|scripts/.)' | sort -u || true)
  done < <(skill_files "$root")
  return "$bad"
}

check_builtin_names() {
  local root="$1" bad=0 file name builtin
  builtin="$(sed 's/#.*//' "$BUILTIN_NAMES" | awk 'NF { print tolower($1) }')"
  while IFS= read -r file; do
    for name in "${file%/SKILL.md}" "$(fm_field "$file" name || true)"; do
      name="${name##*/}"
      ! printf '%s\n' "$builtin" | grep -qxF -- "$(lower "$name")" \
        || { rep builtin-name "$root" "$file" "'$name' is a built-in Claude Code or Codex name"; bad=1; }
    done
  done < <(skill_files "$root")
  while IFS= read -r file; do
    for name in "$(basename "$file" .md)" "$(fm_field "$file" name || true)"; do
      ! printf '%s\n' "$builtin" | grep -qxF -- "$(lower "$name")" \
        || { rep builtin-name "$root" "$file" "agent '$name' is a built-in Claude Code or Codex name"; bad=1; }
    done
  done < <(find "$root" \( -name .git -o -name .worktrees -o -name worktrees \) -prune -o -type f -path '*/agents/*.md' -print)
  return "$bad"
}

# Claude Code subagent definitions, agents/<name>.md. Model and effort are pinned to the aliases
# and levels Claude Code documents, so a typo or another vendor's model fails here instead of
# being ignored or falling back at spawn time.
check_agents() {
  local root="$1" bad=0 file stem name model effort lines
  while IFS= read -r file; do
    stem="$(basename "$file" .md)"
    if ! name="$(fm_field "$file" name)"; then
      rep agent-frontmatter "$root" "$file" "missing or unterminated frontmatter"; bad=1; continue
    fi
    [ "$name" = "$stem" ] || { rep agent-frontmatter "$root" "$file" "name '$name' is not the file name '$stem'"; bad=1; }
    [ -n "$(fm_field "$file" description)" ] || { rep agent-frontmatter "$root" "$file" "no description:"; bad=1; }
    model="$(fm_field "$file" model)"
    in_list "$model" "$AGENT_MODELS" || { rep agent-frontmatter "$root" "$file" "model '$model' is not one of: $AGENT_MODELS"; bad=1; }
    effort="$(fm_field "$file" effort)"
    in_list "$effort" "$AGENT_EFFORTS" || { rep agent-frontmatter "$root" "$file" "effort '$effort' is not one of: $AGENT_EFFORTS"; bad=1; }
    lines="$(body_lines "$file")"
    [ "$lines" -le "$AGENT_BODY_LINES_MAX" ] || { rep agent-body "$root" "$file" "$lines lines > $AGENT_BODY_LINES_MAX"; bad=1; }
  done < <(find "$root/agents" -maxdepth 1 -name '*.md' 2>/dev/null | sort)
  return "$bad"
}

# The reviewer is read-only by allowlist: a denylist would leave it the Agent tool (so a spawned
# general-purpose subagent could edit) and every state-changing tool it inherits.
check_reviewer_tools() {
  local root="$1" file="$1/agents/reviewer.md" bad=0 tools tool
  [ -f "$file" ] || { rep reviewer-tools "$root" "$file" "missing"; return 1; }
  tools="$(fm_field "$file" tools | tr -d ' ')"
  [ -n "$tools" ] || { rep reviewer-tools "$root" "$file" "no tools: allowlist, so it inherits every tool"; return 1; }
  for tool in Edit Write NotebookEdit Agent Task; do
    case ",$tools," in
      *",$tool,"* | *",$tool("*) rep reviewer-tools "$root" "$file" "tools: allows $tool"; bad=1 ;;
    esac
  done
  return "$bad"
}

check_budgets() {
  local root="$1" bad=0 lines bytes rules="$1/rules/global.md"
  [ -f "$rules" ] || { rep budget-rules "$root" "$rules" "missing"; return 1; }
  lines=$(($(awk 'END { print NR }' "$rules")))
  bytes=$(($(wc -c < "$rules")))
  [ "$lines" -le "$RULES_MAX_LINES" ] || { rep budget-rules "$root" "$rules" "$lines lines > $RULES_MAX_LINES"; bad=1; }
  [ "$bytes" -le "$RULES_MAX_BYTES" ] || { rep budget-rules "$root" "$rules" "$bytes bytes > $RULES_MAX_BYTES"; bad=1; }
  return "$bad"
}

# Loaded documents enter context only when used, so report their size without rejecting them.
# The always-on rules budget remains enforced by check_budgets.
report_loaded_doc_sizes() {
  local root="$1" file words=0 refs
  while IFS= read -r file; do words=$((words + $(body_words "$file"))); done < <(skill_files "$root")
  refs=$(($(find "$root/skills" -path '*/references/*' -type f -exec cat {} + 2>/dev/null | wc -c)))
  printf 'INFO: loaded skill bodies: %s words; references: %s bytes\n' "$words" "$refs"
}

check_old_subagent_cap() {
  local hit
  hit="$(grep -nEi 'at most (\*\*)?three(\*\*)? subagents|more than (\*\*)?six' "$1/rules/global.md" || true)"
  [ -z "$hit" ] || { rep old-subagent-cap "$1" "$1/rules/global.md" "retired cap wording is back (line ${hit%%:*})"; return 1; }
}

check_rules_order() {
  local rules="$1/rules/global.md" bad=0
  sed -n 1p "$rules" | grep -qE "$RULES_LINE1" || { rep rules-order "$1" "$rules" "line 1 is not the KISS rule"; bad=1; }
  sed -n 2p "$rules" | grep -qE "$RULES_LINE2" || { rep rules-order "$1" "$rules" "line 2 is not the push-back rule"; bad=1; }
  return "$bad"
}

check_retired_wording() {
  local hit
  hit="$(grep -rnIiE --exclude-dir=.git --exclude-dir=.worktrees --exclude-dir=worktrees --exclude-dir=tests -- "$RETIRED_WORDING" "$1" | head -1 || true)"
  [ -z "$hit" ] || { rep retired-wording "$1" "${hit%%:*}" "retired policy wording is back: ${hit#*:}"; return 1; }
}

is_shell_script() { [ -f "$1" ] && [ -x "$1" ] && head -1 "$1" | grep -qE '^#!.*(ba)?sh( |$)'; }

check_shell_scripts() {
  local root="$1" bad=0 file out
  command -v shellcheck >/dev/null || fail "shellcheck is required"
  while IFS= read -r file; do
    is_shell_script "$file" || continue
    out="$(bash -n "$file" 2>&1)" || { rep shell-syntax "$root" "$file" "$out"; bad=1; continue; }
    out="$(shellcheck --severity=error "$file" 2>&1)" || { rep shell-lint "$root" "$file" "$out"; bad=1; }
  done < <(find "$root/scripts" "$root/hooks" "$root/githooks" "$root/skills" -type f \( -path '*/scripts/*' -o -path '*/hooks/*' -o -path '*/githooks/*' \) 2>/dev/null | sort)
  return "$bad"
}

CHECKS="check_frontmatter check_manual_parity check_descriptions check_references check_builtin_names check_agents check_reviewer_tools check_budgets check_old_subagent_cap check_rules_order check_retired_wording check_shell_scripts"

passes() { # passes WHAT CHECK ROOT
  local out
  out="$("$2" "$3" 2>&1)" || fail "$1: $out"
  pass "$1"
}

must_fail() { # must_fail WHAT EXPECTED CHECK ROOT: EXPECTED is the "<check>: <path>" prefix
  local out
  if out="$("$3" "$4" 2>&1)"; then fail "$1: the guard accepted the planted fixture"; fi
  case "$out" in *"$2"*) pass "$1" ;; *) fail "$1: wanted '$2' in: $out" ;; esac
}

mkskill() { # mkskill ROOT NAME DESCRIPTION [BODY]
  mkdir -p "$1/skills/$2"
  printf -- '---\nname: %s\ndescription: %s\n---\n%s\n' "$2" "$3" "${4:-Body.}" > "$1/skills/$2/SKILL.md"
}

mkagent() { # mkagent ROOT FILE NAME MODEL EFFORT DESCRIPTION BODY_LINES [TOOLS]; an empty DESCRIPTION omits the key
  mkdir -p "$1/agents"
  {
    printf -- '---\nname: %s\nmodel: %s\neffort: %s\n' "$3" "$4" "$5"
    [ -z "$6" ] || printf 'description: %s\n' "$6"
    [ -z "${8:-}" ] || printf 'tools: %s\n' "$8"
    printf -- '---\n'
    awk -v n="$7" 'BEGIN { for (i = 0; i < n; i++) print "line" }'
  } > "$1/agents/$2.md"
}

GOOD="$WORK/good"
mkskill "$GOOD" acme-widget "Builds acme widgets." "Run scripts/widget, read references/notes.md, see ~/.claude/skills/acme-widget/SKILL.md."
mkagent "$GOOD" scribe scribe sonnet medium "Writes things." "$AGENT_BODY_LINES_MAX"
mkagent "$GOOD" reviewer reviewer opus high "Reviews things." 5 "Read, Grep, Glob, Bash, WebFetch, WebSearch"
mkdir -p "$GOOD/rules" "$GOOD/scripts" "$GOOD/skills/acme-widget/references"
printf -- '- KISS first.\n- Your job is not to agree with me.\n' > "$GOOD/rules/global.md"
printf '#!/usr/bin/env bash\necho ok\n' > "$GOOD/scripts/widget"
printf 'notes\n' > "$GOOD/skills/acme-widget/references/notes.md"
mkdir "$GOOD/skills/acme-widget/scripts"
printf '#!/usr/bin/env bash\necho ok\n' > "$GOOD/skills/acme-widget/scripts/helper"
chmod +x "$GOOD/scripts/widget" "$GOOD/skills/acme-widget/scripts/helper"

plant() { cp -R "$GOOD" "$WORK/$1"; }

for check in $CHECKS; do
  passes "$check passes on the current tree" "$check" "$ROOT"
  passes "$check passes on the unplanted fixture" "$check" "$GOOD"
done

printf -- '---\nname: plain\ndescription: "quoted"\n---\n' > "$WORK/plain.md"
printf -- '---\nname: folded\ndescription: >-\n  aaaa bbbb\r\n  cccc\n---\n' > "$WORK/folded.md"
[ "$(fm_field "$WORK/plain.md" description)" = quoted ] || fail "frontmatter parser: quoted value"
[ "$(fm_field "$WORK/folded.md" description)" = "aaaa bbbb cccc" ] || fail "frontmatter parser: folded value"
pass "frontmatter parser reads quoted and folded values"

plant no-frontmatter; printf 'no frontmatter\n' > "$WORK/no-frontmatter/skills/acme-widget/SKILL.md"
must_fail "missing frontmatter" "skill-frontmatter: skills/acme-widget/SKILL.md" check_frontmatter "$WORK/no-frontmatter"
plant wrong-name; mkskill "$WORK/wrong-name" wrong-dir "Mismatch."
sed -i.bak 's/^name: wrong-dir/name: other/' "$WORK/wrong-name/skills/wrong-dir/SKILL.md"
must_fail "name differing from the directory" "is not the directory name 'wrong-dir'" check_frontmatter "$WORK/wrong-name"

plant desc-301; mkskill "$WORK/desc-301" widget-301 "$(printf 'x%.0s' $(seq 301))"
must_fail "301-char description" "description-length: skills/widget-301/SKILL.md: 301 chars > 300" check_descriptions "$WORK/desc-301"
plant desc-300; mkskill "$WORK/desc-300" widget-300 "$(printf 'x%.0s' $(seq 300))"
passes "300-char description" check_descriptions "$WORK/desc-300"
plant desc-total
for i in $(seq 1 $((DESC_TOTAL_MAX / 300 + 1))); do mkskill "$WORK/desc-total" "widget-$i" "$(printf 'x%.0s' $(seq 300))"; done
must_fail "descriptions over the total" "description-total" check_descriptions "$WORK/desc-total"

plant manual-claude-only
mkdir -p "$WORK/manual-claude-only/skills/only-claude"
printf -- '---\nname: only-claude\ndescription: Manual skill.\ndisable-model-invocation: true\n---\nBody.\n' > "$WORK/manual-claude-only/skills/only-claude/SKILL.md"
must_fail "disable-model-invocation without Codex opt-out" "manual-parity: skills/only-claude/SKILL.md" check_manual_parity "$WORK/manual-claude-only"

plant manual-codex-only
mkskill "$WORK/manual-codex-only" only-codex "Manual skill."
mkdir -p "$WORK/manual-codex-only/skills/only-codex/agents"
printf 'policy:\n  allow_implicit_invocation: false\n' > "$WORK/manual-codex-only/skills/only-codex/agents/openai.yaml"
must_fail "Codex opt-out without disable-model-invocation" "manual-parity: skills/only-codex/SKILL.md" check_manual_parity "$WORK/manual-codex-only"

plant manual-budget
for i in $(seq 1 $((DESC_TOTAL_MAX / 300))); do mkskill "$WORK/manual-budget" "auto-$i" "$(printf 'x%.0s' $(seq 300))"; done
rm -rf "$WORK/manual-budget/skills/acme-widget"
mkdir -p "$WORK/manual-budget/skills/manual-ok/agents"
printf -- '---\nname: manual-ok\ndescription: %s\ndisable-model-invocation: true\n---\nBody.\n' "$(printf 'm%.0s' $(seq 300))" > "$WORK/manual-budget/skills/manual-ok/SKILL.md"
printf 'policy:\n  allow_implicit_invocation: false\n' > "$WORK/manual-budget/skills/manual-ok/agents/openai.yaml"
passes "paired manual-only skill passes parity" check_manual_parity "$WORK/manual-budget"
passes "paired manual-only skill is excluded from auto-invoked total budget" check_descriptions "$WORK/manual-budget"
printf -- '---\nname: manual-ok\ndescription: %s\ndisable-model-invocation: true\n---\nBody.\n' "$(printf 'm%.0s' $(seq 301))" > "$WORK/manual-budget/skills/manual-ok/SKILL.md"
must_fail "paired manual-only skill still obeys 300-char limit" "description-length: skills/manual-ok/SKILL.md: 301 chars > 300" check_descriptions "$WORK/manual-budget"
printf 'policy:\n  allow_implicit_invocation: true\n  allow_implicit_invocation: false\n' > "$WORK/manual-budget/skills/manual-ok/agents/openai.yaml"
must_fail "true alongside false fails parity" "manual-parity: skills/manual-ok/SKILL.md" check_manual_parity "$WORK/manual-budget"

plant dangling; printf 'Run scripts/foo.\n' >> "$WORK/dangling/skills/acme-widget/SKILL.md"
must_fail "dangling scripts/foo reference" "skill-reference: skills/acme-widget/SKILL.md: dangling scripts/foo" check_references "$WORK/dangling"
plant dangling-skill; printf 'See ~/.claude/skills/zebra-skill/SKILL.md.\n' >> "$WORK/dangling-skill/skills/acme-widget/SKILL.md"
must_fail "dangling installed-skill reference" "dangling ~/.claude/skills/zebra-skill/SKILL.md" check_references "$WORK/dangling-skill"

plant builtin-review; mkskill "$WORK/builtin-review" review "Reviews."
must_fail "skill named review" "builtin-name: skills/review/SKILL.md: 'review'" check_builtin_names "$WORK/builtin-review"
plant builtin-plan; mkskill "$WORK/builtin-plan" Plan "Plans."
must_fail "skill named Plan" "builtin-name: skills/Plan/SKILL.md: 'Plan'" check_builtin_names "$WORK/builtin-plan"
plant builtin-agent; mkagent "$WORK/builtin-agent" Explore Explore sonnet medium "Explores." 5
must_fail "agent named Explore" "agent 'Explore'" check_builtin_names "$WORK/builtin-agent"

plant agent-builtin-name; mkagent "$WORK/agent-builtin-name" scribe Explore sonnet medium "Writes things." 5
must_fail "agent frontmatter name Explore" "builtin-name: agents/scribe.md: agent 'Explore'" check_builtin_names "$WORK/agent-builtin-name"
must_fail "agent frontmatter name differing from the file" "name 'Explore' is not the file name 'scribe'" check_agents "$WORK/agent-builtin-name"
plant agent-model; mkagent "$WORK/agent-model" scribe scribe gpt-5 medium "Writes things." 5
must_fail "agent model gpt-5" "agent-frontmatter: agents/scribe.md: model 'gpt-5'" check_agents "$WORK/agent-model"
plant agent-no-model; mkagent "$WORK/agent-no-model" scribe scribe "" medium "Writes things." 5
must_fail "agent without a model" "agent-frontmatter: agents/scribe.md: model ''" check_agents "$WORK/agent-no-model"
plant agent-effort; mkagent "$WORK/agent-effort" scribe scribe sonnet extreme "Writes things." 5
must_fail "agent effort extreme" "agent-frontmatter: agents/scribe.md: effort 'extreme'" check_agents "$WORK/agent-effort"
plant agent-no-description; mkagent "$WORK/agent-no-description" scribe scribe sonnet medium "" 5
must_fail "agent without a description" "agent-frontmatter: agents/scribe.md: no description" check_agents "$WORK/agent-no-description"
plant agent-long-body; mkagent "$WORK/agent-long-body" scribe scribe sonnet medium "Writes things." $((AGENT_BODY_LINES_MAX + 1))
must_fail "agent body of 41 lines" "agent-body: agents/scribe.md: 41 lines > 40" check_agents "$WORK/agent-long-body"
plant agent-no-frontmatter; printf 'no frontmatter\n' > "$WORK/agent-no-frontmatter/agents/scribe.md"
must_fail "agent without frontmatter" "agent-frontmatter: agents/scribe.md: missing or unterminated" check_agents "$WORK/agent-no-frontmatter"

for tool in Agent Edit Write NotebookEdit; do
  plant "reviewer-$tool"; mkagent "$WORK/reviewer-$tool" reviewer reviewer opus high "Reviews things." 5 "Read, Grep, Bash, $tool"
  must_fail "reviewer whose tools include $tool" "reviewer-tools: agents/reviewer.md: tools: allows $tool" check_reviewer_tools "$WORK/reviewer-$tool"
done
plant reviewer-no-tools; mkagent "$WORK/reviewer-no-tools" reviewer reviewer opus high "Reviews things." 5
must_fail "reviewer without a tools allowlist" "reviewer-tools: agents/reviewer.md: no tools: allowlist" check_reviewer_tools "$WORK/reviewer-no-tools"
plant reviewer-missing; rm "$WORK/reviewer-missing/agents/reviewer.md"
must_fail "missing reviewer" "reviewer-tools: agents/reviewer.md: missing" check_reviewer_tools "$WORK/reviewer-missing"

plant large-loaded-docs
awk 'BEGIN { for (i = 0; i < 13000; i++) print "w" }' >> "$WORK/large-loaded-docs/skills/acme-widget/SKILL.md"
head -c 42000 /dev/zero | tr '\0' x > "$WORK/large-loaded-docs/skills/acme-widget/references/big.md"
passes "large loaded documents do not exceed the always-on rules budget" check_budgets "$WORK/large-loaded-docs"
sizes="$(report_loaded_doc_sizes "$WORK/large-loaded-docs")"
[[ "$sizes" == *"13006 words; references: 42006 bytes" ]] || fail "loaded document measurement: $sizes"
pass "large loaded documents are measured"
rules_lines() { awk -v n="$2" 'BEGIN { for (i = 0; i < n; i++) print "rule" }' >> "$WORK/$1/rules/global.md"; }
rules_bytes() { head -c "$2" /dev/zero | tr '\0' x >> "$WORK/$1/rules/global.md"; printf '\n' >> "$WORK/$1/rules/global.md"; }
# The design cap is spelled out here, not read from RULES_MAX_*, so changing either constant fails.
good_lines=$(($(wc -l < "$GOOD/rules/global.md"))); good_bytes=$(($(wc -c < "$GOOD/rules/global.md")))
plant at-rules-lines; rules_lines at-rules-lines $((200 - good_lines))
passes "rules/global.md at 200 lines" check_budgets "$WORK/at-rules-lines"
plant over-rules; rules_lines over-rules $((201 - good_lines))
must_fail "rules/global.md at 201 lines" "budget-rules: rules/global.md: 201 lines" check_budgets "$WORK/over-rules"
plant at-rules-bytes; rules_bytes at-rules-bytes $((20480 - good_bytes - 1))
passes "rules/global.md at 20480 bytes" check_budgets "$WORK/at-rules-bytes"
plant over-rules-bytes; rules_bytes over-rules-bytes $((20481 - good_bytes - 1))
must_fail "rules/global.md at 20481 bytes" "budget-rules: rules/global.md: 20481 bytes" check_budgets "$WORK/over-rules-bytes"
plant rules-no-eol; rules_lines rules-no-eol $((200 - good_lines)); printf 'rule' >> "$WORK/rules-no-eol/rules/global.md"
must_fail "rules/global.md at 201 lines, the last without a newline" "budget-rules: rules/global.md: 201 lines" check_budgets "$WORK/rules-no-eol"

plant rules-swapped; printf -- '- Your job is not to agree with me.\n- KISS first.\n' > "$WORK/rules-swapped/rules/global.md"
must_fail "rules lines 1 and 2 swapped" "rules-order: rules/global.md: line 1 is not the KISS rule" check_rules_order "$WORK/rules-swapped"
plant rules-titled; printf -- '# Rules\n- KISS first.\n- Your job is not to agree with me.\n' > "$WORK/rules-titled/rules/global.md"
must_fail "a title above the KISS rule" "rules-order: rules/global.md: line 1 is not the KISS rule" check_rules_order "$WORK/rules-titled"
plant rules-no-pushback; printf -- '- KISS first.\n- Be agreeable.\n' > "$WORK/rules-no-pushback/rules/global.md"
must_fail "push-back rule missing from line 2" "rules-order: rules/global.md: line 2 is not the push-back rule" check_rules_order "$WORK/rules-no-pushback"
i=0
for phrase in 'Delegate, but reserve the Frontier model for judging.' 'Reserve frontier for a hard judge step.' \
  'Open the PR (never arm auto-merge).' 'Do NOT arm auto-merge.' 'Never enable auto-merge.' "Don't arm automerge." \
  'Default to a human merge.' "Merging is the human's job." 'Report awaiting human review.' \
  'The owner merges under the runbook.' 'Then the authorised owner merges.' 'Once the owner has merged, clean up.' \
  'It waits for a human to merge.' 'Wait for a human before merging.' 'Waiting for a human.' \
  'Absent automation, wait for an authorised human review.' 'Status: awaiting human sign-off.' \
  'Needs an authorized human approval.' 'Default to human ownership.'; do
  i=$((i + 1)); plant "retired-$i"; printf '%s\n' "$phrase" >> "$WORK/retired-$i/skills/acme-widget/SKILL.md"
  must_fail "retired wording: $phrase" "retired-wording: skills/acme-widget/SKILL.md" check_retired_wording "$WORK/retired-$i"
done
plant retired-ok; printf 'Escalate to the authorized owner, who approves the trade-off.\n' >> "$WORK/retired-ok/skills/acme-widget/SKILL.md"
passes "a decision owner is not retired wording" check_retired_wording "$WORK/retired-ok"

plant old-cap-bold; printf 'Default to at most **three** subagents for a task.\n' >> "$WORK/old-cap-bold/rules/global.md"
must_fail "old cap phrase 'at most three subagents'" "old-subagent-cap: rules/global.md" check_old_subagent_cap "$WORK/old-cap-bold"
plant old-cap-six; printf 'More than six requires approval.\n' >> "$WORK/old-cap-six/rules/global.md"
must_fail "old cap phrase 'More than six'" "old-subagent-cap: rules/global.md" check_old_subagent_cap "$WORK/old-cap-six"

plant bad-syntax; printf '#!/usr/bin/env bash\nif then\n' > "$WORK/bad-syntax/scripts/broken"; chmod +x "$WORK/bad-syntax/scripts/broken"
must_fail "script with a syntax error" "shell-syntax: scripts/broken" check_shell_scripts "$WORK/bad-syntax"
plant bad-skill-script; printf '#!/usr/bin/env bash\nif then\n' > "$WORK/bad-skill-script/skills/acme-widget/scripts/helper"
must_fail "skill script with a syntax error" "shell-syntax: skills/acme-widget/scripts/helper" check_shell_scripts "$WORK/bad-skill-script"
plant bad-githook; mkdir "$WORK/bad-githook/githooks"; printf '#!/usr/bin/env bash\nif then\n' > "$WORK/bad-githook/githooks/commit-msg"; chmod +x "$WORK/bad-githook/githooks/commit-msg"
must_fail "githook with a syntax error" "shell-syntax: githooks/commit-msg" check_shell_scripts "$WORK/bad-githook"
plant bad-lint; printf '#!/usr/bin/env bash\nlocal x=1\n' > "$WORK/bad-lint/scripts/broken"; chmod +x "$WORK/bad-lint/scripts/broken"
must_fail "script with a shellcheck error" "shell-lint: scripts/broken" check_shell_scripts "$WORK/bad-lint"

report_loaded_doc_sizes "$ROOT"
echo "PASS: repo-checks ($CASES cases)"
