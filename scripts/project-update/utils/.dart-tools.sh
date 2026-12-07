#!/bin/sh
set -euf

normalize_dart_version() {
    version="${1}"

    case "${version}" in
    dart-*)
        version="${version#dart-}"
        ;;
    v*)
        version="${version#v}"
        ;;
    *) ;;
    esac

    if project_update_is_simple_version "${version}"; then
        printf '%s\n' "${version}"
    fi
}

is_flutter_version() {
    printf '%s\n' "${1}" | grep -qE '^(stable|beta|dev|master|latest|[0-9]+(\.[0-9]+){0,2})$'
}

normalize_flutter_version() {
    version="${1}"

    case "${version}" in
    flutter-*)
        version="${version#flutter-}"
        ;;
    v*)
        version="${version#v}"
        ;;
    *) ;;
    esac

    if is_flutter_version "${version}"; then
        printf '%s\n' "${version}"
    fi
}

flutter_version_from_fvm_config() {
    awk '
        /"flutter"[[:space:]]*:|"flutterSdkVersion"[[:space:]]*:/ {
            value = $0
            sub(/^[^:]*:[[:space:]]*"/, "", value)
            sub(/".*$/, "", value)
            print value
            exit
        }
    ' "${1}"
}

dart_version_from_pubspec() {
    awk -F ':' '
        function trim(value) {
            sub(/^[[:space:]]+/, "", value)
            sub(/[[:space:]]+$/, "", value)
            return value
        }

        {
            line = $0
            sub(/[[:space:]]*#.*/, "", line)
            if (line ~ /^[[:space:]]*environment:[[:space:]]*$/) {
                in_environment = 1
                next
            }
            if (line ~ /^[^[:space:]]/) {
                in_environment = 0
            }
            if (in_environment && trim($1) == "sdk") {
                value = trim($2)
                gsub(/^[\"\047]|[\"\047]$/, "", value)
                if (value ~ /^[0-9]+(\.[0-9]+){0,2}$/) {
                    print value
                    exit
                }
            }
        }
    ' "${1}"
}

flutter_version_from_pubspec() {
    awk -F ':' '
        function trim(value) {
            sub(/^[[:space:]]+/, "", value)
            sub(/[[:space:]]+$/, "", value)
            return value
        }

        {
            line = $0
            sub(/[[:space:]]*#.*/, "", line)
            if (line ~ /^[[:space:]]*environment:[[:space:]]*$/) {
                in_environment = 1
                next
            }
            if (line ~ /^[^[:space:]]/) {
                in_environment = 0
            }
            if (in_environment && trim($1) == "flutter") {
                value = trim($2)
                gsub(/^[\"\047]|[\"\047]$/, "", value)
                if (value ~ /^[0-9]+(\.[0-9]+){0,2}$/) {
                    print value
                    exit
                }
            }
        }
    ' "${1}"
}

is_flutter_project() {
    directory="${1}"

    while true; do
        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/.flutter-version" ] || [ -f "${version_directory}/.fvmrc" ] || [ -f "${version_directory}/.fvm/fvm_config.json" ]; then
                return 0
            fi

            if [ -f "${version_directory}/.tool-versions" ] && [ -n "$(project_update_version_from_tool_versions "${version_directory}/.tool-versions" flutter)" ]; then
                return 0
            fi

            for mise_file in '.mise.local.toml' 'mise.local.toml' '.mise.toml' 'mise.toml'; do
                if [ -f "${version_directory}/${mise_file}" ] && [ -n "$(project_update_version_from_mise_config "${version_directory}/${mise_file}" 'flutter')" ]; then
                    return 0
                fi
            done

            if [ -f "${version_directory}/pubspec.yaml" ] && grep -qE '^[[:space:]]*flutter:' "${version_directory}/pubspec.yaml"; then
                return 0
            fi
        done

        parent_directory="$(dirname "${directory}")"
        if [ "${parent_directory}" = "${directory}" ]; then
            break
        fi
        directory="${parent_directory}"
    done

    return 1
}

resolve_dart_version() {
    directory="${1}"

    while true; do
        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/.dart-version" ]; then
                version="$(project_update_version_from_file "${version_directory}/.dart-version")"
                version="$(normalize_dart_version "${version}")"
                if [ -n "${version}" ]; then
                    printf '%s\n' "${version}"
                    return
                fi
            fi
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            for mise_file in '.mise.local.toml' 'mise.local.toml' '.mise.toml' 'mise.toml'; do
                if [ -f "${version_directory}/${mise_file}" ]; then
                    version="$(project_update_version_from_mise_config "${version_directory}/${mise_file}" 'dart')"
                    version="$(normalize_dart_version "${version}")"
                    if [ -n "${version}" ]; then
                        printf '%s\n' "${version}"
                        return
                    fi
                fi
            done
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/.tool-versions" ]; then
                version="$(project_update_version_from_tool_versions "${version_directory}/.tool-versions" dart)"
                version="$(normalize_dart_version "${version}")"
                if [ -n "${version}" ]; then
                    printf '%s\n' "${version}"
                    return
                fi
            fi
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/pubspec.yaml" ]; then
                version="$(dart_version_from_pubspec "${version_directory}/pubspec.yaml")"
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

resolve_flutter_version() {
    directory="${1}"

    while true; do
        for version_directory in "${directory}" "${directory}/.config"; do
            for version_file in '.flutter-version' '.fvmrc' '.fvm/fvm_config.json'; do
                if [ -f "${version_directory}/${version_file}" ]; then
                    if [ "${version_file}" = '.flutter-version' ]; then
                        version="$(project_update_version_from_file "${version_directory}/${version_file}")"
                    else
                        version="$(flutter_version_from_fvm_config "${version_directory}/${version_file}")"
                    fi
                    version="$(normalize_flutter_version "${version}")"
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
                    version="$(project_update_version_from_mise_config "${version_directory}/${mise_file}" 'flutter')"
                    version="$(normalize_flutter_version "${version}")"
                    if [ -n "${version}" ]; then
                        printf '%s\n' "${version}"
                        return
                    fi
                fi
            done
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/.tool-versions" ]; then
                version="$(project_update_version_from_tool_versions "${version_directory}/.tool-versions" flutter)"
                version="$(normalize_flutter_version "${version}")"
                if [ -n "${version}" ]; then
                    printf '%s\n' "${version}"
                    return
                fi
            fi
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/pubspec.yaml" ]; then
                version="$(flutter_version_from_pubspec "${version_directory}/pubspec.yaml")"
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

    printf '%s\n' 'stable'
}

update_dart_dependencies() (
    pubspec_file="${1}"
    update_target="${2}"

    printf '# Updating Dart / Flutter package file at %s\n' "${pubspec_file}" >&2

    project_directory="$(cd "$(dirname "${pubspec_file}")" && pwd -P)"
    workspace_directory="$(project_update_repository_root "${project_directory}")" || return 1

    if [ "${workspace_directory}" = "${project_directory}" ]; then
        project_path='.'
    else
        project_path="${project_directory#"${workspace_directory}/"}"
    fi

    if is_flutter_project "${project_directory}"; then
        dart_command='flutter'
        dart_version="$(resolve_flutter_version "${project_directory}")"
        dart_image="ghcr.io/cirruslabs/flutter:${dart_version}"
        runtime_name='Flutter'
    else
        dart_command='dart'
        dart_version="$(resolve_dart_version "${project_directory}")"
        dart_image="dart:${dart_version}"
        runtime_name='Dart'
    fi

    printf '# Resolved %s version %s for %s\n' "${runtime_name}" "${dart_version}" "${pubspec_file}" >&2

    dart_lock_directory="${project_directory}"
    dart_is_workspace='false'
    if grep -qE '^[[:space:]]*workspace:' "${pubspec_file}"; then
        dart_is_workspace='true'
    elif grep -qE '^[[:space:]]*resolution:[[:space:]]*workspace([[:space:]#]|$)' "${pubspec_file}"; then
        dart_parent="${project_directory}"
        while [ "${dart_parent}" != "${workspace_directory}" ]; do
            dart_parent="$(dirname "${dart_parent}")"
            if [ -f "${dart_parent}/pubspec.yaml" ] && grep -qE '^[[:space:]]*workspace:' "${dart_parent}/pubspec.yaml"; then
                dart_lock_directory="${dart_parent}"
                dart_is_workspace='true'
                break
            fi
        done
        if [ "${dart_is_workspace}" = 'false' ]; then
            printf 'Unable to find the Dart workspace root for %s.\n' "${pubspec_file}" >&2
            return 1
        fi
    fi
    dart_lock_path="${dart_lock_directory}/pubspec.lock"
    if [ ! -e "${dart_lock_path}" ]; then
        touch "${dart_lock_path}" || return 1
    fi

    dart_temporary="$(mktemp -d)" || return 1
    true >"${dart_temporary}/created-directories"
    # Called by the exit trap.
    # shellcheck disable=SC2317,SC2329
    dart_cleanup() {
        while IFS= read -r dart_created_directory; do
            rmdir "${dart_created_directory}" 2>/dev/null || true
        done <"${dart_temporary}/created-directories"
        rm -rf "${dart_temporary}"
    }
    trap 'dart_cleanup' 0
    trap 'exit 1' HUP INT TERM
    if [ "${dart_is_workspace}" = 'true' ]; then
        if ! docker run --rm \
            --mount "type=bind,src=${workspace_directory},dst=/workdir,readonly" \
            --workdir "/workdir/${project_path}" \
            --env 'PUB_CACHE=/tmp/pub-cache' \
            --entrypoint dart "${dart_image}" \
            pub workspace list --json >"${dart_temporary}/workspace.json"; then
            printf 'Unable to discover Dart workspace members for %s.\n' "${pubspec_file}" >&2
            return 1
        fi
        jq -r '.packages[].path' "${dart_temporary}/workspace.json" >"${dart_temporary}/cache-parents" || return 1
    else
        printf '/workdir/%s\n' "${project_path}" >"${dart_temporary}/cache-parents"
    fi
    true >"${dart_temporary}/cache-seen"
    set -- "${project_directory}/pubspec.yaml" "${dart_lock_path}" --
    while IFS= read -r dart_container_parent; do
        case "${dart_container_parent}" in
        /workdir) dart_cache_parent="${workspace_directory}" ;;
        /workdir/*) dart_cache_parent="${workspace_directory}/${dart_container_parent#/workdir/}" ;;
        *)
            printf 'Dart workspace member is outside the Git repository: %s\n' "${dart_container_parent}" >&2
            return 1
            ;;
        esac
        dart_cache_parent="$(cd "${dart_cache_parent}" && pwd -P)" || return 1
        project_update_repository_root "${dart_cache_parent}" >/dev/null || return 1
        dart_cache_directory="${dart_cache_parent}/.dart_tool"
        if grep -Fqx -- "${dart_cache_directory}" "${dart_temporary}/cache-seen"; then
            continue
        fi
        if [ -L "${dart_cache_directory}" ]; then
            printf 'Cannot use symlinked Dart cache directory %s.\n' "${dart_cache_directory}" >&2
            return 1
        fi
        if [ ! -d "${dart_cache_directory}" ]; then
            mkdir "${dart_cache_directory}" || return 1
            printf '%s\n' "${dart_cache_directory}" >>"${dart_temporary}/created-directories"
        fi
        dart_cache_path="$(project_update_relative_directory "${workspace_directory}" "${dart_cache_directory}")"
        set -- "$@" --mount "type=tmpfs,dst=/workdir/${dart_cache_path}"
        printf '%s\n' "${dart_cache_directory}" >>"${dart_temporary}/cache-seen"
    done <"${dart_temporary}/cache-parents"
    # shellcheck disable=SC2016
    project_update_run_transaction "${workspace_directory}" "$@" \
        --env "PROJECT_DIRECTORY=/workdir/${project_path}" \
        --env 'PUB_CACHE=/tmp/pub-cache' \
        --env "UPDATE_TARGET=${update_target}" \
        --env "DART_COMMAND=${dart_command}" \
        --entrypoint '/bin/sh' \
        "${dart_image}" \
        -c '
            set -euf
            cd "${PROJECT_DIRECTORY}"

            case "${UPDATE_TARGET}" in
            major)
                "${DART_COMMAND}" pub upgrade --major-versions
                ;;
            minor)
                "${DART_COMMAND}" pub upgrade --tighten
                ;;
            patch)
                "${DART_COMMAND}" pub upgrade
                ;;
            lock)
                "${DART_COMMAND}" pub get
                ;;
            esac
        '
)
