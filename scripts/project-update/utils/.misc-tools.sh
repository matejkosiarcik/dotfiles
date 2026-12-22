#!/bin/sh
set -euf

# Keep this list shared by every runtime and recursive workspace scan. Match
# directory components only, so similarly named project files remain eligible.
project_update_exclude_dependencies() (
    dependency_scan_root="${1:-}"
    while IFS= read -r dependency_path; do
        dependency_relative_path="${dependency_path}"
        if [ -n "${dependency_scan_root}" ]; then
            dependency_relative_path="${dependency_path#"${dependency_scan_root%/}"/}"
        fi
        case "/${dependency_relative_path}" in
        */node_modules/* | */bower_components/* | */jspm_packages/* | */.yarn/* | */.pnp/* | \
            */vendor/* | */deps/* | */_build/* | */.build/* | */.dart_tool/* | */.pub-cache/* | \
            */venv/* | */.venv/* | */env/* | */.env/* | */__pypackages__/* | */site-packages/* | \
            */.tox/* | */.nox/* | */.bundle/* | */.gradle/* | */.m2/* | */.ivy2/* | \
            */target/* | */.cargo/* | */.stack-work/* | */dist-newstyle/* | */.cabal/* | \
            */.julia/* | */.nuget/* | */.paket/* | */Carthage/Build/* | */Pods/*)
            continue
            ;;
        *) ;;
        esac
        printf '%s\n' "${dependency_path}"
    done
)

project_update_is_simple_version() {
    printf '%s\n' "${1}" | grep -qE '^(latest|[0-9]+(\.[0-9]+){0,2})$'
}

project_update_version_from_file() {
    sed -n -E 's~[[:space:]]*#.*$~~;s~^[[:space:]]+~~;s~[[:space:]]+$~~;/^[^[:space:]]+$/{ p; q; }' <"${1}"
}

project_update_numeric_version_from_file() {
    sed -n -E 's~[[:space:]]*#.*$~~;s~^[[:space:]]+~~;s~[[:space:]]+$~~;/^[0-9]+(\.[0-9]+){0,2}$/{ p; q; }' <"${1}"
}

project_update_version_from_tool_versions() (
    version_file="${1}"
    shift
    awk -v tool_names="$*" '
        BEGIN { count = split(tool_names, tools, " ") }
        {
            sub(/[[:space:]]*#.*/, "")
            for (i = 1; i <= count; i++) {
                if ($1 == tools[i]) {
                    print $2
                    exit
                }
            }
        }
    ' "${version_file}"
)

project_update_version_from_mise_config() (
    version_file="${1}"
    shift
    awk -F '=' -v tool_names="$*" '
        BEGIN { count = split(tool_names, tools, " ") }

        function trim(value) {
            sub(/^[[:space:]]+/, "", value)
            sub(/[[:space:]]+$/, "", value)
            return value
        }

        function is_tool(value, i) {
            for (i = 1; i <= count; i++) {
                if (value == tools[i]) {
                    return 1
                }
            }
            return 0
        }

        {
            line = $0
            sub(/[[:space:]]*#.*/, "", line)
            if (line ~ /^[[:space:]]*\[tools\][[:space:]]*$/) {
                section = "tools"
                next
            }
            if (line ~ /^[[:space:]]*\[tools\.[^][]+\][[:space:]]*$/) {
                section_tool = line
                sub(/^[[:space:]]*\[tools\./, "", section_tool)
                sub(/\][[:space:]]*$/, "", section_tool)
                if (is_tool(section_tool)) {
                    section = "tool"
                    next
                }
            }
            if (line ~ /^[[:space:]]*\[/) {
                section = ""
                next
            }

            key = trim($1)
            value = trim($2)
            gsub(/^[\"\047]|[\"\047]$/, "", value)
            if ((section == "tools" && is_tool(key)) || (section == "tool" && key == "version")) {
                print value
                exit
            }
        }
    ' "${version_file}"
)

project_update_repository_root() (
    project_directory="${1}"
    if ! repository_root="$(git rev-parse --show-toplevel 2>/dev/null)"; then
        printf 'Cannot update local dependencies: the current directory is not inside a Git repository.\n' >&2
        return 1
    fi
    repository_root="$(cd "${repository_root}" && pwd -P)" || return 1
    if [ "${repository_root}" = '/' ]; then
        printf 'Cannot update local dependencies: refusing to copy the filesystem root.\n' >&2
        return 1
    fi
    case "${project_directory}/" in
    "${repository_root%/}/"*) printf '%s\n' "${repository_root}" ;;
    *)
        printf 'Cannot update local dependencies: project directory %s is outside the current Git repository %s.\n' "${project_directory}" "${repository_root}" >&2
        return 1
        ;;
    esac
)

project_update_relative_directory() (
    if [ "${1}" = "${2}" ]; then
        printf '.\n'
    else
        printf '%s\n' "${2#"${1}/"}"
    fi
)

project_update_run_transaction() (
    transaction_root="${1}"
    shift
    transaction_backup="$(mktemp -d)" || return 1
    transaction_active='false'
    transaction_count=0

    project_update_restore_transaction() {
        restore_count=0
        restore_failed='false'
        while IFS= read -r restore_file; do
            restore_count=$((restore_count + 1))
            if ! cp -p "${transaction_backup}/${restore_count}" "${restore_file}"; then
                printf 'Unable to restore %s from %s\n' "${restore_file}" "${transaction_backup}/${restore_count}" >&2
                restore_failed='true'
            fi
        done <"${transaction_backup}/files"
        [ "${restore_failed}" = 'false' ]
    }

    # Called by the exit trap.
    # shellcheck disable=SC2317,SC2329
    project_update_transaction_cleanup() {
        if [ "${transaction_active}" = 'true' ]; then
            if ! project_update_restore_transaction; then
                printf 'Backups retained in %s\n' "${transaction_backup}" >&2
                return
            fi
        fi
        rm -rf "${transaction_backup}"
    }

    trap 'project_update_transaction_cleanup' 0
    trap 'exit 1' HUP INT TERM
    true >"${transaction_backup}/files"
    while [ "${#}" -gt 0 ] && [ "${1}" != '--' ]; do
        transaction_file="${1}"
        shift
        transaction_parent="$(cd "$(dirname "${transaction_file}")" && pwd -P)" || return 1
        transaction_file="${transaction_parent}/$(basename "${transaction_file}")"
        case "${transaction_parent}/" in
        "${transaction_root%/}/"*) ;;
        *)
            printf 'Cannot update %s: it is outside the project directory %s.\n' "${transaction_file}" "${transaction_root}" >&2
            return 1
            ;;
        esac
        case "${transaction_file}" in
        *','* | *'
'*)
            printf 'Cannot mount a file containing a comma or newline: %s\n' "${transaction_file}" >&2
            return 1
            ;;
        *) ;;
        esac
        if [ ! -f "${transaction_file}" ] || [ -L "${transaction_file}" ]; then
            printf 'Cannot update %s: expected an existing regular file.\n' "${transaction_file}" >&2
            return 1
        fi
        if grep -Fqx -- "${transaction_file}" "${transaction_backup}/files"; then
            continue
        fi
        transaction_count=$((transaction_count + 1))
        cp -p "${transaction_file}" "${transaction_backup}/${transaction_count}" || return 1
        printf '%s\n' "${transaction_file}" >>"${transaction_backup}/files"
    done
    if [ "${#}" -eq 0 ]; then
        printf 'Cannot run update: missing Docker command.\n' >&2
        return 1
    fi
    shift

    project_update_transaction_docker() (
        while IFS= read -r transaction_file; do
            transaction_relative="${transaction_file#"${transaction_root}/"}"
            set -- --mount "type=bind,src=${transaction_file},dst=/workdir/${transaction_relative}" "$@"
        done <"${transaction_backup}/files"
        run_update_command docker run --rm --mount "type=bind,src=${transaction_root},dst=/workdir,readonly" "$@"
    )

    transaction_active='true'
    if [ "${1:-}" = '--callback' ]; then
        shift
        if "$@"; then
            transaction_active='false'
            return 0
        fi
    else
        if project_update_transaction_docker "$@"; then
            transaction_active='false'
            return 0
        fi
    fi
    printf 'Update failed; restoring backed-up files.\n' >&2
    if project_update_restore_transaction; then
        transaction_active='false'
    fi
    return 1
)

run_update_command() (
    update_command_name="${1}"
    if [ "${#}" -gt 1 ]; then
        update_command_name="${update_command_name} ${2}"
    fi
    update_command_logfile="$(mktemp)"
    trap 'rm -f "${update_command_logfile}"' 0 HUP INT TERM

    if "${@}" >"${update_command_logfile}" 2>&1; then
        return
    else
        update_command_status="${?}"
    fi

    printf 'Command "%s" failed, captured output follows:\n' "${update_command_name}" >&2
    cat "${update_command_logfile}" >&2
    exit "${update_command_status}"
)
