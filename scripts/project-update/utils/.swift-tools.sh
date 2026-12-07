#!/bin/sh
set -euf

swift_version_from_package_file() {
    sed -n -E 's~^[[:space:]]*//[[:space:]]*swift-tools-version:([0-9]+(\.[0-9]+){0,2}).*$~\1~p' <"${1}"
}

resolve_swift_version() {
    directory="${1}"

    while true; do
        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/.swift-version" ]; then
                version="$(project_update_numeric_version_from_file "${version_directory}/.swift-version")"
                if project_update_is_simple_version "${version}"; then
                    printf '%s\n' "${version}"
                    return
                fi
            fi
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            for mise_file in '.mise.local.toml' 'mise.local.toml' '.mise.toml' 'mise.toml'; do
                if [ -f "${version_directory}/${mise_file}" ]; then
                    version="$(project_update_version_from_mise_config "${version_directory}/${mise_file}" swift)"
                    if project_update_is_simple_version "${version}"; then
                        printf '%s\n' "${version}"
                        return
                    fi
                fi
            done
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/.tool-versions" ]; then
                version="$(project_update_version_from_tool_versions "${version_directory}/.tool-versions" swift)"
                if project_update_is_simple_version "${version}"; then
                    printf '%s\n' "${version}"
                    return
                fi
            fi
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/Package.swift" ]; then
                version="$(swift_version_from_package_file "${version_directory}/Package.swift")"
                if project_update_is_simple_version "${version}"; then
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

update_swift_dependencies() (
    package_file="${1}"
    update_target="${2}"

    printf '# Updating Swift package file at %s\n' "${package_file}" >&2

    package_directory="$(cd "$(dirname "${package_file}")" && pwd -P)"
    repository_directory="$(project_update_repository_root "${package_directory}")" || return 1
    project_path="$(project_update_relative_directory "${repository_directory}" "${package_directory}")"
    package_resolved_path="${package_directory}/Package.resolved"
    swift_version="$(resolve_swift_version "${package_directory}")"

    printf '# Resolved Swift version %s for %s\n' "${swift_version}" "${package_file}" >&2

    if [ ! -e "${package_resolved_path}" ]; then
        touch "${package_resolved_path}"
    fi

    set -- "${package_resolved_path}"
    if [ -f "${package_directory}/.swiftpm/configuration/Package.resolved" ]; then
        set -- "$@" "${package_directory}/.swiftpm/configuration/Package.resolved"
    fi
    # shellcheck disable=SC2016
    project_update_run_transaction "${repository_directory}" "$@" -- \
        --env "PROJECT_DIRECTORY=/workdir/${project_path}" \
        --env "UPDATE_TARGET=${update_target}" \
        --entrypoint '/bin/sh' \
        "swift:${swift_version}" \
        -c '
            set -euf
            cd "${PROJECT_DIRECTORY}"
            if [ ! -s "./Package.resolved" ]; then
                printf "{\"pins\":[],\"version\":2}\n" >"./Package.resolved"
            fi
            if [ -f .swiftpm/configuration/Package.resolved ] && [ ! -s .swiftpm/configuration/Package.resolved ]; then
                printf "{\"pins\":[],\"version\":2}\n" >.swiftpm/configuration/Package.resolved
            fi

            case "${UPDATE_TARGET}" in
            major | minor | patch)
                swift package --scratch-path /tmp/swift-build update
                ;;
            lock)
                ;;
            esac

            swift package --scratch-path /tmp/swift-build resolve
        '
)
