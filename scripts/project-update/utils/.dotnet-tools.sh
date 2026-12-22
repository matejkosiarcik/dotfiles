#!/bin/sh
set -euf

is_dotnet_version() {
    printf '%s\n' "${1}" | grep -qE '^(latest|[0-9]+(\.[0-9]+){0,3})$'
}

dotnet_version_from_version_file() {
    sed -n -E 's~[[:space:]]*#.*$~~;s~^[[:space:]]+~~;s~[[:space:]]+$~~;/^[0-9]+(\.[0-9]+){0,3}$/{ p; q; }' <"${1}"
}

dotnet_version_from_global_json() {
    awk '
        /"sdk"[[:space:]]*:/ {
            in_sdk = 1
        }
        in_sdk && /"version"[[:space:]]*:/ {
            value = $0
            sub(/^.*"version"[[:space:]]*:[[:space:]]*"/, "", value)
            sub(/".*$/, "", value)
            print value
            exit
        }
    ' "${1}"
}

resolve_dotnet_version() {
    directory="${1}"

    while true; do
        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/.dotnet-version" ]; then
                version="$(dotnet_version_from_version_file "${version_directory}/.dotnet-version")"
                if is_dotnet_version "${version}"; then
                    printf '%s\n' "${version}"
                    return
                fi
            fi
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            for mise_file in '.mise.local.toml' 'mise.local.toml' '.mise.toml' 'mise.toml'; do
                if [ -f "${version_directory}/${mise_file}" ]; then
                    version="$(project_update_version_from_mise_config "${version_directory}/${mise_file}" dotnet dotnet-core)"
                    if is_dotnet_version "${version}"; then
                        printf '%s\n' "${version}"
                        return
                    fi
                fi
            done
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/.tool-versions" ]; then
                version="$(project_update_version_from_tool_versions "${version_directory}/.tool-versions" dotnet dotnet-core)"
                if is_dotnet_version "${version}"; then
                    printf '%s\n' "${version}"
                    return
                fi
            fi
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/global.json" ]; then
                version="$(dotnet_version_from_global_json "${version_directory}/global.json")"
                if is_dotnet_version "${version}"; then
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

update_dotnet_project() (
    project_file="${1}"
    update_target="${2}"

    printf '# Updating NuGet project at %s\n' "${project_file}" >&2

    project_directory="$(cd "$(dirname "${project_file}")" && pwd -P)"
    project_file_path="${project_directory}/$(basename "${project_file}")"
    workspace_directory="$(project_update_repository_root "${project_directory}")" || return 1
    dotnet_version="$(resolve_dotnet_version "${project_directory}")"

    if [ "${workspace_directory}" = "${project_directory}" ]; then
        project_path="$(basename "${project_file}")"
    else
        project_path="${project_file_path#"${workspace_directory}/"}"
    fi

    printf '# Resolved .NET SDK version %s for %s\n' "${dotnet_version}" "${project_file}" >&2

    if [ "${update_target}" != 'major' ]; then
        return
    fi

    dotnet_file_list="$(mktemp)" || return 1
    trap 'rm -f "${dotnet_file_list}"' 0
    trap 'exit 1' HUP INT TERM
    find "${workspace_directory}" -type f \( -name 'Directory.Packages.props' -o -name 'packages.lock.json' \) -print | project_update_exclude_dependencies "${workspace_directory}" >"${dotnet_file_list}" || return 1
    set -- "${project_file_path}"
    while IFS= read -r dotnet_file; do
        set -- "$@" "${dotnet_file}"
    done <"${dotnet_file_list}"
    # shellcheck disable=SC2016
    project_update_run_transaction "${workspace_directory}" "$@" -- \
        --env "PROJECT_PATH=${project_path}" \
        --env 'MSBuildProjectExtensionsPath=/tmp/msbuild/' \
        --entrypoint '/bin/sh' \
        "mcr.microsoft.com/dotnet/sdk:${dotnet_version}" \
        -c '
            set -euf
            cd "/workdir"

            dotnet package update --project "${PROJECT_PATH}"
        '
)
