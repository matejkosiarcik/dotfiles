#!/bin/sh
set -euf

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
