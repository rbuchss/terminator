#!/usr/bin/env bats

# `stderr` is set by `run --separate-stderr` in tests below.
# shellcheck disable=SC2154

load test_helper

setup_with_coverage 'terminator/src/geekbot.sh'

bats_require_minimum_version 1.5.0

################################################################################
# Fixtures
################################################################################

# Team envelope: Jane has a realname, Bob only a username, Pat a realname
# with punctuation.
GEEKBOT_TEAM_JSON='{"ok":true,"data":{"id":1,"name":"Acme","users":[{"id":"U1","username":"jdoe","realname":"Jane Doe","email":"jane@example.com"},{"id":"U2","username":"bob.s","realname":"","email":"bob@example.com"},{"id":"U3","username":"pat","realname":"Pat (Ops) Smith","email":"pat@example.com"}]}}'

# Jane's report: a multi-line question, a trailing-newline answer, and a
# null answer.
GEEKBOT_REPORT_JANE='{"id":1001,"standup_id":123456,"standup_name":"Team Daily","user_id":"U1","posted_at":"2026-12-10T15:00:00+00:00","is_anonymous":false,"answers":[{"question":"Status\n  today","answer":"shipping\n"},{"question":"Blockers?","answer":null}]}'

# Bob's report (username only in the team).
GEEKBOT_REPORT_BOB='{"id":1004,"standup_id":123456,"standup_name":"Team Daily","user_id":"U2","posted_at":"2026-12-10T15:30:00+00:00","is_anonymous":false,"answers":[{"question":"Status","answer":"reviews"}]}'

# A report from a user missing from the team.
GEEKBOT_REPORT_GUEST='{"id":1002,"standup_id":123456,"standup_name":"Team Daily","user_id":"U9","posted_at":"2026-12-10T16:00:00+00:00","is_anonymous":false,"answers":[{"question":"Status","answer":"visiting"}]}'

# An anonymous report with no user id.
GEEKBOT_REPORT_ANON='{"id":1003,"standup_id":123456,"standup_name":"Team Daily","user_id":null,"posted_at":"2026-12-10T17:00:00+00:00","is_anonymous":true,"answers":[{"question":"Status","answer":"secret"}]}'

# Two report pages: page 1 hands out cursor c2, page 2 ends the list.
GEEKBOT_PAGE1_JSON="{\"ok\":true,\"data\":[${GEEKBOT_REPORT_JANE},${GEEKBOT_REPORT_BOB},${GEEKBOT_REPORT_GUEST}],\"metadata\":{\"next_cursor\":\"c2\",\"has_more\":true}}"
GEEKBOT_PAGE2_JSON="{\"ok\":true,\"data\":[${GEEKBOT_REPORT_ANON}],\"metadata\":{\"next_cursor\":null,\"has_more\":false}}"

GEEKBOT_EMPTY_JSON='{"ok":true,"data":[],"metadata":{"next_cursor":null,"has_more":false}}'

GEEKBOT_ERROR_JSON='{"ok":false,"error":{"message":"boom"}}'

# Lexical cache entry names for the four reports.
GEEKBOT_JANE_MD='2026-12-10T15-00-00Z__1001__Jane-Doe.md'
GEEKBOT_BOB_MD='2026-12-10T15-30-00Z__1004__bob-s.md'
GEEKBOT_GUEST_MD='2026-12-10T16-00-00Z__1002__U9.md'
GEEKBOT_ANON_MD='2026-12-10T17-00-00Z__1003__anonymous.md'

################################################################################
# Helpers
################################################################################

_geekbot_env() {
  TERMINATOR_GEEKBOT_CACHE_DIR="$(mktemp -d)"
  TERMINATOR_GEEKBOT_STANDUP_ID='123456'
  GEEKBOT_DIR="${TERMINATOR_GEEKBOT_CACHE_DIR}/123456"
  GEEKBOT_CALLS="${BATS_TEST_TMPDIR}/calls"
  : >"${GEEKBOT_CALLS}"

  # The test image ships no geekbot CLI, so the real dependency guard would
  # fail. Guard behavior is covered by dedicated tests; here every guard
  # passes and per-test geekbot mocks stand in for the CLI.
  # shellcheck disable=SC2317 # invoked indirectly
  function terminator::command::exists { return 0; }

  # Pin "today" so the default range is deterministic.
  # shellcheck disable=SC2317 # invoked indirectly
  function terminator::geekbot::__today__ { printf -v "$1" '%s' '2026-12-10'; }
}

# Mocks a healthy CLI: the team list plus two report pages. Every call is
# appended to GEEKBOT_CALLS.
_geekbot_ok() {
  # shellcheck disable=SC2317 # invoked indirectly
  function geekbot {
    printf '%s\n' "$*" >>"${GEEKBOT_CALLS}"
    case "$*" in
      'team list') printf '%s\n' "${GEEKBOT_TEAM_JSON}" ;;
      *'--cursor c2'*) printf '%s\n' "${GEEKBOT_PAGE2_JSON}" ;;
      'report list'*) printf '%s\n' "${GEEKBOT_PAGE1_JSON}" ;;
    esac
  }
}

# Seeds a cached report rendered with the fixture team.
# Usage: _seed_report REPORT
_seed_report() {
  terminator::geekbot::__cache_write__ "${GEEKBOT_DIR}" "$1" "$(jq -c '.data' <<<"${GEEKBOT_TEAM_JSON}")"
}

################################################################################
# terminator::geekbot::__require_geekbot__ / __require_jq__
################################################################################

# bats test_tags=terminator::geekbot,terminator::geekbot::require_geekbot
@test "__require_geekbot__ fails when the geekbot CLI is missing" {
  # shellcheck disable=SC2317 # invoked indirectly
  function terminator::command::exists { return 1; }

  run terminator::geekbot::__require_geekbot__

  assert_failure
  assert_output --partial 'geekbot CLI is required'
}

# bats test_tags=terminator::geekbot,terminator::geekbot::require_geekbot
@test "__require_geekbot__ passes when the geekbot CLI exists" {
  # shellcheck disable=SC2317 # invoked indirectly
  function terminator::command::exists { return 0; }

  run terminator::geekbot::__require_geekbot__

  assert_success
}

# bats test_tags=terminator::geekbot,terminator::geekbot::require_jq
@test "__require_jq__ fails when jq is missing" {
  # shellcheck disable=SC2317 # invoked indirectly
  function terminator::command::exists { return 1; }

  run terminator::geekbot::__require_jq__

  assert_failure
  assert_output --partial 'jq is required'
}

# bats test_tags=terminator::geekbot,terminator::geekbot::require_jq
@test "__require_jq__ passes when jq exists" {
  # shellcheck disable=SC2317 # invoked indirectly
  function terminator::command::exists { return 0; }

  run terminator::geekbot::__require_jq__

  assert_success
}

################################################################################
# terminator::geekbot::__date_next__ / __date_valid__ / __today__
################################################################################

# bats test_tags=terminator::geekbot,terminator::geekbot::date_next
@test "__date_next__ rolls days, months, and years" {
  run terminator::geekbot::__date_next__ 2026-12-10
  assert_output '2026-12-11'

  run terminator::geekbot::__date_next__ 2026-11-30
  assert_output '2026-12-01'

  run terminator::geekbot::__date_next__ 2026-12-31
  assert_output '2027-01-01'
}

# bats test_tags=terminator::geekbot,terminator::geekbot::date_next
@test "__date_next__ follows leap years including the century rule" {
  run terminator::geekbot::__date_next__ 2024-02-28
  assert_output '2024-02-29'

  run terminator::geekbot::__date_next__ 2100-02-28
  assert_output '2100-03-01'

  run terminator::geekbot::__date_next__ 2000-02-28
  assert_output '2000-02-29'
}

# bats test_tags=terminator::geekbot,terminator::geekbot::date_next
@test "__date_next__ writes to an output variable" {
  local next
  terminator::geekbot::__date_next__ 2026-12-10 next

  [[ "${next}" == '2026-12-11' ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::date_valid
@test "__date_valid__ rejects impossible and malformed dates" {
  run terminator::geekbot::__date_valid__ 2026-02-30
  assert_failure

  run terminator::geekbot::__date_valid__ 2026-13-01
  assert_failure

  run terminator::geekbot::__date_valid__ 2026-1-01
  assert_failure

  run terminator::geekbot::__date_valid__ 2026-02-28
  assert_success
}

# bats test_tags=terminator::geekbot,terminator::geekbot::today
@test "__today__ prints a YYYY-MM-DD date" {
  local today
  terminator::geekbot::__today__ today

  [[ "${today}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]

  run terminator::geekbot::__today__
  assert_output "${today}"
}

################################################################################
# terminator::geekbot::__human_size__
################################################################################

# bats test_tags=terminator::geekbot,terminator::geekbot::human_size
@test "__human_size__ formats bytes, kilobytes, and megabytes" {
  run terminator::geekbot::__human_size__ 512
  assert_output '512B'

  run terminator::geekbot::__human_size__ 1536
  assert_output '1.5K'

  run terminator::geekbot::__human_size__ 3145728
  assert_output '3.0M'

  run terminator::geekbot::__human_size__ 2147483648
  assert_output '2.0G'
}

################################################################################
# terminator::geekbot::__resolve_standup_id__ / __standup_dir__
################################################################################

# bats test_tags=terminator::geekbot,terminator::geekbot::resolve_standup_id
@test "__resolve_standup_id__ prefers the flag over the env var" {
  local id
  TERMINATOR_GEEKBOT_STANDUP_ID='111'

  terminator::geekbot::__resolve_standup_id__ id 222

  [[ "${id}" == '222' ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::resolve_standup_id
@test "__resolve_standup_id__ falls back to TERMINATOR_GEEKBOT_STANDUP_ID" {
  local id
  TERMINATOR_GEEKBOT_STANDUP_ID='111'

  terminator::geekbot::__resolve_standup_id__ id ''

  [[ "${id}" == '111' ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::resolve_standup_id
@test "__resolve_standup_id__ fails with a hint when no id is set" {
  unset TERMINATOR_GEEKBOT_STANDUP_ID

  run terminator::geekbot::__resolve_standup_id__ id

  assert_failure
  assert_output --partial 'pass --standup-id or set TERMINATOR_GEEKBOT_STANDUP_ID'
}

# bats test_tags=terminator::geekbot,terminator::geekbot::resolve_standup_id
@test "__resolve_standup_id__ rejects a non-numeric id" {
  run terminator::geekbot::__resolve_standup_id__ id '../etc'

  assert_failure
  assert_output --partial "invalid standup id '../etc'"
}

# bats test_tags=terminator::geekbot,terminator::geekbot::standup_dir
@test "__standup_dir__ nests the standup id under the cache dir" {
  TERMINATOR_GEEKBOT_CACHE_DIR='/tmp/geekbot-cache/'

  run terminator::geekbot::__standup_dir__ 123456

  assert_output '/tmp/geekbot-cache/123456'
}

################################################################################
# terminator::geekbot::__call__
################################################################################

# bats test_tags=terminator::geekbot,terminator::geekbot::call
@test "__call__ writes the envelope on success" {
  local response
  # shellcheck disable=SC2317 # invoked indirectly
  function geekbot { printf '%s\n' "${GEEKBOT_TEAM_JSON}"; }

  terminator::geekbot::__call__ response team list

  [[ "$(jq -r '.data.name' <<<"${response}")" == 'Acme' ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::call
@test "__call__ fails with the envelope message on ok:false" {
  # shellcheck disable=SC2317 # invoked indirectly
  function geekbot { printf '%s\n' "${GEEKBOT_ERROR_JSON}"; }

  run terminator::geekbot::__call__ response team list

  assert_failure
  assert_output --partial 'geekbot team list: boom'
}

# bats test_tags=terminator::geekbot,terminator::geekbot::call
@test "__call__ fails with the envelope message on a nonzero exit" {
  # shellcheck disable=SC2317 # invoked indirectly
  function geekbot {
    printf '%s\n' "${GEEKBOT_ERROR_JSON}"
    return 4
  }

  run terminator::geekbot::__call__ response report list

  assert_failure
  assert_output --partial 'geekbot report list: boom'
}

# bats test_tags=terminator::geekbot,terminator::geekbot::call
@test "__call__ falls back to a generic message for non-JSON output" {
  # shellcheck disable=SC2317 # invoked indirectly
  function geekbot {
    echo 'not json'
    return 3
  }

  run terminator::geekbot::__call__ response team list

  assert_failure
  assert_output --partial 'command failed (exit 3)'
}

################################################################################
# terminator::geekbot::__team_refresh__
################################################################################

# bats test_tags=terminator::geekbot,terminator::geekbot::team_refresh
@test "__team_refresh__ writes the team data object" {
  _geekbot_env
  _geekbot_ok
  mkdir -p "${GEEKBOT_DIR}"

  run terminator::geekbot::__team_refresh__ "${GEEKBOT_DIR}"

  assert_success
  [[ "$(jq -r '.users[0].realname' "${GEEKBOT_DIR}/team.json")" == 'Jane Doe' ]]
  [[ "$(jq -r 'has("ok")' "${GEEKBOT_DIR}/team.json")" == 'false' ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::team_refresh
@test "__team_refresh__ keeps the cached team on failure" {
  _geekbot_env
  mkdir -p "${GEEKBOT_DIR}"
  echo '{"users":[{"id":"U1","realname":"Old Name"}]}' >"${GEEKBOT_DIR}/team.json"
  # shellcheck disable=SC2317 # invoked indirectly
  function geekbot { printf '%s\n' "${GEEKBOT_ERROR_JSON}"; }

  run --separate-stderr terminator::geekbot::__team_refresh__ "${GEEKBOT_DIR}"

  assert_success
  [[ "${stderr}" == *'using cached team.json'* ]]
  [[ "$(jq -r '.users[0].realname' "${GEEKBOT_DIR}/team.json")" == 'Old Name' ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::team_refresh
@test "__team_refresh__ warns and writes nothing on failure with no cache" {
  _geekbot_env
  mkdir -p "${GEEKBOT_DIR}"
  # shellcheck disable=SC2317 # invoked indirectly
  function geekbot { printf '%s\n' "${GEEKBOT_ERROR_JSON}"; }

  run --separate-stderr terminator::geekbot::__team_refresh__ "${GEEKBOT_DIR}"

  assert_success
  [[ "${stderr}" == *'names fall back to user ids'* ]]
  [[ ! -e "${GEEKBOT_DIR}/team.json" ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::team_refresh
@test "__team_refresh__ treats an envelope without users as a failure" {
  _geekbot_env
  mkdir -p "${GEEKBOT_DIR}"
  # shellcheck disable=SC2317 # invoked indirectly
  function geekbot { echo '{"ok":true,"data":{"id":1}}'; }

  run --separate-stderr terminator::geekbot::__team_refresh__ "${GEEKBOT_DIR}"

  assert_success
  [[ "${stderr}" == *'team refresh failed'* ]]
  [[ ! -e "${GEEKBOT_DIR}/team.json" ]]
}

################################################################################
# terminator::geekbot::__reports__
################################################################################

# bats test_tags=terminator::geekbot,terminator::geekbot::reports
@test "__reports__ follows the cursor across pages" {
  local reports
  _geekbot_env
  _geekbot_ok

  terminator::geekbot::__reports__ reports 123456 2026-12-10 2026-12-11

  [[ "$(jq -r 'map(.id) | join(",")' <<<"${reports}")" == '1001,1004,1002,1003' ]]
  [[ "$(wc -l <"${GEEKBOT_CALLS}")" -eq 2 ]]
  grep -q -- '--cursor c2' "${GEEKBOT_CALLS}"
}

# bats test_tags=terminator::geekbot,terminator::geekbot::reports
@test "__reports__ sends midnight UTC bounds" {
  local reports
  _geekbot_env
  _geekbot_ok

  terminator::geekbot::__reports__ reports 123456 2026-12-10 2026-12-11

  [[ "$(head -1 "${GEEKBOT_CALLS}")" == 'report list --standup-id 123456 --view full --limit 100 --after 2026-12-10T00:00:00Z --before 2026-12-11T00:00:00Z' ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::reports
@test "__reports__ omits an open bound" {
  local reports
  _geekbot_env
  _geekbot_ok

  terminator::geekbot::__reports__ reports 123456 2026-12-10 ''

  [[ "$(head -1 "${GEEKBOT_CALLS}")" == *'--after 2026-12-10T00:00:00Z' ]]
  run grep -q -- '--before' "${GEEKBOT_CALLS}"
  assert_failure
}

# bats test_tags=terminator::geekbot,terminator::geekbot::reports
@test "__reports__ stops on a repeated cursor" {
  local reports
  _geekbot_env
  # shellcheck disable=SC2317 # invoked indirectly
  function geekbot {
    printf '%s\n' "$*" >>"${GEEKBOT_CALLS}"
    printf '%s\n' "${GEEKBOT_PAGE1_JSON}"
  }

  terminator::geekbot::__reports__ reports 123456 2026-12-10 2026-12-11

  [[ "$(wc -l <"${GEEKBOT_CALLS}")" -eq 2 ]]
  [[ "$(jq 'length' <<<"${reports}")" -eq 6 ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::reports
@test "__reports__ returns an empty array for an empty range" {
  local reports
  _geekbot_env
  # shellcheck disable=SC2317 # invoked indirectly
  function geekbot { printf '%s\n' "${GEEKBOT_EMPTY_JSON}"; }

  terminator::geekbot::__reports__ reports 123456 2026-12-10 2026-12-11

  [[ "$(jq -c '.' <<<"${reports}")" == '[]' ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::reports
@test "__reports__ fails when a page fails" {
  _geekbot_env
  # shellcheck disable=SC2317 # invoked indirectly
  function geekbot {
    case "$*" in
      *'--cursor c2'*) printf '%s\n' "${GEEKBOT_ERROR_JSON}" ;;
      *) printf '%s\n' "${GEEKBOT_PAGE1_JSON}" ;;
    esac
  }

  run terminator::geekbot::__reports__ reports 123456 2026-12-10 2026-12-11

  assert_failure
  assert_output --partial 'boom'
}

################################################################################
# terminator::geekbot::__user_name__
################################################################################

# bats test_tags=terminator::geekbot,terminator::geekbot::user_name
@test "__user_name__ prefers the team realname" {
  run terminator::geekbot::__user_name__ "${GEEKBOT_REPORT_JANE}" "$(jq -c '.data' <<<"${GEEKBOT_TEAM_JSON}")"

  assert_output 'Jane Doe'
}

# bats test_tags=terminator::geekbot,terminator::geekbot::user_name
@test "__user_name__ falls back to the username for an empty realname" {
  run terminator::geekbot::__user_name__ "${GEEKBOT_REPORT_BOB}" "$(jq -c '.data' <<<"${GEEKBOT_TEAM_JSON}")"

  assert_output 'bob.s'
}

# bats test_tags=terminator::geekbot,terminator::geekbot::user_name
@test "__user_name__ falls back to the user id for a member not in the team" {
  run terminator::geekbot::__user_name__ "${GEEKBOT_REPORT_GUEST}" "$(jq -c '.data' <<<"${GEEKBOT_TEAM_JSON}")"

  assert_output 'U9'
}

# bats test_tags=terminator::geekbot,terminator::geekbot::user_name
@test "__user_name__ falls back to the user id with no team" {
  run terminator::geekbot::__user_name__ "${GEEKBOT_REPORT_JANE}" ''

  assert_output 'U1'
}

# bats test_tags=terminator::geekbot,terminator::geekbot::user_name
@test "__user_name__ keeps anonymous reports anonymous" {
  local name
  terminator::geekbot::__user_name__ "${GEEKBOT_REPORT_ANON}" "$(jq -c '.data' <<<"${GEEKBOT_TEAM_JSON}")" name
  [[ "${name}" == 'anonymous' ]]

  # Anonymous wins even when the user id would resolve.
  terminator::geekbot::__user_name__ "$(jq -c '.is_anonymous = true' <<<"${GEEKBOT_REPORT_JANE}")" \
    "$(jq -c '.data' <<<"${GEEKBOT_TEAM_JSON}")" name
  [[ "${name}" == 'anonymous' ]]
}

################################################################################
# terminator::geekbot::__cache_filename__
################################################################################

# bats test_tags=terminator::geekbot,terminator::geekbot::cache_filename
@test "__cache_filename__ builds the lexical name" {
  run terminator::geekbot::__cache_filename__ "${GEEKBOT_REPORT_JANE}" 'Jane Doe'

  assert_output "${GEEKBOT_JANE_MD}"
}

# bats test_tags=terminator::geekbot,terminator::geekbot::cache_filename
@test "__cache_filename__ slugs punctuation runs to single hyphens" {
  run terminator::geekbot::__cache_filename__ "${GEEKBOT_REPORT_JANE}" 'Pat (Ops) Smith'

  assert_output '2026-12-10T15-00-00Z__1001__Pat-Ops-Smith.md'
}

# bats test_tags=terminator::geekbot,terminator::geekbot::cache_filename
@test "__cache_filename__ defaults an empty slug and a missing posted_at" {
  local filename
  terminator::geekbot::__cache_filename__ "$(jq -c 'del(.posted_at)' <<<"${GEEKBOT_REPORT_JANE}")" '...' filename

  [[ "${filename}" == '1970-01-01T00-00-00Z__1001__anonymous.md' ]]
}

################################################################################
# terminator::geekbot::__render_markdown__
################################################################################

# bats test_tags=terminator::geekbot,terminator::geekbot::render_markdown
@test "__render_markdown__ renders frontmatter, heading, and answers" {
  run terminator::geekbot::__render_markdown__ "${GEEKBOT_REPORT_JANE}" 'Jane Doe'

  assert_success
  assert_output "$(
    cat <<'EOF'
---
doc_type: standup_report
id: 1001
standup_id: 123456
standup_name: "Team Daily"
user_id: U1
user_name: "Jane Doe"
posted_at: 2026-12-10T15:00:00Z
---

# Team Daily: Jane Doe, 2026-12-10

## Status today

shipping

## Blockers?

_(no answer)_
EOF
  )"
}

# bats test_tags=terminator::geekbot,terminator::geekbot::render_markdown
@test "__render_markdown__ omits user_id for anonymous reports" {
  local rendered
  terminator::geekbot::__render_markdown__ "${GEEKBOT_REPORT_ANON}" 'anonymous' rendered

  [[ "${rendered}" != *'user_id:'* ]]
  [[ "${rendered}" == *'user_name: "anonymous"'* ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::render_markdown
@test "__render_markdown__ fails on input that is not JSON" {
  run terminator::geekbot::__render_markdown__ 'not json' 'Jane Doe'

  assert_failure
}

################################################################################
# terminator::geekbot::__cache_write__
################################################################################

# bats test_tags=terminator::geekbot,terminator::geekbot::cache_write
@test "__cache_write__ writes the entry and reports its path" {
  local path
  _geekbot_env

  terminator::geekbot::__cache_write__ "${GEEKBOT_DIR}" "${GEEKBOT_REPORT_JANE}" \
    "$(jq -c '.data' <<<"${GEEKBOT_TEAM_JSON}")" path

  [[ "${path}" == "${GEEKBOT_DIR}/${GEEKBOT_JANE_MD}" ]]
  [[ -f "${path}" ]]
  grep -q '^shipping$' "${path}"
}

# bats test_tags=terminator::geekbot,terminator::geekbot::cache_write
@test "__cache_write__ replaces an entry named after an old display name" {
  _geekbot_env
  terminator::geekbot::__cache_write__ "${GEEKBOT_DIR}" "${GEEKBOT_REPORT_JANE}" ''
  [[ -f "${GEEKBOT_DIR}/2026-12-10T15-00-00Z__1001__U1.md" ]]

  terminator::geekbot::__cache_write__ "${GEEKBOT_DIR}" "${GEEKBOT_REPORT_JANE}" \
    "$(jq -c '.data' <<<"${GEEKBOT_TEAM_JSON}")"

  [[ -f "${GEEKBOT_DIR}/${GEEKBOT_JANE_MD}" ]]
  [[ ! -e "${GEEKBOT_DIR}/2026-12-10T15-00-00Z__1001__U1.md" ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::cache_write
@test "__cache_write__ leaves entries whose id only shares a prefix" {
  _geekbot_env
  mkdir -p "${GEEKBOT_DIR}"
  touch "${GEEKBOT_DIR}/2026-12-09T10-00-00Z__10011__Someone.md"

  terminator::geekbot::__cache_write__ "${GEEKBOT_DIR}" "${GEEKBOT_REPORT_JANE}" ''

  [[ -f "${GEEKBOT_DIR}/2026-12-09T10-00-00Z__10011__Someone.md" ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::cache_write
@test "__cache_write__ skips a report without a usable id" {
  _geekbot_env

  run terminator::geekbot::__cache_write__ "${GEEKBOT_DIR}" "$(jq -c 'del(.id)' <<<"${GEEKBOT_REPORT_JANE}")" ''

  assert_failure
  assert_output --partial 'no usable id'
}

################################################################################
# terminator::geekbot::__cache_candidates__ / __cache_entries_in_range__
################################################################################

# bats test_tags=terminator::geekbot,terminator::geekbot::cache_candidates
@test "__cache_candidates__ lists ids matching a prefix" {
  _geekbot_env
  _seed_report "${GEEKBOT_REPORT_JANE}"
  _seed_report "${GEEKBOT_REPORT_GUEST}"
  _seed_report "${GEEKBOT_REPORT_BOB}"

  run terminator::geekbot::__cache_candidates__ "${GEEKBOT_DIR}" 100

  assert_output "$(printf '%s\n' 1001 1004 1002)"

  run terminator::geekbot::__cache_candidates__ "${GEEKBOT_DIR}" 1004
  assert_output '1004'
}

# bats test_tags=terminator::geekbot,terminator::geekbot::cache_candidates
@test "__cache_candidates__ never matches a prefix containing a slash" {
  _geekbot_env
  _seed_report "${GEEKBOT_REPORT_JANE}"

  run terminator::geekbot::__cache_candidates__ "${GEEKBOT_DIR}" '../1001'

  assert_success
  assert_output ''
}

# bats test_tags=terminator::geekbot,terminator::geekbot::cache_entries_in_range
@test "__cache_entries_in_range__ applies strict lexical bounds" {
  local selected
  _geekbot_env
  _seed_report "${GEEKBOT_REPORT_JANE}"
  _seed_report "${GEEKBOT_REPORT_GUEST}"
  _seed_report "${GEEKBOT_REPORT_ANON}"

  terminator::geekbot::__cache_entries_in_range__ selected "${GEEKBOT_DIR}" '2026-12-10T16:00:00Z' '2026-12-10T17:00:00Z'

  [[ "${selected}" == "${GEEKBOT_DIR}/${GEEKBOT_GUEST_MD}" ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::cache_entries_in_range
@test "__cache_entries_in_range__ is empty for a missing dir" {
  local selected='stale'
  _geekbot_env

  terminator::geekbot::__cache_entries_in_range__ selected "${GEEKBOT_DIR}" '' ''

  [[ -z "${selected}" ]]
}

################################################################################
# terminator::geekbot::get
################################################################################

# bats test_tags=terminator::geekbot,terminator::geekbot::get
@test "get pulls today by default and prints paths oldest first" {
  _geekbot_env
  _geekbot_ok

  run --separate-stderr terminator::geekbot::get

  assert_success
  assert_output "$(printf '%s\n' \
    "${GEEKBOT_DIR}/${GEEKBOT_JANE_MD}" \
    "${GEEKBOT_DIR}/${GEEKBOT_BOB_MD}" \
    "${GEEKBOT_DIR}/${GEEKBOT_GUEST_MD}" \
    "${GEEKBOT_DIR}/${GEEKBOT_ANON_MD}")"
  [[ -f "${GEEKBOT_DIR}/team.json" ]]
  grep -q -- '--after 2026-12-10T00:00:00Z --before 2026-12-11T00:00:00Z' "${GEEKBOT_CALLS}"
}

# bats test_tags=terminator::geekbot,terminator::geekbot::get
@test "get refreshes the team before fetching reports" {
  _geekbot_env
  _geekbot_ok

  run terminator::geekbot::get

  assert_success
  [[ "$(head -1 "${GEEKBOT_CALLS}")" == 'team list' ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::get
@test "get --on pulls a single day" {
  _geekbot_env
  _geekbot_ok

  run terminator::geekbot::get --on 2026-12-31

  assert_success
  grep -q -- '--after 2026-12-31T00:00:00Z --before 2027-01-01T00:00:00Z' "${GEEKBOT_CALLS}"
}

# bats test_tags=terminator::geekbot,terminator::geekbot::get
@test "get --since/--until pulls a range" {
  _geekbot_env
  _geekbot_ok

  run terminator::geekbot::get --since 2026-12-01 --until 2026-12-08

  assert_success
  grep -q -- '--after 2026-12-01T00:00:00Z --before 2026-12-08T00:00:00Z' "${GEEKBOT_CALLS}"
}

# bats test_tags=terminator::geekbot,terminator::geekbot::get
@test "get --since alone leaves the range open-ended" {
  _geekbot_env
  _geekbot_ok

  run terminator::geekbot::get --since 2026-12-01

  assert_success
  grep -q -- '--after 2026-12-01T00:00:00Z' "${GEEKBOT_CALLS}"
  run grep -q -- '--before' "${GEEKBOT_CALLS}"
  assert_failure
}

# bats test_tags=terminator::geekbot,terminator::geekbot::get
@test "get --standup-id overrides the env var" {
  _geekbot_env
  _geekbot_ok

  run terminator::geekbot::get --standup-id 555

  assert_success
  grep -q -- '--standup-id 555' "${GEEKBOT_CALLS}"
  [[ -f "${TERMINATOR_GEEKBOT_CACHE_DIR}/555/${GEEKBOT_JANE_MD}" ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::get
@test "get rewrites cached reports to pick up edits" {
  _geekbot_env
  _geekbot_ok
  _seed_report "${GEEKBOT_REPORT_JANE}"
  echo 'stale' >"${GEEKBOT_DIR}/${GEEKBOT_JANE_MD}"

  run terminator::geekbot::get

  assert_success
  grep -q '^shipping$' "${GEEKBOT_DIR}/${GEEKBOT_JANE_MD}"
}

# bats test_tags=terminator::geekbot,terminator::geekbot::get
@test "get still pulls with a warning when the team refresh fails" {
  _geekbot_env
  # shellcheck disable=SC2317 # invoked indirectly
  function geekbot {
    case "$*" in
      'team list') printf '%s\n' "${GEEKBOT_ERROR_JSON}" ;;
      *'--cursor c2'*) printf '%s\n' "${GEEKBOT_PAGE2_JSON}" ;;
      *) printf '%s\n' "${GEEKBOT_PAGE1_JSON}" ;;
    esac
  }

  run --separate-stderr terminator::geekbot::get

  assert_success
  [[ "${stderr}" == *'names fall back to user ids'* ]]
  [[ "${output}" == *'__1001__U1.md'* ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::get
@test "get ignores a corrupt cached team.json" {
  _geekbot_env
  mkdir -p "${GEEKBOT_DIR}"
  echo 'garbage' >"${GEEKBOT_DIR}/team.json"
  # shellcheck disable=SC2317 # invoked indirectly
  function geekbot {
    case "$*" in
      'team list') printf '%s\n' "${GEEKBOT_ERROR_JSON}" ;;
      *'--cursor c2'*) printf '%s\n' "${GEEKBOT_PAGE2_JSON}" ;;
      *) printf '%s\n' "${GEEKBOT_PAGE1_JSON}" ;;
    esac
  }

  run --separate-stderr terminator::geekbot::get

  assert_success
  [[ "${output}" == *'__1001__U1.md'* ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::get
@test "get fails when the report fetch fails" {
  _geekbot_env
  # shellcheck disable=SC2317 # invoked indirectly
  function geekbot {
    case "$*" in
      'team list') printf '%s\n' "${GEEKBOT_TEAM_JSON}" ;;
      *) printf '%s\n' "${GEEKBOT_ERROR_JSON}" ;;
    esac
  }

  run --separate-stderr terminator::geekbot::get

  assert_failure
  assert_output ''
  [[ "${stderr}" == *'boom'* ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::get
@test "get fails when a report cannot be written but prints the rest" {
  _geekbot_env
  # shellcheck disable=SC2317 # invoked indirectly
  function geekbot {
    case "$*" in
      'team list') printf '%s\n' "${GEEKBOT_TEAM_JSON}" ;;
      *) printf '{"ok":true,"data":[%s,{"user_id":"U1"}],"metadata":{}}\n' "${GEEKBOT_REPORT_JANE}" ;;
    esac
  }

  run --separate-stderr terminator::geekbot::get

  assert_failure
  assert_output "${GEEKBOT_DIR}/${GEEKBOT_JANE_MD}"
  [[ "${stderr}" == *'no usable id'* ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::get
@test "get prints nothing for an empty range" {
  _geekbot_env
  # shellcheck disable=SC2317 # invoked indirectly
  function geekbot {
    case "$*" in
      'team list') printf '%s\n' "${GEEKBOT_TEAM_JSON}" ;;
      *) printf '%s\n' "${GEEKBOT_EMPTY_JSON}" ;;
    esac
  }

  run --separate-stderr terminator::geekbot::get

  assert_success
  assert_output ''
}

# bats test_tags=terminator::geekbot,terminator::geekbot::get
@test "get fails without a standup id" {
  _geekbot_env
  _geekbot_ok
  unset TERMINATOR_GEEKBOT_STANDUP_ID

  run terminator::geekbot::get

  assert_failure
  assert_output --partial 'pass --standup-id or set TERMINATOR_GEEKBOT_STANDUP_ID'
  [[ ! -s "${GEEKBOT_CALLS}" ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::get
@test "get fails when the geekbot CLI is missing" {
  _geekbot_env
  # shellcheck disable=SC2317 # invoked indirectly
  function terminator::command::exists { [[ "$1" != geekbot ]]; }

  run terminator::geekbot::get

  assert_failure
  assert_output --partial 'geekbot CLI is required'
}

# bats test_tags=terminator::geekbot,terminator::geekbot::get
@test "get rejects --on with --since or --until" {
  _geekbot_env

  run terminator::geekbot::get --on 2026-12-10 --since 2026-12-01

  assert_failure
  assert_output --partial '--on is exclusive with --since and --until'
}

# bats test_tags=terminator::geekbot,terminator::geekbot::get
@test "get rejects invalid dates" {
  _geekbot_env

  run terminator::geekbot::get --on 2026-02-30
  assert_failure
  assert_output --partial "invalid date: '2026-02-30'"

  run terminator::geekbot::get --since 2026-12-1
  assert_failure
  assert_output --partial "invalid date: '2026-12-1'"
}

# bats test_tags=terminator::geekbot,terminator::geekbot::get
@test "get rejects a range whose since is not before until" {
  _geekbot_env

  run terminator::geekbot::get --since 2026-12-10 --until 2026-12-10

  assert_failure
  assert_output --partial '--since must be before --until'
}

# bats test_tags=terminator::geekbot,terminator::geekbot::get
@test "get rejects missing flag values, unknown options, and positionals" {
  _geekbot_env

  run terminator::geekbot::get --standup-id
  assert_failure
  assert_output --partial '--standup-id requires an id'

  run terminator::geekbot::get --on
  assert_failure
  assert_output --partial '--on requires a date'

  run terminator::geekbot::get --since
  assert_failure
  assert_output --partial '--since requires a date'

  run terminator::geekbot::get --until
  assert_failure
  assert_output --partial '--until requires a date'

  run terminator::geekbot::get --bogus
  assert_failure
  assert_output --partial "unknown option: '--bogus'"

  run terminator::geekbot::get 1001
  assert_failure
  assert_output --partial "unexpected argument: '1001'"
}

# bats test_tags=terminator::geekbot,terminator::geekbot::get
@test "get --help prints usage" {
  run terminator::geekbot::get --help

  assert_success
  assert_output --partial 'Usage: geekbot-get [OPTIONS]'
}

################################################################################
# terminator::geekbot::cache
################################################################################

# bats test_tags=terminator::geekbot,terminator::geekbot::cache
@test "cache shows the library oldest first" {
  _geekbot_env
  _seed_report "${GEEKBOT_REPORT_GUEST}"
  _seed_report "${GEEKBOT_REPORT_JANE}"

  run terminator::geekbot::cache

  assert_success
  assert_line --index 0 "Cache dir: ${GEEKBOT_DIR}"
  [[ "${lines[1]}" == '2026-12-10T15:00Z  1001  '*'  Jane-Doe' ]]
  [[ "${lines[2]}" == '2026-12-10T16:00Z  1002  '*'  U9' ]]
  [[ "${lines[3]}" == '2 reports, '*' total' ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::cache
@test "cache shows a single report in the singular" {
  _geekbot_env
  _seed_report "${GEEKBOT_REPORT_JANE}"

  run terminator::geekbot::cache

  assert_success
  [[ "${lines[2]}" == '1 report, '*' total' ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::cache
@test "cache shows an empty library for a missing dir" {
  _geekbot_env

  run terminator::geekbot::cache

  assert_success
  assert_output "$(printf '%s\n' "Cache dir: ${GEEKBOT_DIR}" '0 reports, 0B total')"
}

# bats test_tags=terminator::geekbot,terminator::geekbot::cache
@test "cache --path prints absolute paths only" {
  _geekbot_env
  _seed_report "${GEEKBOT_REPORT_GUEST}"
  _seed_report "${GEEKBOT_REPORT_JANE}"

  run terminator::geekbot::cache --path

  assert_success
  assert_output "$(printf '%s\n' "${GEEKBOT_DIR}/${GEEKBOT_JANE_MD}" "${GEEKBOT_DIR}/${GEEKBOT_GUEST_MD}")"
}

# bats test_tags=terminator::geekbot,terminator::geekbot::cache
@test "cache --on filters to a single day" {
  _geekbot_env
  _seed_report "${GEEKBOT_REPORT_JANE}"
  _seed_report "$(jq -c '.id = 2001 | .posted_at = "2026-12-11T15:00:00+00:00"' <<<"${GEEKBOT_REPORT_JANE}")"

  run terminator::geekbot::cache --path --on 2026-12-11

  assert_success
  assert_output "${GEEKBOT_DIR}/2026-12-11T15-00-00Z__2001__Jane-Doe.md"
}

# bats test_tags=terminator::geekbot,terminator::geekbot::cache
@test "cache --since/--until accept ISO bounds" {
  _geekbot_env
  _seed_report "${GEEKBOT_REPORT_JANE}"
  _seed_report "${GEEKBOT_REPORT_GUEST}"

  run terminator::geekbot::cache --path --since '2026-12-10T15:30:00Z' --until 2026-12-11

  assert_success
  assert_output "${GEEKBOT_DIR}/${GEEKBOT_GUEST_MD}"
}

# bats test_tags=terminator::geekbot,terminator::geekbot::cache
@test "cache prints nothing when a filter matches nothing" {
  _geekbot_env
  _seed_report "${GEEKBOT_REPORT_JANE}"

  run terminator::geekbot::cache --on 2026-01-01

  assert_success
  assert_output ''
}

# bats test_tags=terminator::geekbot,terminator::geekbot::cache
@test "cache --standup-id reads another standup's dir" {
  _geekbot_env
  GEEKBOT_DIR="${TERMINATOR_GEEKBOT_CACHE_DIR}/555"
  _seed_report "${GEEKBOT_REPORT_JANE}"

  run terminator::geekbot::cache --standup-id 555 --path

  assert_success
  assert_output "${TERMINATOR_GEEKBOT_CACHE_DIR}/555/${GEEKBOT_JANE_MD}"
}

# bats test_tags=terminator::geekbot,terminator::geekbot::cache
@test "cache --rm removes the matching report" {
  _geekbot_env
  _seed_report "${GEEKBOT_REPORT_JANE}"
  _seed_report "${GEEKBOT_REPORT_GUEST}"

  run terminator::geekbot::cache --rm 1001

  assert_success
  assert_output "Removed ${GEEKBOT_JANE_MD}"
  [[ ! -e "${GEEKBOT_DIR}/${GEEKBOT_JANE_MD}" ]]
  [[ -f "${GEEKBOT_DIR}/${GEEKBOT_GUEST_MD}" ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::cache
@test "cache --rm fails on no match or an ambiguous prefix" {
  _geekbot_env
  _seed_report "${GEEKBOT_REPORT_JANE}"
  _seed_report "${GEEKBOT_REPORT_GUEST}"

  run terminator::geekbot::cache --rm 9
  assert_failure
  assert_output --partial "no cached report matches '9'"

  run terminator::geekbot::cache --rm 100
  assert_failure
  assert_output --partial "ambiguous report prefix '100'"
}

# bats test_tags=terminator::geekbot,terminator::geekbot::cache
@test "cache --clear removes every report and the team list" {
  _geekbot_env
  _seed_report "${GEEKBOT_REPORT_JANE}"
  _seed_report "${GEEKBOT_REPORT_GUEST}"
  echo '{}' >"${GEEKBOT_DIR}/team.json"
  touch "${GEEKBOT_DIR}/${GEEKBOT_JANE_MD}.tmp.1.2"

  run terminator::geekbot::cache --clear

  assert_success
  assert_output 'Cleared 2 cached report(s)'
  [[ -z "$(ls -A "${GEEKBOT_DIR}")" ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::cache
@test "cache rejects conflicting modes" {
  _geekbot_env

  run terminator::geekbot::cache --clear --rm 1001
  assert_failure
  assert_output --partial '--clear and --rm are mutually exclusive'

  run terminator::geekbot::cache --rm 1001 --path
  assert_failure
  assert_output --partial 'exclusive with --path and the filters'

  run terminator::geekbot::cache --clear --on 2026-12-10
  assert_failure
  assert_output --partial 'exclusive with --path and the filters'

  run terminator::geekbot::cache --on 2026-12-10 --until 2026-12-11
  assert_failure
  assert_output --partial '--on is exclusive with --since and --until'
}

# bats test_tags=terminator::geekbot,terminator::geekbot::cache
@test "cache rejects invalid dates" {
  _geekbot_env

  run terminator::geekbot::cache --on 2026-02-30
  assert_failure
  assert_output --partial "invalid date: '2026-02-30'"

  run terminator::geekbot::cache --since nope
  assert_failure
  assert_output --partial "invalid date: 'nope'"
}

# bats test_tags=terminator::geekbot,terminator::geekbot::cache
@test "cache rejects missing flag values, unknown options, and positionals" {
  _geekbot_env

  run terminator::geekbot::cache --standup-id
  assert_failure
  assert_output --partial '--standup-id requires an id'

  run terminator::geekbot::cache --rm
  assert_failure
  assert_output --partial '--rm requires a report id prefix'

  run terminator::geekbot::cache --on
  assert_failure
  assert_output --partial '--on requires a date'

  run terminator::geekbot::cache --since
  assert_failure
  assert_output --partial '--since requires a date'

  run terminator::geekbot::cache --until
  assert_failure
  assert_output --partial '--until requires a date'

  run terminator::geekbot::cache --bogus
  assert_failure
  assert_output --partial "unknown option: '--bogus'"

  run terminator::geekbot::cache extra
  assert_failure
  assert_output --partial "unexpected argument: 'extra'"
}

# bats test_tags=terminator::geekbot,terminator::geekbot::cache
@test "cache fails without a standup id" {
  _geekbot_env
  unset TERMINATOR_GEEKBOT_STANDUP_ID

  run terminator::geekbot::cache

  assert_failure
  assert_output --partial 'pass --standup-id or set TERMINATOR_GEEKBOT_STANDUP_ID'
}

# bats test_tags=terminator::geekbot,terminator::geekbot::cache
@test "cache --help prints usage" {
  run terminator::geekbot::cache --help

  assert_success
  assert_output --partial 'Usage: geekbot-cache [OPTIONS]'
}

################################################################################
# terminator::geekbot::__usage__
################################################################################

# bats test_tags=terminator::geekbot,terminator::geekbot::usage
@test "__usage__ fails for an unknown command" {
  run terminator::geekbot::__usage__ geekbot-nope

  assert_failure
  assert_output --partial "no usage for 'geekbot-nope'"
}

################################################################################
# terminator::geekbot::__completion__
################################################################################

# bats test_tags=terminator::geekbot,terminator::geekbot::completion
@test "__completion__ offers each command's own flags on a dash" {
  COMP_WORDS=(geekbot-get --)
  COMP_CWORD=1
  terminator::geekbot::__completion__
  [[ " ${COMPREPLY[*]} " == *' --standup-id '* ]]
  [[ " ${COMPREPLY[*]} " == *' --on '* ]]
  [[ " ${COMPREPLY[*]} " != *' --clear '* ]]

  COMP_WORDS=(geekbot-cache --c)
  COMP_CWORD=1
  terminator::geekbot::__completion__
  [[ "${COMPREPLY[*]}" == '--clear' ]]

  COMP_WORDS=(geekbot-other -)
  COMP_CWORD=1
  terminator::geekbot::__completion__
  [[ " ${COMPREPLY[*]} " == *' --help '* ]]
}

# bats test_tags=terminator::geekbot,terminator::geekbot::completion
@test "__completion__ offers nothing for value slots" {
  COMP_WORDS=(geekbot-get --on '')
  COMP_CWORD=2
  terminator::geekbot::__completion__

  ((${#COMPREPLY[@]} == 0))
}

################################################################################
# terminator::geekbot::__enable__ / __disable__
################################################################################

# bats test_tags=terminator::geekbot,terminator::geekbot::enable
@test "__enable__ and __disable__ manage the aliases" {
  terminator::geekbot::__enable__
  alias geekbot-get >/dev/null
  alias geekbot-cache >/dev/null

  terminator::geekbot::__disable__
  run alias geekbot-get
  assert_failure
  run alias geekbot-cache
  assert_failure
}

################################################################################
# Function existence sweep
################################################################################

# bats test_tags=terminator::geekbot,terminator::geekbot::functions
@test "terminator::geekbot defines all public, internal, and lifecycle functions" {
  local fn
  for fn in \
    terminator::geekbot::__require_geekbot__ \
    terminator::geekbot::__require_jq__ \
    terminator::geekbot::__date_valid__ \
    terminator::geekbot::__date_next__ \
    terminator::geekbot::__today__ \
    terminator::geekbot::__human_size__ \
    terminator::geekbot::__resolve_standup_id__ \
    terminator::geekbot::__standup_dir__ \
    terminator::geekbot::__call__ \
    terminator::geekbot::__team_refresh__ \
    terminator::geekbot::__reports__ \
    terminator::geekbot::__user_name__ \
    terminator::geekbot::__cache_filename__ \
    terminator::geekbot::__render_markdown__ \
    terminator::geekbot::__cache_write__ \
    terminator::geekbot::__cache_candidates__ \
    terminator::geekbot::__cache_entries_in_range__ \
    terminator::geekbot::__range_pull__ \
    terminator::geekbot::__cache_rm__ \
    terminator::geekbot::__cache_clear__ \
    terminator::geekbot::__cache_view__ \
    terminator::geekbot::__usage__ \
    terminator::geekbot::get \
    terminator::geekbot::cache \
    terminator::geekbot::__completion__ \
    terminator::geekbot::__enable__ \
    terminator::geekbot::__disable__ \
    terminator::geekbot::__export__ \
    terminator::geekbot::__recall__; do
    declare -F "${fn}" >/dev/null || {
      echo "missing function: ${fn}"
      return 1
    }
  done
}
