#!/bin/bash
# shellcheck source=/dev/null
source "${TERMINATOR_MODULE_SRC_DIR:-${BASH_SOURCE[0]%/*}}/__module__.sh"
source "${TERMINATOR_MODULE_SRC_DIR:-${BASH_SOURCE[0]%/*}}/command.sh"
source "${TERMINATOR_MODULE_SRC_DIR:-${BASH_SOURCE[0]%/*}}/logger.sh"

terminator::__module__::load || return 0

################################################################################
# Global state
################################################################################

# Root directory where fetched standup reports are cached as lexical markdown
# files, one subdirectory per standup id (overridable via env; not under
# ~/.terminator, which homesick symlinks into this repo).
TERMINATOR_GEEKBOT_CACHE_DIR="${TERMINATOR_GEEKBOT_CACHE_DIR:-${HOME}/.cache/terminator/geekbot}"

# TERMINATOR_GEEKBOT_STANDUP_ID (the default standup) and GEEKBOT_API_KEY (read
# by the geekbot CLI itself) come from the environment, e.g. a hooks/after
# script outside this repo, and are checked lazily at call time.

################################################################################
# Enable / disable
################################################################################

function terminator::geekbot::__enable__ {
  alias geekbot-get='terminator::geekbot::get'
  alias geekbot-cache='terminator::geekbot::cache'

  complete -F terminator::geekbot::__completion__ geekbot-get
  complete -F terminator::geekbot::__completion__ geekbot-cache
}

function terminator::geekbot::__disable__ {
  unalias geekbot-get 2>/dev/null
  unalias geekbot-cache 2>/dev/null

  complete -r geekbot-get 2>/dev/null
  complete -r geekbot-cache 2>/dev/null
}

################################################################################
# Internal functions
################################################################################

# Ensures the geekbot CLI is installed. Lazy: called at command time, never
# at enable time, so a missing CLI does not spam every new shell.
function terminator::geekbot::__require_geekbot__ {
  if ! terminator::command::exists geekbot; then
    terminator::logger::error 'geekbot CLI is required but not installed (e.g. mise use -g npm:geekbot-cli)'
    return 1
  fi
}

# Ensures jq is installed.
function terminator::geekbot::__require_jq__ {
  if ! terminator::command::exists jq; then
    terminator::logger::error 'jq is required but not installed'
    return 1
  fi
}

# Validates a calendar date: YYYY-MM-DD shape, month 01-12, and a day
# within the month, leap-aware including the century rule.
# Usage: __date_valid__ DATE
function terminator::geekbot::__date_valid__ {
  local __date_valid_result__
  terminator::geekbot::__date_next__ "$1" __date_valid_result__
}

# Computes the next calendar day of a YYYY-MM-DD date in pure bash:
# month lengths and leap years including the century rule. Returns 1 for
# anything that is not a valid calendar date.
# Usage: __date_next__ DATE [OUTPUT_VAR]
function terminator::geekbot::__date_next__ {
  local \
    __date_next_result__ \
    date="$1" \
    year \
    month \
    day \
    days

  [[ "${date}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || return 1

  year=$((10#${date:0:4}))
  month=$((10#${date:5:2}))
  day=$((10#${date:8:2}))

  case "${month}" in
    1 | 3 | 5 | 7 | 8 | 10 | 12) days=31 ;;
    4 | 6 | 9 | 11) days=30 ;;
    2)
      if ((year % 4 == 0 && (year % 100 != 0 || year % 400 == 0))); then
        days=29
      else
        days=28
      fi
      ;;
    *) return 1 ;;
  esac

  ((day >= 1 && day <= days)) || return 1

  day=$((day + 1))
  if ((day > days)); then
    day=1
    month=$((month + 1))
    if ((month > 12)); then
      month=1
      year=$((year + 1))
    fi
  fi

  __date_next_result__="$(printf '%04d-%02d-%02d' "${year}" "${month}" "${day}")"

  case "$#" in
    2) printf -v "$2" '%s' "${__date_next_result__}" ;;
    *) echo "${__date_next_result__}" ;;
  esac
}

# Prints today's local date as YYYY-MM-DD. A seam so tests can pin "today".
# Usage: __today__ [OUTPUT_VAR]
function terminator::geekbot::__today__ {
  local __today_result__

  __today_result__="$(date +%Y-%m-%d)"

  case "$#" in
    1) printf -v "$1" '%s' "${__today_result__}" ;;
    *) echo "${__today_result__}" ;;
  esac
}

# Formats a byte count for humans: bytes below 1024 print as NB, otherwise
# one decimal place plus K, M, or G.
# Usage: __human_size__ BYTES [OUTPUT_VAR]
function terminator::geekbot::__human_size__ {
  local \
    bytes="$1" \
    __human_size_result__

  if ((bytes < 1024)); then
    __human_size_result__="${bytes}B"
  elif ((bytes < 1048576)); then
    __human_size_result__="$((bytes / 1024)).$(((bytes % 1024) * 10 / 1024))K"
  elif ((bytes < 1073741824)); then
    __human_size_result__="$((bytes / 1048576)).$(((bytes % 1048576) * 10 / 1048576))M"
  else
    __human_size_result__="$((bytes / 1073741824)).$(((bytes % 1073741824) * 10 / 1073741824))G"
  fi

  case "$#" in
    2) printf -v "$2" '%s' "${__human_size_result__}" ;;
    *) echo "${__human_size_result__}" ;;
  esac
}

# Resolves the standup id: FLAG when given, else TERMINATOR_GEEKBOT_STANDUP_ID.
# Fails when neither is set or the id is not all digits, which also keeps it
# from escaping the cache dir as a path segment.
# Usage: __resolve_standup_id__ OUTPUT_VAR [FLAG]
function terminator::geekbot::__resolve_standup_id__ {
  local __resolve_standup_id_result__="${2:-${TERMINATOR_GEEKBOT_STANDUP_ID:-}}"

  if [[ -z "${__resolve_standup_id_result__}" ]]; then
    terminator::logger::error 'geekbot: no standup id (pass --standup-id or set TERMINATOR_GEEKBOT_STANDUP_ID)'
    return 1
  fi

  if ! [[ "${__resolve_standup_id_result__}" =~ ^[0-9]+$ ]]; then
    terminator::logger::error "geekbot: invalid standup id '${__resolve_standup_id_result__}' (expected digits)"
    return 1
  fi

  printf -v "$1" '%s' "${__resolve_standup_id_result__}"
}

# Prints the cache subdirectory for a standup id.
# Usage: __standup_dir__ STANDUP_ID [OUTPUT_VAR]
function terminator::geekbot::__standup_dir__ {
  local __standup_dir_result__="${TERMINATOR_GEEKBOT_CACHE_DIR%/}/$1"

  case "$#" in
    2) printf -v "$2" '%s' "${__standup_dir_result__}" ;;
    *) echo "${__standup_dir_result__}" ;;
  esac
}

# Runs a geekbot CLI command and captures its JSON envelope. The CLI prints
# both success and failure envelopes to stdout, so a call fails on a nonzero
# exit or on anything but {"ok": true}, logging the envelope's error message
# when there is one.
# Usage: __call__ OUTPUT_VAR ARGS...
function terminator::geekbot::__call__ {
  local \
    __call_out__="$1" \
    __call_result__ \
    rc \
    message

  shift

  __call_result__="$(geekbot "$@")"
  rc=$?

  if ((rc != 0)) \
    || [[ "$(jq -r '.ok // false' <<<"${__call_result__}" 2>/dev/null)" != true ]]; then
    message="$(jq -r '.error.message // empty' <<<"${__call_result__}" 2>/dev/null)"
    terminator::logger::error "geekbot $1 $2: ${message:-command failed (exit ${rc})}"
    return 1
  fi

  printf -v "${__call_out__}" '%s' "${__call_result__}"
}

# Refreshes DIR/team.json from geekbot team list, written atomically as the
# envelope's data object ({id, name, users: [...]}). A failed refresh keeps
# the cached copy, or leaves names to fall back to user ids when there is
# none, with a warning either way. Always returns 0: names are a nicety and
# never block a pull.
# Usage: __team_refresh__ DIR
function terminator::geekbot::__team_refresh__ {
  local \
    path="$1/team.json" \
    response \
    tmp

  if terminator::geekbot::__call__ response team list \
    && jq -e '.data.users | type == "array"' <<<"${response}" >/dev/null 2>&1; then
    tmp="${path}.tmp.$$.$RANDOM"
    if jq '.data' <<<"${response}" >"${tmp}" && mv "${tmp}" "${path}"; then
      return 0
    fi
    rm -f "${tmp}"
  fi

  if [[ -f "${path}" ]]; then
    terminator::logger::warning 'geekbot: team refresh failed; using cached team.json'
  else
    terminator::logger::warning 'geekbot: team refresh failed; names fall back to user ids'
  fi
  return 0
}

# Fetches every report for STANDUP_ID in [SINCE, UNTIL) as one JSON array.
# Bounds are YYYY-MM-DD UTC days sent as midnight UTC timestamps (the API
# treats since as inclusive and until as exclusive); an empty bound is
# open. Pages through metadata.next_cursor 100 at a time, stopping on an
# empty page, a missing cursor, or a repeated cursor. Returns 1 when any
# page fails.
# Usage: __reports__ OUTPUT_VAR STANDUP_ID [SINCE] [UNTIL]
function terminator::geekbot::__reports__ {
  local \
    __reports_out__="$1" \
    standup_id="$2" \
    since="${3:-}" \
    until="${4:-}" \
    cursor="" \
    previous="" \
    response \
    page \
    lines=""

  local -a args

  while :; do
    args=(report list --standup-id "${standup_id}" --view full --limit 100)
    [[ -n "${since}" ]] && args+=(--after "${since}T00:00:00Z")
    [[ -n "${until}" ]] && args+=(--before "${until}T00:00:00Z")
    [[ -n "${cursor}" ]] && args+=(--cursor "${cursor}")

    terminator::geekbot::__call__ response "${args[@]}" || return 1

    page="$(jq -c '.data[]?' <<<"${response}" 2>/dev/null)"
    [[ -n "${page}" ]] || break
    lines+="${lines:+$'\n'}${page}"

    previous="${cursor}"
    cursor="$(jq -r '.metadata.next_cursor // empty' <<<"${response}" 2>/dev/null)"
    if [[ -z "${cursor}" || "${cursor}" == "${previous}" ]]; then
      break
    fi
  done

  printf -v "${__reports_out__}" '%s' "$(jq -s '.' <<<"${lines}")"
}

# Resolves a report's author for display: "anonymous" for anonymous reports
# or a missing user_id, else the team member's realname, then username, then
# the raw user_id when the member is not in TEAM (a {users: [...]} object).
# Usage: __user_name__ REPORT TEAM [OUTPUT_VAR]
function terminator::geekbot::__user_name__ {
  local \
    team="${2:-}" \
    __user_name_result__

  [[ -n "${team}" ]] || team='{}'

  __user_name_result__="$(jq -r --argjson team "${team}" '
    def nonempty: select(type == "string" and length > 0);
    if (.is_anonymous == true) or ((.user_id // "") == "") then "anonymous"
    else
      .user_id as $uid
      | ([($team.users // [])[] | select(.id == $uid)] | first) as $u
      | first(($u.realname | nonempty), ($u.username | nonempty), $uid)
    end
  ' <<<"$1" 2>/dev/null)"

  case "$#" in
    3) printf -v "$3" '%s' "${__user_name_result__}" ;;
    *) echo "${__user_name_result__}" ;;
  esac
}

# Derives a report's lexical cache filename:
# <posted_at as YYYY-MM-DDTHH-MM-SS>Z__<report id>__<author slug>.md. The
# API returns posted_at in UTC, so its first 19 chars are the UTC wall
# time; a missing posted_at falls back to the epoch. The slug collapses
# non-alphanumeric runs to a hyphen, trims hyphens, truncates to 80 chars,
# and defaults to "anonymous"; it never contains underscores, so the name is
# exactly three double-underscore-separated segments plus .md.
# Usage: __cache_filename__ REPORT NAME [OUTPUT_VAR]
function terminator::geekbot::__cache_filename__ {
  local __cache_filename_result__

  __cache_filename_result__="$(jq -r --arg name "$2" '
    (if ((.posted_at // "") | length) >= 19
      then (.posted_at | .[0:19])
      else "1970-01-01T00:00:00" end) as $iso
    | ($name
      | gsub("[^A-Za-z0-9]+"; "-")
      | gsub("^-+|-+$"; "")
      | if length > 80 then .[0:80] | gsub("-+$"; "") else . end
      | if length == 0 then "anonymous" else . end) as $slug
    | "\($iso | gsub(":"; "-"))Z__\(.id // "")__\($slug).md"
  ' <<<"$1" 2>/dev/null)"

  case "$#" in
    3) printf -v "$3" '%s' "${__cache_filename_result__}" ;;
    *) echo "${__cache_filename_result__}" ;;
  esac
}

# Renders a report as the markdown cache entry: a frontmatter block, a
# "# <standup>: <author>, <date>" heading, then one "## <question>" section
# per answer. Questions flatten to one line; an empty answer renders as
# _(no answer)_. user_id is omitted when the report has none.
# Usage: __render_markdown__ REPORT NAME [OUTPUT_VAR]
function terminator::geekbot::__render_markdown__ {
  local __render_markdown_result__

  __render_markdown_result__="$(jq -r --arg name "$2" '
    (if ((.posted_at // "") | length) >= 19
      then (.posted_at | .[0:19])
      else "1970-01-01T00:00:00" end) as $iso
    | (.standup_name // "Standup") as $standup
    | [
        "---",
        "doc_type: standup_report",
        "id: \(.id // "")",
        "standup_id: \(.standup_id // "")",
        "standup_name: \($standup | tojson)",
        (if (.user_id // "") != "" then "user_id: \(.user_id)" else empty end),
        "user_name: \($name | tojson)",
        "posted_at: \($iso)Z",
        "---",
        "",
        "# \($standup): \($name), \($iso[0:10])",
        ((.answers // [])[]
          | "",
            "## \(.question // "(no question)" | gsub("\\s*\n\\s*"; " "))",
            "",
            (.answer // ""
              | if test("^\\s*$") then "_(no answer)_" else sub("\\s+$"; "") end))
      ]
    | join("\n")
  ' <<<"$1" 2>/dev/null)"

  [[ -n "${__render_markdown_result__}" ]] || return 1

  case "$#" in
    3) printf -v "$3" '%s' "${__render_markdown_result__}" ;;
    *) printf '%s\n' "${__render_markdown_result__}" ;;
  esac
}

# Writes a report's markdown entry into DIR atomically (tmp + mv), then
# removes any other entry for the same report id, e.g. one named after an
# author's old display name. Double underscores around the id keep report
# 123 from matching 1234. Writes the entry's absolute path to OUTPUT_VAR.
# Usage: __cache_write__ DIR REPORT TEAM [OUTPUT_VAR]
function terminator::geekbot::__cache_write__ {
  local \
    dir="$1" \
    report="$2" \
    team="$3" \
    id \
    name \
    filename \
    rendered \
    tmp \
    entry \
    __cache_write_path__

  id="$(jq -r '.id // empty' <<<"${report}" 2>/dev/null)"
  if ! [[ "${id}" =~ ^[0-9]+$ ]]; then
    terminator::logger::error 'geekbot: skipped a report with no usable id'
    return 1
  fi

  terminator::geekbot::__user_name__ "${report}" "${team}" name
  terminator::geekbot::__cache_filename__ "${report}" "${name}" filename
  __cache_write_path__="${dir}/${filename}"
  # $$ and $RANDOM keep concurrent writers from sharing a tmp path.
  tmp="${__cache_write_path__}.tmp.$$.$RANDOM"

  mkdir -p "${dir}"
  if terminator::geekbot::__render_markdown__ "${report}" "${name}" rendered \
    && printf '%s\n' "${rendered}" >"${tmp}" && mv "${tmp}" "${__cache_write_path__}"; then
    for entry in "${dir}"/*__"${id}"__*.md; do
      [[ -f "${entry}" ]] || continue
      [[ "${entry##*/}" != "${filename}" ]] || continue
      rm -f "${entry}"
    done
    if (($# == 4)); then
      printf -v "$4" '%s' "${__cache_write_path__}"
    fi
    return 0
  fi

  rm -f "${tmp}"
  terminator::logger::error "geekbot: failed to write cache entry for report '${id}'"
  return 1
}

# Echoes cached report ids in DIR that start with PREFIX, one per line,
# offline. The id is the second double-underscore-separated segment of
# <timestamp>Z__<id>__<slug>.md, matched literally against PREFIX. A PREFIX
# containing "/" never matches, so it cannot escape the cache dir.
# Usage: __cache_candidates__ DIR PREFIX
function terminator::geekbot::__cache_candidates__ {
  local \
    dir="$1" \
    token="$2" \
    entry \
    id

  [[ "${token}" != */* ]] || return 0

  for entry in "${dir}"/*__*__*.md; do
    [[ -f "${entry}" ]] || continue
    entry="${entry##*/}"
    id="${entry#*__}"
    id="${id%%__*}"
    [[ -n "${id}" ]] || continue
    [[ "${id}" == "${token}"* ]] || continue
    printf '%s\n' "${id}"
  done
}

# Collects the cache entries in DIR whose filename timestamp falls in
# [SINCE, UNTIL): absolute paths, one per line, oldest first, written to
# OUTPUT_VAR as newline-joined text. Bounds are compared lexically against
# the timestamp segment after normalizing (first 19 chars, colons to
# hyphens), so plain dates and ISO timestamps both work; an empty bound is
# open.
# Usage: __cache_entries_in_range__ OUTPUT_VAR DIR [SINCE] [UNTIL]
function terminator::geekbot::__cache_entries_in_range__ {
  local \
    __cache_entries_in_range_out__="$1" \
    dir="$2" \
    since="${3:-}" \
    until="${4:-}" \
    LC_ALL=C \
    entry \
    filename \
    ts \
    __cache_entries_in_range_result__=""

  since="${since:0:19}"
  since="${since//:/-}"
  until="${until:0:19}"
  until="${until//:/-}"

  for entry in "${dir}"/*__*__*.md; do
    [[ -f "${entry}" ]] || continue
    filename="${entry##*/}"
    ts="${filename%%__*}"
    # Strict bounds: from SINCE on, before UNTIL.
    if [[ -n "${since}" ]] && [[ "${ts}" < "${since}" ]]; then
      continue
    fi
    if [[ -n "${until}" ]] && [[ ! "${ts}" < "${until}" ]]; then
      continue
    fi
    __cache_entries_in_range_result__+="${__cache_entries_in_range_result__:+$'\n'}${entry}"
  done

  printf -v "${__cache_entries_in_range_out__}" '%s' "${__cache_entries_in_range_result__}"
}

# Pulls STANDUP_ID's reports in [SINCE, UNTIL) into its cache dir and prints
# each written entry's absolute path, oldest first. Refreshes team.json
# first so entries carry current names. Every returned report is rewritten,
# picking up edits; cached reports outside this run's results are left in
# place but not printed. Returns 1 when the report fetch or any write fails.
# Usage: __range_pull__ STANDUP_ID SINCE UNTIL
function terminator::geekbot::__range_pull__ {
  local \
    standup_id="$1" \
    since="$2" \
    until="$3" \
    dir \
    team='{}' \
    reports \
    report \
    path \
    paths="" \
    failure=0

  terminator::geekbot::__require_geekbot__ || return 1
  terminator::geekbot::__require_jq__ || return 1

  terminator::geekbot::__standup_dir__ "${standup_id}" dir
  if ! mkdir -p "${dir}"; then
    terminator::logger::error "geekbot: cannot create cache dir '${dir}'"
    return 1
  fi

  terminator::geekbot::__team_refresh__ "${dir}"
  if jq -e '.users | type == "array"' "${dir}/team.json" >/dev/null 2>&1; then
    team="$(jq -c '.' "${dir}/team.json")"
  fi

  terminator::geekbot::__reports__ reports "${standup_id}" "${since}" "${until}" || return 1

  while IFS= read -r report; do
    [[ -n "${report}" ]] || continue
    if terminator::geekbot::__cache_write__ "${dir}" "${report}" "${team}" path; then
      paths+="${paths:+$'\n'}${path}"
    else
      failure=1
    fi
  done < <(jq -c '.[]' <<<"${reports}")

  # Absolute paths, oldest first.
  [[ -n "${paths}" ]] && printf '%s\n' "${paths}" | LC_ALL=C sort
  ((failure == 0))
}

# Serves geekbot-cache --rm: resolves PREFIX to exactly one cached report in
# DIR and removes it. Returns 1 with an error when nothing or an ambiguous
# set matches.
# Usage: __cache_rm__ DIR PREFIX
function terminator::geekbot::__cache_rm__ {
  local \
    dir="$1" \
    token="$2" \
    candidates=() \
    entry

  while IFS= read -r entry; do
    candidates+=("${entry}")
  done < <(terminator::geekbot::__cache_candidates__ "${dir}" "${token}")

  if ((${#candidates[@]} == 0)); then
    terminator::logger::error "no cached report matches '${token}'"
    return 1
  elif ((${#candidates[@]} > 1)); then
    terminator::logger::error "ambiguous report prefix '${token}': ${candidates[*]}"
    return 1
  fi

  for entry in "${dir}"/*__"${candidates[0]}"__*.md; do
    [[ -f "${entry}" ]] || continue
    rm -f "${entry}"
    echo "Removed ${entry##*/}"
  done
  return 0
}

# Serves geekbot-cache --clear: removes every cached report in DIR, stale
# partial writes, and team.json, then prints the report count.
# Usage: __cache_clear__ DIR
function terminator::geekbot::__cache_clear__ {
  local \
    dir="$1" \
    entry \
    count=0

  for entry in "${dir}"/*.md; do
    [[ -f "${entry}" ]] && count=$((count + 1))
  done

  rm -f \
    "${dir}"/*.md \
    "${dir}"/*.md.tmp.* \
    "${dir}/team.json" \
    "${dir}"/team.json.tmp.*
  echo "Cleared ${count} cached report(s)"
}

# Serves the geekbot-cache default view: the cache dir line, one line per
# selected entry (timestamp, report id, a right-aligned size, author slug),
# and the total count and size.
# Usage: __cache_view__ DIR SELECTION
function terminator::geekbot::__cache_view__ {
  local \
    dir="$1" \
    selected="$2" \
    entry \
    filename \
    when \
    id \
    slug \
    bytes \
    size \
    count=0 \
    total=0 \
    width=0 \
    i

  local -a \
    heads=() \
    sizes=() \
    tails=()

  # Filenames carry posted_at with colons traded for hyphens; show the ISO
  # form the filename derives from: YYYY-MM-DDTHH:MMZ.
  while IFS= read -r entry; do
    [[ -n "${entry}" ]] || continue
    filename="${entry##*/}"
    when="${filename:0:10}T${filename:11:2}:${filename:14:2}Z"
    id="${filename#*__}"
    id="${id%%__*}"
    slug="${filename#*__*__}"
    slug="${slug%.md}"
    bytes="$(wc -c <"${entry}")"
    bytes="${bytes// /}"
    terminator::geekbot::__human_size__ "${bytes}" size
    ((${#size} > width)) && width="${#size}"
    heads+=("${when}  ${id}")
    sizes+=("${size}")
    tails+=("${slug}")
    count=$((count + 1))
    total=$((total + bytes))
  done <<<"${selected}"

  echo "Cache dir: ${dir}"

  # Sizes pad right up to the widest one so the columns after them line up.
  for i in "${!sizes[@]}"; do
    printf '%s  %*s  %s\n' "${heads[$i]}" "${width}" "${sizes[$i]}" "${tails[$i]}"
  done

  if ((count == 1)); then
    echo "1 report, $(terminator::geekbot::__human_size__ "${total}") total"
  else
    echo "${count} reports, $(terminator::geekbot::__human_size__ "${total}") total"
  fi
}

# Prints usage for a geekbot command. Usage: __usage__ COMMAND
function terminator::geekbot::__usage__ {
  case "$1" in
    geekbot-get)
      cat <<USAGE_TEXT
Usage: geekbot-get [OPTIONS]

  Pull Geekbot standup reports into the cache and print each written
  entry's absolute cache path, one per line, oldest first. With no dates,
  pulls today. Each run refreshes the team list first so entries carry
  current names, and rewrites every returned report so edits land.

  Options:
    --standup-id ID           Standup to pull (default:
                              \$TERMINATOR_GEEKBOT_STANDUP_ID)
    --on DATE                 Pull a single day (YYYY-MM-DD, default today)
    --since DATE              Pull reports from DATE on (YYYY-MM-DD)
    --until DATE              Pull reports before DATE (YYYY-MM-DD)
    -h, --help                Show this help

  --on and --since/--until are exclusive. Dates are UTC days; "today" is
  the local date. A failed team refresh falls back to the cached team
  list, or to raw user ids, with a warning.

  Cache entries are markdown files named YYYY-MM-DDTHH-MM-SSZ__id__name.md
  under one directory per standup. Each entry opens with a YAML
  frontmatter block (doc_type, id, standup_id, standup_name, user_id,
  user_name, posted_at), then a heading, then one section per question.

  Requires the geekbot CLI (GEEKBOT_API_KEY or geekbot auth) and jq.

  Cache dir: ${TERMINATOR_GEEKBOT_CACHE_DIR}/<standup-id>
USAGE_TEXT
      ;;
    geekbot-cache)
      cat <<USAGE_TEXT
Usage: geekbot-cache [OPTIONS]

  Show a standup's offline report library, oldest first: the cache dir
  and one line per entry. Works fully offline: no CLI, no key.

  Options:
    --standup-id ID           Standup to show (default:
                              \$TERMINATOR_GEEKBOT_STANDUP_ID)
    --path                    Print absolute entry paths only, one per
                              line, oldest first
    --on DATE                 Only entries from DATE (YYYY-MM-DD)
    --since DATE              Only entries from DATE on (YYYY-MM-DD or ISO)
    --until DATE              Only entries before DATE (YYYY-MM-DD or ISO)
    --rm PREFIX               Remove one cached report (report id prefix)
    --clear                   Remove every cached report and the team list
    -h, --help                Show this help

  A filter matching nothing is a valid empty result. --rm and --clear
  are exclusive with the other modes. Cached reports are regenerable
  with geekbot-get, so neither removal asks for confirmation.

  Cache dir: ${TERMINATOR_GEEKBOT_CACHE_DIR}/<standup-id>
USAGE_TEXT
      ;;
    *)
      terminator::logger::error "geekbot: no usage for '$1'"
      return 1
      ;;
  esac
}

################################################################################
# Public functions
################################################################################

# Pulls a standup's Geekbot reports into the cache and prints each written
# entry's absolute cache path, one per line, oldest first. --on DATE pulls a
# single day; --since/--until pull a range (strict bounds: from SINCE on,
# before UNTIL); with neither, pulls today. Dates are UTC days. The standup
# comes from --standup-id or TERMINATOR_GEEKBOT_STANDUP_ID.
function terminator::geekbot::get {
  local \
    standup_flag="" \
    standup_id \
    since="" \
    until="" \
    on="" \
    date

  while (($# != 0)); do
    case "$1" in
      --standup-id)
        shift
        if [[ -z "${1:-}" ]]; then
          terminator::logger::error 'geekbot-get --standup-id requires an id'
          return 1
        fi
        standup_flag="$1"
        ;;
      --since)
        shift
        if [[ -z "${1:-}" ]]; then
          terminator::logger::error 'geekbot-get --since requires a date'
          return 1
        fi
        since="$1"
        ;;
      --until)
        shift
        if [[ -z "${1:-}" ]]; then
          terminator::logger::error 'geekbot-get --until requires a date'
          return 1
        fi
        until="$1"
        ;;
      --on)
        shift
        if [[ -z "${1:-}" ]]; then
          terminator::logger::error 'geekbot-get --on requires a date'
          return 1
        fi
        on="$1"
        ;;
      -h | --help)
        terminator::geekbot::__usage__ geekbot-get
        return 0
        ;;
      -*)
        terminator::logger::error "geekbot-get unknown option: '$1'"
        return 1
        ;;
      *)
        terminator::logger::error "geekbot-get unexpected argument: '$1'"
        return 1
        ;;
    esac
    shift
  done

  if [[ -n "${on}" ]] && [[ -n "${since}${until}" ]]; then
    terminator::logger::error 'geekbot-get --on is exclusive with --since and --until'
    return 1
  fi

  # No dates at all means today.
  if [[ -z "${on}${since}${until}" ]]; then
    terminator::geekbot::__today__ on
  fi

  # --on DATE is a single-day range: from DATE on, before the next day.
  if [[ -n "${on}" ]]; then
    since="${on}"
    if ! terminator::geekbot::__date_next__ "${on}" until; then
      terminator::logger::error "geekbot-get invalid date: '${on}' (expected YYYY-MM-DD)"
      return 1
    fi
  fi

  for date in "${since}" "${until}"; do
    [[ -z "${date}" ]] && continue
    if ! terminator::geekbot::__date_valid__ "${date}"; then
      terminator::logger::error "geekbot-get invalid date: '${date}' (expected YYYY-MM-DD)"
      return 1
    fi
  done

  # The API rejects an empty range, so catch it before the call.
  if [[ -n "${since}" && -n "${until}" ]] && [[ ! "${since}" < "${until}" ]]; then
    terminator::logger::error "geekbot-get --since must be before --until"
    return 1
  fi

  terminator::geekbot::__resolve_standup_id__ standup_id "${standup_flag}" || return 1

  terminator::geekbot::__range_pull__ "${standup_id}" "${since}" "${until}"
}

# Manages a standup's offline report library. The default view prints the
# cache dir and one line per entry, oldest first; --path prints absolute
# entry paths only. --since/--until/--on filter both views by filename
# timestamp; a filter matching nothing is a valid empty result. --rm PREFIX
# removes a single entry; --clear removes them all plus team.json. Entirely
# offline: no CLI, no key.
function terminator::geekbot::cache {
  local \
    standup_flag="" \
    standup_id \
    dir \
    clear=0 \
    rm_token="" \
    path_mode=0 \
    since="" \
    until="" \
    on="" \
    one \
    selected=""

  while (($# != 0)); do
    case "$1" in
      --standup-id)
        [[ -n "${2:-}" ]] || {
          terminator::logger::error 'geekbot-cache --standup-id requires an id'
          return 1
        }
        standup_flag="$2"
        shift
        ;;
      --clear)
        clear=1
        ;;
      --rm)
        [[ -n "${2:-}" ]] || {
          terminator::logger::error 'geekbot-cache --rm requires a report id prefix'
          return 1
        }
        rm_token="$2"
        shift
        ;;
      --path)
        path_mode=1
        ;;
      --since)
        [[ -n "${2:-}" ]] || {
          terminator::logger::error 'geekbot-cache --since requires a date'
          return 1
        }
        since="$2"
        shift
        ;;
      --until)
        [[ -n "${2:-}" ]] || {
          terminator::logger::error 'geekbot-cache --until requires a date'
          return 1
        }
        until="$2"
        shift
        ;;
      --on)
        [[ -n "${2:-}" ]] || {
          terminator::logger::error 'geekbot-cache --on requires a date'
          return 1
        }
        on="$2"
        shift
        ;;
      -h | --help)
        terminator::geekbot::__usage__ geekbot-cache
        return 0
        ;;
      -*)
        terminator::logger::error "geekbot-cache unknown option: '$1'"
        return 1
        ;;
      *)
        terminator::logger::error "geekbot-cache unexpected argument: '$1'"
        return 1
        ;;
    esac
    shift
  done

  if ((clear == 1)) && [[ -n "${rm_token}" ]]; then
    terminator::logger::error 'geekbot-cache --clear and --rm are mutually exclusive'
    return 1
  fi

  if ((clear == 1)) || [[ -n "${rm_token}" ]]; then
    if ((path_mode == 1)) || [[ -n "${since}${until}${on}" ]]; then
      terminator::logger::error 'geekbot-cache --rm and --clear are exclusive with --path and the filters'
      return 1
    fi
  fi

  if [[ -n "${on}" ]]; then
    if [[ -n "${since}" ]] || [[ -n "${until}" ]]; then
      terminator::logger::error 'geekbot-cache --on is exclusive with --since and --until'
      return 1
    fi
    if ! terminator::geekbot::__date_next__ "${on}" until; then
      terminator::logger::error "geekbot-cache invalid date: '${on}' (expected YYYY-MM-DD)"
      return 1
    fi
    since="${on}"
  fi

  # ISO timestamps are accepted as bounds: the in-range compare normalizes
  # them, so only the date portion is validated here.
  for one in "${since}" "${until}"; do
    [[ -n "${one}" ]] || continue
    if [[ ! "${one}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2} ]] \
      || ! terminator::geekbot::__date_valid__ "${one:0:10}"; then
      terminator::logger::error "geekbot-cache invalid date: '${one}' (expected YYYY-MM-DD)"
      return 1
    fi
  done

  terminator::geekbot::__resolve_standup_id__ standup_id "${standup_flag}" || return 1
  terminator::geekbot::__standup_dir__ "${standup_id}" dir

  if [[ -n "${rm_token}" ]]; then
    terminator::geekbot::__cache_rm__ "${dir}" "${rm_token}"
    return
  fi

  if ((clear == 1)); then
    terminator::geekbot::__cache_clear__ "${dir}"
    return
  fi

  terminator::geekbot::__cache_entries_in_range__ selected "${dir}" "${since}" "${until}"

  if ((path_mode == 1)); then
    [[ -n "${selected}" ]] && printf '%s\n' "${selected}"
    return 0
  fi

  # A filter matching nothing is a valid empty result: nothing printed.
  if [[ -n "${since}${until}" ]] && [[ -z "${selected}" ]]; then
    return 0
  fi

  terminator::geekbot::__cache_view__ "${dir}" "${selected}"
}

################################################################################
# Completion
################################################################################

# Tab completion for geekbot-get/cache: each command's flags on a dash.
# Value slots (ids, dates, prefixes) complete nothing.
function terminator::geekbot::__completion__ {
  local \
    cur \
    flags \
    completion

  cur="${COMP_WORDS[COMP_CWORD]}"
  COMPREPLY=()

  [[ "${cur}" == -* ]] || return 0

  case "${COMP_WORDS[0]}" in
    geekbot-get) flags='--standup-id --on --since --until -h --help' ;;
    geekbot-cache) flags='--standup-id --path --on --since --until --rm --clear -h --help' ;;
    *) flags='-h --help' ;;
  esac

  while IFS='' read -r completion; do
    COMPREPLY+=("${completion}")
  done < <(compgen -W "${flags}" -- "${cur}")
}

################################################################################
# Export / recall
################################################################################

function terminator::geekbot::__export__ {
  export TERMINATOR_GEEKBOT_CACHE_DIR

  export -f terminator::geekbot::__require_geekbot__
  export -f terminator::geekbot::__require_jq__
  export -f terminator::geekbot::__date_valid__
  export -f terminator::geekbot::__date_next__
  export -f terminator::geekbot::__today__
  export -f terminator::geekbot::__human_size__
  export -f terminator::geekbot::__resolve_standup_id__
  export -f terminator::geekbot::__standup_dir__
  export -f terminator::geekbot::__call__
  export -f terminator::geekbot::__team_refresh__
  export -f terminator::geekbot::__reports__
  export -f terminator::geekbot::__user_name__
  export -f terminator::geekbot::__cache_filename__
  export -f terminator::geekbot::__render_markdown__
  export -f terminator::geekbot::__cache_write__
  export -f terminator::geekbot::__cache_candidates__
  export -f terminator::geekbot::__cache_entries_in_range__
  export -f terminator::geekbot::__range_pull__
  export -f terminator::geekbot::__cache_rm__
  export -f terminator::geekbot::__cache_clear__
  export -f terminator::geekbot::__cache_view__
  export -f terminator::geekbot::__usage__
  export -f terminator::geekbot::get
  export -f terminator::geekbot::cache
  export -f terminator::geekbot::__completion__
}

# KCOV_EXCL_START
function terminator::geekbot::__recall__ {
  unset TERMINATOR_GEEKBOT_CACHE_DIR

  export -fn terminator::geekbot::__require_geekbot__
  export -fn terminator::geekbot::__require_jq__
  export -fn terminator::geekbot::__date_valid__
  export -fn terminator::geekbot::__date_next__
  export -fn terminator::geekbot::__today__
  export -fn terminator::geekbot::__human_size__
  export -fn terminator::geekbot::__resolve_standup_id__
  export -fn terminator::geekbot::__standup_dir__
  export -fn terminator::geekbot::__call__
  export -fn terminator::geekbot::__team_refresh__
  export -fn terminator::geekbot::__reports__
  export -fn terminator::geekbot::__user_name__
  export -fn terminator::geekbot::__cache_filename__
  export -fn terminator::geekbot::__render_markdown__
  export -fn terminator::geekbot::__cache_write__
  export -fn terminator::geekbot::__cache_candidates__
  export -fn terminator::geekbot::__cache_entries_in_range__
  export -fn terminator::geekbot::__range_pull__
  export -fn terminator::geekbot::__cache_rm__
  export -fn terminator::geekbot::__cache_clear__
  export -fn terminator::geekbot::__cache_view__
  export -fn terminator::geekbot::__usage__
  export -fn terminator::geekbot::get
  export -fn terminator::geekbot::cache
  export -fn terminator::geekbot::__completion__
}
# KCOV_EXCL_STOP

terminator::__module__::export
