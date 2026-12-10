#!/bin/sh
set -euf

source_dir="${source_dir:?source_dir must be set before sourcing this file}"

update_gitman_dependencies() (
    gitman_file="${1}"
    update_target="${2}"
    gitman_directory="$(cd "$(dirname "${gitman_file}")" && pwd -P)"
    gitman_filename="$(basename "${gitman_file}")"
    repository_directory="$(project_update_repository_root "${gitman_directory}")" || return 1
    project_path="$(project_update_relative_directory "${repository_directory}" "${gitman_directory}")"
    python_version="$(resolve_python_version "${gitman_directory}")"

    printf '# Updating gitman file at %s\n' "${gitman_file}" >&2
    printf '# Resolved Python version %s for %s\n' "${python_version}" "${gitman_file}" >&2

    gitman_temporary="$(mktemp -d)" || return 1
    true >"${gitman_temporary}/created-directories"
    # Called by the exit trap.
    # shellcheck disable=SC2317,SC2329
    gitman_cleanup() {
        while IFS= read -r gitman_created_directory; do
            rmdir "${gitman_created_directory}" 2>/dev/null || true
        done <"${gitman_temporary}/created-directories"
        rm -rf "${gitman_temporary}"
    }
    trap 'gitman_cleanup' 0
    trap 'exit 1' HUP INT TERM
    # shellcheck disable=SC2016
    if ! gitman_container_location="$(docker run --rm \
        --mount "type=bind,src=${repository_directory},dst=/workdir,readonly" \
        --mount "type=bind,src=${source_dir}/container-dependencies/gitman,dst=/deps/gitman,readonly" \
        --env "PROJECT_DIRECTORY=/workdir/${project_path}" \
        --env "GITMAN_FILE=${gitman_filename}" \
        --entrypoint /bin/sh "python:${python_version}" -c '
            set -euf
            python -m venv /venv
            /venv/bin/python -m pip install --quiet --disable-pip-version-check --require-hashes --requirement /deps/gitman/requirements.txt
            cd "${PROJECT_DIRECTORY}"
            /venv/bin/python /deps/gitman/location.py "${GITMAN_FILE}"
        ')"; then
        printf 'Unable to determine the Gitman checkout location for %s.\n' "${gitman_file}" >&2
        return 1
    fi
    case "${gitman_container_location}" in
    /workdir/*) gitman_location="${repository_directory}/${gitman_container_location#/workdir/}" ;;
    *)
        printf 'Gitman checkout location cannot be the project root: %s\n' "${gitman_container_location}" >&2
        return 1
        ;;
    esac
    case "${gitman_directory}/" in
    "${gitman_location%/}/"*)
        printf 'Gitman checkout location contains the project being updated: %s\n' "${gitman_location}" >&2
        return 1
        ;;
    *) ;;
    esac
    gitman_missing_directory="${gitman_location}"
    while [ ! -e "${gitman_missing_directory}" ]; do
        printf '%s\n' "${gitman_missing_directory}" >>"${gitman_temporary}/created-directories"
        gitman_missing_directory="$(dirname "${gitman_missing_directory}")"
    done
    mkdir -p "${gitman_location}" "${gitman_temporary}/dependencies" || return 1

    # shellcheck disable=SC2016
    project_update_run_transaction "${repository_directory}" "${gitman_directory}/${gitman_filename}" -- \
        --mount "type=bind,src=${gitman_temporary}/dependencies,dst=${gitman_container_location}" \
        --mount "type=bind,src=${source_dir}/container-dependencies/gitman,dst=/deps/gitman,readonly" \
        --env "PROJECT_DIRECTORY=/workdir/${project_path}" \
        --env "GITMAN_FILE=${gitman_filename}" \
        --env 'GITMAN_CACHE=/tmp/gitman-cache' \
        --env "UPDATE_TARGET=${update_target}" \
        --entrypoint '/bin/sh' \
        "python:${python_version}" \
        -c '
            set -euf
            python -m venv "/venv"
            . "/venv/bin/activate"
            python -m pip install --quiet --disable-pip-version-check --require-hashes --requirement "/deps/gitman/requirements.txt"

            cd "${PROJECT_DIRECTORY}"

            if [ "${UPDATE_TARGET}" = "major" ] || [ "${UPDATE_TARGET}" = "minor" ] || [ "${UPDATE_TARGET}" = "patch" ]; then
                python /deps/gitman/run.py update --force
            elif [ "${UPDATE_TARGET}" = "lock" ]; then
                python /deps/gitman/run.py install --force --fetch
            fi
            python /deps/gitman/run.py lock
        '
)
