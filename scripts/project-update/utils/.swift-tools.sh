#!/bin/sh
set -euf

is_swift_version() {
    printf '%s\n' "${1}" | grep -qE '^(latest|[0-9]+(\.[0-9]+){0,2})$'
}

swift_version_from_version_file() {
    sed -n -E 's~[[:space:]]*#.*$~~;s~^[[:space:]]+~~;s~[[:space:]]+$~~;/^[0-9]+(\.[0-9]+){0,2}$/{ p; q; }' <"${1}"
}

swift_version_from_tool_versions() {
    awk '
        {
            sub(/[[:space:]]*#.*/, "")
            if ($1 == "swift") {
                print $2
                exit
            }
        }
    ' "${1}"
}

swift_version_from_mise_config() {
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
            if (line ~ /^[[:space:]]*\[tools\.swift\][[:space:]]*$/) {
                section = "swift"
                next
            }
            if (line ~ /^[[:space:]]*\[/) {
                section = ""
                next
            }

            key = trim($1)
            value = trim($2)
            gsub(/^[\"\047]|[\"\047]$/, "", value)
            if ((section == "tools" && key == "swift") || (section == "swift" && key == "version")) {
                print value
                exit
            }
        }
    ' "${1}"
}

swift_version_from_package_file() {
    sed -n -E 's~^[[:space:]]*//[[:space:]]*swift-tools-version:([0-9]+(\.[0-9]+){0,2}).*$~\1~p' <"${1}"
}

resolve_swift_version() {
    directory="${1}"

    while true; do
        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/.swift-version" ]; then
                version="$(swift_version_from_version_file "${version_directory}/.swift-version")"
                if is_swift_version "${version}"; then
                    printf '%s\n' "${version}"
                    return
                fi
            fi
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            for mise_file in '.mise.local.toml' 'mise.local.toml' '.mise.toml' 'mise.toml'; do
                if [ -f "${version_directory}/${mise_file}" ]; then
                    version="$(swift_version_from_mise_config "${version_directory}/${mise_file}")"
                    if is_swift_version "${version}"; then
                        printf '%s\n' "${version}"
                        return
                    fi
                fi
            done
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/.tool-versions" ]; then
                version="$(swift_version_from_tool_versions "${version_directory}/.tool-versions")"
                if is_swift_version "${version}"; then
                    printf '%s\n' "${version}"
                    return
                fi
            fi
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/Package.swift" ]; then
                version="$(swift_version_from_package_file "${version_directory}/Package.swift")"
                if is_swift_version "${version}"; then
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

    swift_output_directory="$(mktemp -d)" || return 1
    trap 'rm -rf "${swift_output_directory}"' 0
    trap 'exit 1' HUP INT TERM
    # shellcheck disable=SC2016
    run_update_command docker run --rm \
        --mount "type=bind,src=${repository_directory},dst=/input,readonly" \
        --mount "type=bind,src=${package_resolved_path},dst=/output-Package.resolved" \
        --mount "type=bind,src=${swift_output_directory},dst=/extra-output" \
        --env "PROJECT_DIRECTORY=/work/${project_path}" \
        --env "UPDATE_TARGET=${update_target}" \
        --entrypoint '/bin/sh' \
        "swift:${swift_version}" \
        -c '
            set -euf
            mkdir -p "/work"
            cp -R "/input/." "/work/"
            cd "${PROJECT_DIRECTORY}"

            case "${UPDATE_TARGET}" in
            major | minor | patch)
                swift package update
                ;;
            lock)
                ;;
            esac

            swift package resolve

            if [ -f "./Package.resolved" ]; then
                cat "./Package.resolved" >"/output-Package.resolved"
            else
                true >"/output-Package.resolved"
            fi
            if [ -f ".swiftpm/configuration/Package.resolved" ]; then
                cat ".swiftpm/configuration/Package.resolved" >"/extra-output/Package.resolved"
            fi
        ' || return 1

    if [ -f "${swift_output_directory}/Package.resolved" ]; then
        mkdir -p "${package_directory}/.swiftpm/configuration"
        cat "${swift_output_directory}/Package.resolved" >"${package_directory}/.swiftpm/configuration/Package.resolved"
    fi
)
