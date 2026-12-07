#!/bin/sh
set -euf

source_dir="${source_dir:?source_dir must be set before sourcing this file}"

is_python_version() {
    printf '%s\n' "${1}" | grep -qE '^[0-9]+(\.[0-9]+){0,2}$'
}

python_version_from_runtime_file() {
    sed -n -E 's~[[:space:]]*#.*$~~;s~^[[:space:]]+~~;s~[[:space:]]+$~~;s~^python-([0-9]+(\.[0-9]+){0,2})$~\1~p' <"${1}"
}

python_version_from_pipfile() {
    awk -F '=' '
        function trim(value) {
            sub(/^[[:space:]]+/, "", value)
            sub(/[[:space:]]+$/, "", value)
            return value
        }

        {
            line = $0
            sub(/[[:space:]]*#.*/, "", line)
            if (line ~ /^[[:space:]]*\[requires\][[:space:]]*$/) {
                in_requires = 1
                next
            }
            if (line ~ /^[[:space:]]*\[/) {
                in_requires = 0
                next
            }
            if (!in_requires) {
                next
            }

            key = trim($1)
            value = trim($2)
            gsub(/^[\"\047]|[\"\047]$/, "", value)
            if (key == "python_full_version") {
                full_version = value
            } else if (key == "python_version") {
                version = value
            }
        }

        END {
            if (full_version != "") {
                print full_version
            } else if (version != "") {
                print version
            }
        }
    ' "${1}"
}

python_version_from_pyproject() {
    awk '
        function trim(value) {
            sub(/^[[:space:]]+/, "", value)
            sub(/[[:space:]]+$/, "", value)
            return value
        }

        {
            line = $0
            sub(/[[:space:]]*#.*/, "", line)
            if (line ~ /^[[:space:]]*\[project\][[:space:]]*$/) {
                in_project = 1
                next
            }
            if (line ~ /^[[:space:]]*\[/) {
                in_project = 0
                next
            }
            key = line
            sub(/[[:space:]]*=.*/, "", key)
            if (!in_project || trim(key) != "requires-python") {
                next
            }

            value = line
            sub(/^[^=]*=[[:space:]]*/, "", value)
            value = trim(value)
            gsub(/^[\"\047]|[\"\047]$/, "", value)
            sub(/^==/, "", value)
            print value
            exit
        }
    ' "${1}"
}

resolve_python_version() {
    directory="${1}"

    while true; do
        for version_directory in "${directory}" "${directory}/.config"; do
            for version_file in '.python-version' '.python-versions'; do
                if [ -f "${version_directory}/${version_file}" ]; then
                    version="$(project_update_numeric_version_from_file "${version_directory}/${version_file}")"
                    if is_python_version "${version}"; then
                        printf '%s\n' "${version}"
                        return
                    fi
                fi
            done
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            for mise_file in '.mise.local.toml' 'mise.local.toml' '.mise.toml' 'mise.toml'; do
                if [ -f "${version_directory}/${mise_file}" ]; then
                    version="$(project_update_version_from_mise_config "${version_directory}/${mise_file}" python python3)"
                    if is_python_version "${version}"; then
                        printf '%s\n' "${version}"
                        return
                    fi
                fi
            done
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/.tool-versions" ]; then
                version="$(project_update_version_from_tool_versions "${version_directory}/.tool-versions" python python3)"
                if is_python_version "${version}"; then
                    printf '%s\n' "${version}"
                    return
                fi
            fi
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/runtime.txt" ]; then
                version="$(python_version_from_runtime_file "${version_directory}/runtime.txt")"
                if is_python_version "${version}"; then
                    printf '%s\n' "${version}"
                    return
                fi
            fi
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/Pipfile" ]; then
                version="$(python_version_from_pipfile "${version_directory}/Pipfile")"
                if is_python_version "${version}"; then
                    printf '%s\n' "${version}"
                    return
                fi
            fi
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/pyproject.toml" ]; then
                version="$(python_version_from_pyproject "${version_directory}/pyproject.toml")"
                if is_python_version "${version}"; then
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

python_prepare_local_dependencies() (
    python_repository="${1}"
    python_project_path="${2}"
    python_version="${3}"
    python_file="${4}"
    python_kind="${5}"
    python_temporary="${6}"
    python_target="${7}"

    if ! docker run --rm \
        --mount "type=bind,src=${python_repository},dst=/workdir,readonly" \
        --mount "type=bind,src=${source_dir}/container-dependencies/pip-tools,dst=/deps/pip-tools,readonly" \
        --workdir "/workdir/${python_project_path}" \
        --entrypoint python "python:${python_version}" \
        /deps/pip-tools/local-directories.py "${python_kind}" "./${python_file}" >"${python_temporary}/dependencies.json"; then
        printf 'Unable to discover local Python dependencies for %s.\n' "${python_file}" >&2
        return 1
    fi

    jq -r '.directories[]' "${python_temporary}/dependencies.json" >"${python_temporary}/paths" || return 1
    jq -r '.requirements_files[]' "${python_temporary}/dependencies.json" >"${python_temporary}/requirements-files" || return 1
    true >"${python_temporary}/mounts"
    python_index=0
    while IFS= read -r python_container_path; do
        case "${python_container_path}" in
        /workdir/*) python_local_path="${python_repository}/${python_container_path#/workdir/}" ;;
        *)
            printf 'Cannot copy local Python dependency %s.\n' "${python_container_path}" >&2
            return 1
            ;;
        esac
        case "${python_repository}/${python_project_path}/" in
        "${python_local_path%/}/"*)
            printf 'Local Python dependency %s contains the project being updated; it cannot be made writable safely.\n' "${python_local_path}" >&2
            return 1
            ;;
        *) ;;
        esac
        if [ "${python_kind}" = 'requirements' ] && [ "${python_target}" != 'lock' ]; then
            while IFS= read -r python_included_file; do
                case "${python_included_file}" in
                "${python_container_path%/}/"*)
                    printf 'Included requirements file %s is inside writable dependency %s.\n' "${python_included_file}" "${python_container_path}" >&2
                    return 1
                    ;;
                *) ;;
                esac
            done <"${python_temporary}/requirements-files"
        fi
        python_index=$((python_index + 1))
        mkdir "${python_temporary}/dependency-${python_index}" || return 1
        cp -R "${python_local_path}/." "${python_temporary}/dependency-${python_index}/" || return 1
        printf 'type=bind,src=%s,dst=%s\n' "${python_temporary}/dependency-${python_index}" "${python_container_path}" >>"${python_temporary}/mounts"
    done <"${python_temporary}/paths"
)

update_python_requirements() (
    requirements_file="${1}"
    update_target="${2}"

    printf '# Updating pip requirements file at %s\n' "${requirements_file}" >&2

    requirements_directory="$(cd "$(dirname "${requirements_file}")" && pwd -P)"
    repository_directory="$(project_update_repository_root "${requirements_directory}")" || return 1
    project_path="$(project_update_relative_directory "${repository_directory}" "${requirements_directory}")"
    requirements_path="${requirements_directory}/$(basename "${requirements_file}")"
    python_version="$(resolve_python_version "${requirements_directory}")"

    case "${requirements_file}" in
    *.in)
        requirements_docker_filename="$(basename "${requirements_file}")"
        lockfile="${requirements_file%.in}.txt"
        ;;
    *.txt)
        requirements_docker_filename="$(basename "${requirements_file}")"
        lockfile=''
        ;;
    *)
        printf 'Unsupported Python requirements file %s\n' "${requirements_file}" >&2
        return 1
        ;;
    esac

    printf '# Resolved Python version %s for %s\n' "${python_version}" "${requirements_file}" >&2

    set -- "${requirements_path}"
    lockfile_name=''
    if [ -n "${lockfile}" ]; then
        if [ ! -e "${lockfile}" ]; then
            touch "${lockfile}" || return 1
        fi
        lockfile_path="${requirements_directory}/$(basename "${lockfile}")"
        lockfile_name="$(basename "${lockfile}")"
        set -- "$@" "${lockfile_path}"
    fi

    if [ "${update_target}" = 'lock' ] && [ -z "${lockfile_name}" ]; then
        return
    fi

    python_temporary="$(mktemp -d)" || return 1
    trap 'rm -rf "${python_temporary}"' 0
    trap 'exit 1' HUP INT TERM
    python_prepare_local_dependencies "${repository_directory}" "${project_path}" "${python_version}" "${requirements_docker_filename}" requirements "${python_temporary}" "${update_target}" || return 1
    if [ "${update_target}" != 'lock' ]; then
        while IFS= read -r python_requirement_file; do
            case "${python_requirement_file}" in
            /workdir/*) set -- "$@" "${repository_directory}/${python_requirement_file#/workdir/}" ;;
            *)
                printf 'Included Python requirements file is outside the Git repository: %s\n' "${python_requirement_file}" >&2
                return 1
                ;;
            esac
        done <"${python_temporary}/requirements-files"
    fi
    set -- "$@" --
    while IFS= read -r python_mount; do
        set -- "$@" --mount "${python_mount}"
    done <"${python_temporary}/mounts"

    # shellcheck disable=SC2016
    project_update_run_transaction "${repository_directory}" "$@" \
        --mount "type=bind,src=${source_dir}/container-dependencies/pur,dst=/deps/pur,readonly" \
        --mount "type=bind,src=${source_dir}/container-dependencies/pip-tools,dst=/deps/pip-tools,readonly" \
        --env "REQUIREMENTS_FILE=${requirements_docker_filename}" \
        --env "LOCKFILE=${lockfile_name}" \
        --env "PROJECT_DIRECTORY=/workdir/${project_path}" \
        --env "UPDATE_TARGET=${update_target}" \
        --entrypoint '/bin/sh' \
        "python:${python_version}" \
        -c '
            set -euf
            cd "${PROJECT_DIRECTORY}"
            if [ "${UPDATE_TARGET}" != "lock" ]; then
                python3 -m venv /venv-pur
                /venv-pur/bin/python -m pip install --quiet --disable-pip-version-check --require-hashes --requirement /deps/pur/requirements.txt
                case "${UPDATE_TARGET}" in
                major) /venv-pur/bin/pur --force --requirement "./${REQUIREMENTS_FILE}" ;;
                minor | patch) /venv-pur/bin/pur --force "--${UPDATE_TARGET}" "*" --requirement "./${REQUIREMENTS_FILE}" ;;
                esac
            fi
            if [ -n "${LOCKFILE}" ]; then
                python3 -m venv /venv-pip-tools
                /venv-pip-tools/bin/python -m pip install --quiet --disable-pip-version-check --require-hashes --requirement /deps/pip-tools/requirements.txt
                PYTHONPATH=/deps/pip-tools/in-place PYTHONDONTWRITEBYTECODE=1 /venv-pip-tools/bin/pip-compile --allow-unsafe --generate-hashes --output-file="./${LOCKFILE}" --strip-extras "./${REQUIREMENTS_FILE}"
                /venv-pip-tools/bin/python /deps/pip-tools/normalize-local-paths.py /workdir "./${LOCKFILE}"
            fi
        '
)

update_python_pipfile() (
    pipfile="${1}"
    update_target="${2}"
    pipfile_directory="$(cd "$(dirname "${pipfile}")" && pwd -P)"
    repository_directory="$(project_update_repository_root "${pipfile_directory}")" || return 1
    project_path="$(project_update_relative_directory "${repository_directory}" "${pipfile_directory}")"
    pipfile_lock_path="${pipfile_directory}/Pipfile.lock"
    python_version="$(resolve_python_version "${pipfile_directory}")"

    printf '# Updating Pipfile at %s\n' "${pipfile}" >&2
    printf '# Resolved Python version %s for %s\n' "${python_version}" "${pipfile}" >&2

    if [ ! -e "${pipfile_lock_path}" ]; then
        touch "${pipfile_lock_path}"
    fi

    python_temporary="$(mktemp -d)" || return 1
    trap 'rm -rf "${python_temporary}"' 0
    trap 'exit 1' HUP INT TERM
    python_prepare_local_dependencies "${repository_directory}" "${project_path}" "${python_version}" Pipfile pipfile "${python_temporary}" "${update_target}" || return 1
    set -- "${pipfile_directory}/Pipfile" "${pipfile_lock_path}" --
    while IFS= read -r python_mount; do
        set -- "$@" --mount "${python_mount}"
    done <"${python_temporary}/mounts"

    # shellcheck disable=SC2016
    project_update_run_transaction "${repository_directory}" "$@" \
        --mount "type=bind,src=${source_dir}/container-dependencies/pipenv,dst=/deps/pipenv,readonly" \
        --env "PROJECT_DIRECTORY=/workdir/${project_path}" \
        --env "UPDATE_TARGET=${update_target}" \
        --entrypoint '/bin/sh' \
        "python:${python_version}" \
        -c '
            set -euf
            python -m venv "/venv"
            . "/venv/bin/activate"
            python -m pip install --quiet --disable-pip-version-check --require-hashes --requirement "/deps/pipenv/requirements.txt"

            cd "${PROJECT_DIRECTORY}"

            export PIPENV_NOSPIN=1
            export PIPENV_VENV_IN_PROJECT=0
            export PIPENV_YES=1

            case "${UPDATE_TARGET}" in
            major | minor | patch)
                pipenv update --all
                ;;
            lock)
                pipenv lock
                ;;
            esac
        '
)
