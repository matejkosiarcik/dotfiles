#!/bin/sh
set -euf

is_go_version() {
    printf '%s\n' "${1}" | grep -qE '^(latest|[0-9]+(\.[0-9]+){0,2})$'
}

normalize_go_version() {
    version="${1}"

    case "${version}" in
    go[0-9]*)
        version="${version#go}"
        ;;
    *) ;;
    esac

    if is_go_version "${version}"; then
        printf '%s\n' "${version}"
    fi
}

go_version_from_version_file() {
    sed -n -E 's~[[:space:]]*#.*$~~;s~^[[:space:]]+~~;s~[[:space:]]+$~~;/^[^[:space:]]+$/{ p; q; }' <"${1}"
}

go_version_from_tool_versions() {
    awk '
        {
            sub(/[[:space:]]*#.*/, "")
            if ($1 == "go" || $1 == "golang") {
                print $2
                exit
            }
        }
    ' "${1}"
}

go_version_from_mise_config() {
    awk -F '=' '
        function trim(value) {
            sub(/^[[:space:]]+/, "", value)
            sub(/[[:space:]]+$/, "", value)
            return value
        }

        {
            line = $0
            sub(/[[:space:]]*#.*/, "", line)
            if (line ~ /^[[:space:]]*\[tools\][[:space:]]*$/) {
                section = "tools"
                next
            }
            if (line ~ /^[[:space:]]*\[tools\.(go|golang)\][[:space:]]*$/) {
                section = "go"
                next
            }
            if (line ~ /^[[:space:]]*\[/) {
                section = ""
                next
            }

            key = trim($1)
            value = trim($2)
            gsub(/^[\"\047]|[\"\047]$/, "", value)
            if ((section == "tools" && (key == "go" || key == "golang")) || (section == "go" && key == "version")) {
                print value
                exit
            }
        }
    ' "${1}"
}

go_version_from_mod_file() {
    awk '
        {
            line = $0
            sub(/[[:space:]]*\/\/.*/, "", line)
            sub(/^[[:space:]]+/, "", line)
            fields_count = split(line, fields, /[[:space:]]+/)
            if (fields_count < 2) {
                next
            }
            if (fields[1] == "toolchain" && fields[2] != "default") {
                found_toolchain = 1
                print fields[2]
                exit
            }
            if (fields[1] == "go" && go_version == "") {
                go_version = fields[2]
            }
        }

        END {
            if (!found_toolchain && go_version != "") {
                print go_version
            }
        }
    ' "${1}"
}

go_workspace_directory() {
    directory="${1}"
    project_directory="${1}"

    while true; do
        if [ -f "${directory}/go.work" ]; then
            printf '%s\n' "${directory}"
            return
        fi

        parent_directory="$(dirname "${directory}")"
        if [ "${parent_directory}" = "${directory}" ]; then
            break
        fi
        directory="${parent_directory}"
    done

    printf '%s\n' "${project_directory}"
}

resolve_go_version() {
    directory="${1}"

    while true; do
        for version_directory in "${directory}" "${directory}/.config"; do
            for version_file in '.go-version' '.golang-version'; do
                if [ -f "${version_directory}/${version_file}" ]; then
                    version="$(go_version_from_version_file "${version_directory}/${version_file}")"
                    version="$(normalize_go_version "${version}")"
                    if [ -n "${version}" ]; then
                        printf '%s\n' "${version}"
                        return
                    fi
                fi
            done
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            for mise_file in '.mise.local.toml' 'mise.local.toml' '.mise.toml' 'mise.toml'; do
                if [ -f "${version_directory}/${mise_file}" ]; then
                    version="$(go_version_from_mise_config "${version_directory}/${mise_file}")"
                    version="$(normalize_go_version "${version}")"
                    if [ -n "${version}" ]; then
                        printf '%s\n' "${version}"
                        return
                    fi
                fi
            done
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/.tool-versions" ]; then
                version="$(go_version_from_tool_versions "${version_directory}/.tool-versions")"
                version="$(normalize_go_version "${version}")"
                if [ -n "${version}" ]; then
                    printf '%s\n' "${version}"
                    return
                fi
            fi
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/go.work" ]; then
                version="$(go_version_from_mod_file "${version_directory}/go.work")"
                version="$(normalize_go_version "${version}")"
                if [ -n "${version}" ]; then
                    printf '%s\n' "${version}"
                    return
                fi
            fi
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/go.mod" ]; then
                version="$(go_version_from_mod_file "${version_directory}/go.mod")"
                version="$(normalize_go_version "${version}")"
                if [ -n "${version}" ]; then
                    printf '%s\n' "${version}"
                    return
                fi
            fi
        done

        parent_directory="$(dirname "${directory}")"
        if [ "${parent_directory}" = "${directory}" ]; then
            break
        fi
        directory="${parent_directory}"
    done

    printf '%s\n' 'latest'
}

# Parse with the same containerized Go version used for the update, so Go does
# not have to be installed on the host. The mounted file is never modified.
go_file_json() (
    go_file="${1}"
    go_file_kind="${2}"
    go_file_version="${3}"

    docker run --rm \
        --mount "type=bind,src=${go_file},dst=/go-input,readonly" \
        --env 'GOTOOLCHAIN=local' \
        --entrypoint go \
        "golang:${go_file_version}" \
        "${go_file_kind}" edit -json /go-input
)

# Resolve relative paths without following symlinks: a copied symlink may
# otherwise resolve to a different location inside the container.
go_local_directory() (
    local_base="${1}"
    local_path="${2}"

    case "${local_path}" in
    /*)
        printf 'Absolute Go workspace or replacement path is not supported: %s\n' "${local_path}" >&2
        return 1
        ;;
    *) ;;
    esac

    local_directory="${local_base}"
    old_ifs="${IFS}"
    IFS='/'
    # Globbing is disabled by set -f at the top of this file.
    # shellcheck disable=SC2086
    set -- ${local_path}
    IFS="${old_ifs}"
    for local_part; do
        case "${local_part}" in
        '' | .) ;;
        ..) local_directory="$(dirname "${local_directory}")" ;;
        *)
            local_directory="${local_directory%/}/${local_part}"
            if [ -L "${local_directory}" ]; then
                printf 'Symlinked Go workspace or replacement path is not supported: %s\n' "${local_path}" >&2
                return 1
            fi
            ;;
        esac
    done

    if [ ! -d "${local_directory}" ]; then
        printf 'Go workspace or replacement directory does not exist: %s\n' "${local_path}" >&2
        return 1
    fi
    (cd "${local_directory}" && pwd -P)
)

go_common_directory() (
    common_directory="${1}"
    candidate_directory="${2}"
    while true; do
        case "${candidate_directory}/" in
        "${common_directory%/}/"*) break ;;
        *) ;;
        esac
        common_directory="$(dirname "${common_directory}")"
    done
    printf '%s\n' "${common_directory}"
)

go_relative_directory() (
    relative_root="${1}"
    relative_path="${2}"
    if [ "${relative_root}" = "${relative_path}" ]; then
        printf '.\n'
    else
        printf '%s\n' "${relative_path#"${relative_root}/"}"
    fi
)

go_require_repository_directory() (
    repository_directory="${1}"
    required_directory="${2}"
    case "${required_directory}/" in
    "${repository_directory%/}/"*) return 0 ;;
    *)
        printf 'Cannot update Go module: required directory %s is outside the current Git repository %s. Keep the Go workspace and local replacements inside the repository.\n' \
            "${required_directory}" "${repository_directory}" >&2
        return 1
        ;;
    esac
)

update_go_modules() (
    go_mod_file="${1}"
    update_target="${2}"

    printf '# Updating Go module at %s\n' "${go_mod_file}" >&2

    if ! git_root="$(git rev-parse --show-toplevel 2>/dev/null)"; then
        printf 'Cannot update Go module: the current directory is not inside a Git repository.\n' >&2
        return 1
    fi
    git_root="$(cd "${git_root}" && pwd -P)" || return 1
    go_directory="$(cd "$(dirname "${go_mod_file}")" && pwd -P)" || return 1
    go_require_repository_directory "${git_root}" "${go_directory}" || return 1
    workspace_directory="$(go_workspace_directory "${go_directory}")" || return 1
    go_require_repository_directory "${git_root}" "${workspace_directory}" || return 1
    go_sum_path="${go_directory}/go.sum"
    go_version="$(resolve_go_version "${go_directory}")" || return 1
    printf '# Resolved Go version %s for %s\n' "${go_version}" "${go_mod_file}" >&2

    go_temp_directory="$(mktemp -d)" || return 1
    trap 'rm -rf "${go_temp_directory}"' 0
    trap 'exit 1' HUP INT TERM
    input_directory="${workspace_directory}"
    true >"${go_temp_directory}/modules"
    printf '%s\n' "${go_directory}" >>"${go_temp_directory}/modules"

    if [ -f "${workspace_directory}/go.work" ]; then
        go_file_json "${workspace_directory}/go.work" work "${go_version}" >"${go_temp_directory}/work.json" || return 1
        jq -r '[.Use[]?.DiskPath, (.Replace[]? | select((.New.Version // "") == "") | .New.Path)] | .[] | if contains("\n") or contains("\r") then error("Go paths containing newlines are not supported") else . end' \
            "${go_temp_directory}/work.json" >"${go_temp_directory}/paths" || return 1
        while IFS= read -r go_path; do
            go_path_directory="$(go_local_directory "${workspace_directory}" "${go_path}")" || return 1
            go_require_repository_directory "${git_root}" "${go_path_directory}" || return 1
            input_directory="$(go_common_directory "${input_directory}" "${go_path_directory}")"
        done <"${go_temp_directory}/paths"
        jq -r '.Use[]?.DiskPath' "${go_temp_directory}/work.json" >"${go_temp_directory}/uses" || return 1
        while IFS= read -r go_path; do
            go_path_directory="$(go_local_directory "${workspace_directory}" "${go_path}")" || return 1
            printf '%s\n' "${go_path_directory}" >>"${go_temp_directory}/modules"
        done <"${go_temp_directory}/uses"
    fi

    while IFS= read -r go_module_directory; do
        go_file_json "${go_module_directory}/go.mod" mod "${go_version}" >"${go_temp_directory}/mod.json" || return 1
        jq -r '.Replace[]? | select((.New.Version // "") == "") | .New.Path | if contains("\n") or contains("\r") then error("Go paths containing newlines are not supported") else . end' \
            "${go_temp_directory}/mod.json" >"${go_temp_directory}/paths" || return 1
        while IFS= read -r go_path; do
            go_path_directory="$(go_local_directory "${go_module_directory}" "${go_path}")" || return 1
            go_require_repository_directory "${git_root}" "${go_path_directory}" || return 1
            input_directory="$(go_common_directory "${input_directory}" "${go_path_directory}")"
        done <"${go_temp_directory}/paths"
    done <"${go_temp_directory}/modules"

    go_require_repository_directory "${git_root}" "${input_directory}" || return 1
    if [ "${input_directory}" = '/' ]; then
        printf 'Go workspace and local replacements require copying the filesystem root; refusing to continue.\n' >&2
        return 1
    fi

    project_directory="$(go_relative_directory "${input_directory}" "${go_directory}")"
    workspace_relative_directory="$(go_relative_directory "${input_directory}" "${workspace_directory}")"

    if [ ! -e "${go_sum_path}" ]; then
        touch "${go_sum_path}" || return 1
    fi

    true >"${go_temp_directory}/go.work.sum"
    # shellcheck disable=SC2016
    run_update_command docker run --rm \
        --mount "type=bind,src=${input_directory},dst=/input,readonly" \
        --mount "type=bind,src=${go_directory}/go.mod,dst=/output-go.mod" \
        --mount "type=bind,src=${go_sum_path},dst=/output-go.sum" \
        --mount "type=bind,src=${go_temp_directory}/go.work.sum,dst=/output-go.work.sum" \
        --env "PROJECT_DIRECTORY=/work/${project_directory}" \
        --env "WORKSPACE_DIRECTORY=/work/${workspace_relative_directory}" \
        --env "UPDATE_TARGET=${update_target}" \
        --entrypoint '/bin/sh' \
        "golang:${go_version}" \
        -c '
            set -euf
            mkdir -p "/work"
            cp -R "/input/." "/work/"
            cd "${PROJECT_DIRECTORY}"

            case "${UPDATE_TARGET}" in
            major | minor)
                go get -u "./..."
                go mod tidy
                ;;
            patch)
                go get -u=patch "./..."
                go mod tidy
                ;;
            lock)
                ;;
            esac

            cat "./go.mod" >"/output-go.mod"
            if [ -f "./go.sum" ]; then
                cat "./go.sum" >"/output-go.sum"
            else
                true >"/output-go.sum"
            fi
            if [ -f "${WORKSPACE_DIRECTORY}/go.work.sum" ]; then
                cat "${WORKSPACE_DIRECTORY}/go.work.sum" >"/output-go.work.sum"
            fi
        ' || return 1

    if [ -f "${workspace_directory}/go.work" ] && { [ -s "${go_temp_directory}/go.work.sum" ] || [ -e "${workspace_directory}/go.work.sum" ]; }; then
        cat "${go_temp_directory}/go.work.sum" >"${workspace_directory}/go.work.sum"
    fi
)
