#!/bin/sh
set -euf

test_source_directory="$(CDPATH='' cd "$(dirname "$0")/.." && pwd -P)"
# shellcheck disable=SC1091
. "${test_source_directory}/utils/.misc-tools.sh"
# shellcheck disable=SC1091
. "${test_source_directory}/utils/.go-tools.sh"

test_temp_directory="$(mktemp -d)"
test_temp_directory="$(cd "${test_temp_directory}" && pwd -P)"
trap 'rm -rf "${test_temp_directory}"' 0
trap 'exit 1' HUP INT TERM
test_repository="${test_temp_directory}/repo"
mkdir -p "${test_repository}" "${test_temp_directory}/repo-other/dependency"
git init -q "${test_repository}"
cd "${test_repository}"

# Parse real Go files locally and record the would-be update container arguments.
go_file_json() (
    GOTOOLCHAIN=local go "${2}" edit -json "${1}"
)
run_update_command() {
    printf '%s\n' "$@" >>"${test_temp_directory}/docker-arguments"
}
assert_rejected() {
    if update_go_modules "${1}" lock >"${test_temp_directory}/error" 2>&1; then
        printf 'Expected the update of %s to be rejected.\n' "${1}" >&2
        exit 1
    else
        test_status="${?}"
    fi
    if [ "${test_status}" -ne 1 ]; then
        printf 'Expected exit status 1, got %s.\n' "${test_status}" >&2
        exit 1
    fi
}

mkdir -p "${test_repository}/module" "${test_repository}/dependency"
cat >"${test_repository}/module/go.mod" <<'EOF'
module example.test/module
go 1.20
replace example.test/dependency => ../dependency
EOF
cd "${test_repository}/module"
update_go_modules "${test_repository}/module/go.mod" lock
cd "${test_repository}"
grep -Fx "type=bind,src=${test_repository},dst=/input,readonly" "${test_temp_directory}/docker-arguments" >/dev/null
[ -f "${test_repository}/module/go.sum" ]

# A sibling whose name starts with the repository name must still be rejected.
true >"${test_temp_directory}/docker-arguments"
rm "${test_repository}/module/go.sum"
cat >"${test_repository}/module/go.mod" <<'EOF'
module example.test/module
go 1.20
replace example.test/dependency => ../../repo-other/dependency
EOF
assert_rejected "${test_repository}/module/go.mod"
grep -F 'outside the current Git repository' "${test_temp_directory}/error" >/dev/null
grep -F "${test_temp_directory}/repo-other/dependency" "${test_temp_directory}/error" >/dev/null
[ ! -e "${test_repository}/module/go.sum" ]
[ ! -s "${test_temp_directory}/docker-arguments" ]

# A directly supplied module outside the repository is rejected as well.
printf 'module example.test/outside\ngo 1.20\n' >"${test_temp_directory}/repo-other/dependency/go.mod"
assert_rejected "${test_temp_directory}/repo-other/dependency/go.mod"
grep -F 'outside the current Git repository' "${test_temp_directory}/error" >/dev/null
[ ! -e "${test_temp_directory}/repo-other/dependency/go.sum" ]
[ ! -s "${test_temp_directory}/docker-arguments" ]

# Workspace use and replacement directives must obey the same boundary.
cat >"${test_repository}/module/go.mod" <<'EOF'
module example.test/module
go 1.20
EOF
cat >"${test_repository}/go.work" <<'EOF'
go 1.20
use (
    ./module
    ../repo-other/dependency
)
EOF
assert_rejected "${test_repository}/module/go.mod"
grep -F 'outside the current Git repository' "${test_temp_directory}/error" >/dev/null
[ ! -e "${test_repository}/module/go.sum" ]
[ ! -s "${test_temp_directory}/docker-arguments" ]
cat >"${test_repository}/go.work" <<'EOF'
go 1.20
use ./module
replace example.test/dependency => ../repo-other/dependency
EOF
assert_rejected "${test_repository}/module/go.mod"
grep -F 'outside the current Git repository' "${test_temp_directory}/error" >/dev/null
[ ! -e "${test_repository}/module/go.sum" ]
[ ! -s "${test_temp_directory}/docker-arguments" ]
rm "${test_repository}/go.work"

# A go.work found above the repository is rejected before it is parsed.
printf 'go 1.20\nuse ./repo/module\n' >"${test_temp_directory}/go.work"
assert_rejected "${test_repository}/module/go.mod"
grep -F 'outside the current Git repository' "${test_temp_directory}/error" >/dev/null
rm "${test_temp_directory}/go.work"

# An updater invoked outside a repository must fail without modifying files.
cd "${test_temp_directory}"
assert_rejected "${test_repository}/module/go.mod"
grep -F 'not inside a Git repository' "${test_temp_directory}/error" >/dev/null
[ ! -e "${test_repository}/module/go.sum" ]
[ ! -s "${test_temp_directory}/docker-arguments" ]

printf 'Go repository boundary tests passed.\n'
