#!/bin/sh
set -euf

normalize_haskell_version() {
    version="${1}"

    case "${version}" in
    ghc-*)
        version="${version#ghc-}"
        ;;
    ghc[0-9]*)
        version="${version#ghc}"
        ;;
    *) ;;
    esac

    if project_update_is_simple_version "${version}"; then
        printf '%s\n' "${version}"
    fi
}

haskell_version_from_cabal_project() {
    sed -n -E '/^[[:space:]]*with-compiler:[[:space:]]*/ { s~.*ghc-([0-9]+(\.[0-9]+){0,2}).*~\1~p; q; }' <"${1}"
}

haskell_version_from_cabal_file() {
    sed -n -E '/^[[:space:]]*tested-with:[[:space:]]*/ { s~.*GHC[[:space:]]*==[[:space:]]*([0-9]+(\.[0-9]+){0,2}).*~\1~p; q; }' <"${1}"
}

haskell_version_from_stack_file() {
    sed -n -E '/^[[:space:]]*(compiler|resolver|snapshot):[[:space:]]*ghc-[0-9]+(\.[0-9]+){0,2}([[:space:]]|$)/ { s~.*ghc-([0-9]+(\.[0-9]+){0,2}).*~\1~p; q; }' <"${1}"
}

haskell_workspace_directory() {
    directory="${1}"
    package_directory="${1}"

    while true; do
        if [ -f "${directory}/cabal.project" ]; then
            printf '%s\n' "${directory}"
            return
        fi

        parent_directory="$(dirname "${directory}")"
        if [ "${parent_directory}" = "${directory}" ]; then
            break
        fi
        directory="${parent_directory}"
    done

    printf '%s\n' "${package_directory}"
}

haskell_stack_workspace_directory() {
    directory="${1}"

    while true; do
        if [ -f "${directory}/stack.yaml" ]; then
            printf '%s\n' "${directory}"
            return
        fi

        parent_directory="$(dirname "${directory}")"
        if [ "${parent_directory}" = "${directory}" ]; then
            break
        fi
        directory="${parent_directory}"
    done

    return 1
}

is_haskell_stack_project() {
    package_file="${1}"
    package_directory="$(cd "$(dirname "${package_file}")" && pwd -P)"

    haskell_stack_workspace_directory "${package_directory}" >/dev/null
}

resolve_haskell_version() {
    directory="${1}"

    while true; do
        for version_directory in "${directory}" "${directory}/.config"; do
            for version_file in '.ghc-version' '.haskell-version'; do
                if [ -f "${version_directory}/${version_file}" ]; then
                    version="$(project_update_version_from_file "${version_directory}/${version_file}")"
                    version="$(normalize_haskell_version "${version}")"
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
                    version="$(project_update_version_from_mise_config "${version_directory}/${mise_file}" ghc haskell)"
                    version="$(normalize_haskell_version "${version}")"
                    if [ -n "${version}" ]; then
                        printf '%s\n' "${version}"
                        return
                    fi
                fi
            done
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/.tool-versions" ]; then
                version="$(project_update_version_from_tool_versions "${version_directory}/.tool-versions" ghc haskell)"
                version="$(normalize_haskell_version "${version}")"
                if [ -n "${version}" ]; then
                    printf '%s\n' "${version}"
                    return
                fi
            fi
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/stack.yaml" ]; then
                version="$(haskell_version_from_stack_file "${version_directory}/stack.yaml")"
                version="$(normalize_haskell_version "${version}")"
                if [ -n "${version}" ]; then
                    printf '%s\n' "${version}"
                    return
                fi
            fi
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/cabal.project" ]; then
                version="$(haskell_version_from_cabal_project "${version_directory}/cabal.project")"
                version="$(normalize_haskell_version "${version}")"
                if [ -n "${version}" ]; then
                    printf '%s\n' "${version}"
                    return
                fi
            fi
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            for cabal_file in "${version_directory}"/*.cabal; do
                if [ ! -f "${cabal_file}" ]; then
                    continue
                fi
                version="$(haskell_version_from_cabal_file "${cabal_file}")"
                version="$(normalize_haskell_version "${version}")"
                if [ -n "${version}" ]; then
                    printf '%s\n' "${version}"
                    return
                fi
            done
        done

        parent_directory="$(dirname "${directory}")"
        if [ "${parent_directory}" = "${directory}" ]; then
            break
        fi
        directory="${parent_directory}"
    done

    printf '%s\n' 'latest'
}

update_haskell_cabal_dependencies() {
    cabal_file="${1}"
    update_target="${2}"
    package_directory="$(cd "$(dirname "${cabal_file}")" && pwd -P)"
    repository_directory="$(project_update_repository_root "${package_directory}")" || return 1
    workspace_directory="$(haskell_workspace_directory "${package_directory}")"
    project_update_repository_root "${workspace_directory}" >/dev/null || return 1
    workspace_path="$(project_update_relative_directory "${repository_directory}" "${workspace_directory}")"
    freeze_file_path="${workspace_directory}/cabal.project.freeze"
    haskell_version="$(resolve_haskell_version "${package_directory}")"

    printf '# Updating Haskell Cabal package at %s\n' "${cabal_file}" >&2
    printf '# Resolved Haskell version %s for %s\n' "${haskell_version}" "${cabal_file}" >&2

    if [ ! -e "${freeze_file_path}" ]; then
        touch "${freeze_file_path}"
    fi

    # shellcheck disable=SC2016
    project_update_run_transaction "${repository_directory}" "${freeze_file_path}" -- \
        --env "PROJECT_DIRECTORY=/workdir/${workspace_path}" \
        --env "UPDATE_TARGET=${update_target}" \
        --entrypoint '/bin/sh' \
        "haskell:${haskell_version}" \
        -c '
            set -euf
            cd "${PROJECT_DIRECTORY}"

            case "${UPDATE_TARGET}" in
            major | minor | patch)
                cabal update
                ;;
            lock)
                ;;
            esac

            cabal freeze --builddir=/tmp/cabal-build
        '
}

update_haskell_stack_dependencies() (
    stack_file="${1}"
    update_target="${2}"
    stack_directory="$(cd "$(dirname "${stack_file}")" && pwd -P)"
    repository_directory="$(project_update_repository_root "${stack_directory}")" || return 1
    project_path="$(project_update_relative_directory "${repository_directory}" "${stack_directory}")"
    stack_lock_path="${stack_directory}/stack.yaml.lock"
    haskell_version="$(resolve_haskell_version "${stack_directory}")"

    printf '# Updating Haskell Stack project at %s\n' "${stack_file}" >&2
    printf '# Resolved Haskell version %s for %s\n' "${haskell_version}" "${stack_file}" >&2

    if [ ! -e "${stack_lock_path}" ]; then
        touch "${stack_lock_path}"
    fi

    stack_work_directory="${stack_directory}/.stack-work"
    stack_work_created='false'
    if [ -L "${stack_work_directory}" ]; then
        printf 'Cannot use symlinked Stack work directory %s.\n' "${stack_work_directory}" >&2
        return 1
    fi
    if [ ! -d "${stack_work_directory}" ]; then
        mkdir "${stack_work_directory}" || return 1
        stack_work_created='true'
    fi
    # Called by the exit trap.
    # shellcheck disable=SC2317,SC2329
    stack_cleanup() {
        if [ "${stack_work_created}" = 'true' ]; then
            rmdir "${stack_work_directory}" 2>/dev/null || true
        fi
    }
    trap 'stack_cleanup' 0
    trap 'exit 1' HUP INT TERM
    stack_work_path="$(project_update_relative_directory "${repository_directory}" "${stack_work_directory}")"
    # shellcheck disable=SC2016
    project_update_run_transaction "${repository_directory}" "${stack_lock_path}" -- \
        --mount "type=tmpfs,dst=/workdir/${stack_work_path}" \
        --env "PROJECT_DIRECTORY=/workdir/${project_path}" \
        --env 'STACK_ROOT=/tmp/stack-root' \
        --env "UPDATE_TARGET=${update_target}" \
        --entrypoint '/bin/sh' \
        "haskell:${haskell_version}" \
        -c '
            set -euf
            cd "${PROJECT_DIRECTORY}"

            case "${UPDATE_TARGET}" in
            major | minor | patch)
                stack --work-dir .stack-work update
                ;;
            lock)
                ;;
            esac

            stack --work-dir .stack-work config build-files
        '
)
