#!/bin/sh
set -euf

source_dir="${source_dir:?source_dir must be set before sourcing this file}"

is_rust_version() {
    printf '%s\n' "${1}" | grep -qE '^(latest|stable|beta|nightly|[0-9]+(\.[0-9]+){0,2})$'
}

rust_version_from_toolchain_file() {
    awk -F '=' '
        function trim(value) {
            sub(/^[[:space:]]+/, "", value)
            sub(/[[:space:]]+$/, "", value)
            return value
        }

        {
            line = $0
            sub(/[[:space:]]*#.*/, "", line)
            line = trim(line)
            if (line ~ /^channel[[:space:]]*=/) {
                value = trim($2)
                gsub(/^[\"\047]|[\"\047]$/, "", value)
                found_channel = 1
                print value
                exit
            }
            if (fallback == "" && line !~ /^\[/ && line !~ /=/) {
                fallback = line
            }
        }

        END {
            if (!found_channel && fallback != "") {
                print fallback
            }
        }
    ' "${1}"
}

rust_version_from_cargo_toml() {
    awk -F '=' '
        function trim(value) {
            sub(/^[[:space:]]+/, "", value)
            sub(/[[:space:]]+$/, "", value)
            return value
        }

        {
            line = $0
            sub(/[[:space:]]*#.*/, "", line)
            if (line ~ /^[[:space:]]*\[package\][[:space:]]*$/) {
                in_package = 1
                next
            }
            if (line ~ /^[[:space:]]*\[/) {
                in_package = 0
                next
            }
            if (in_package && trim($1) == "rust-version") {
                value = trim($2)
                gsub(/^[\"\047]|[\"\047]$/, "", value)
                print value
                exit
            }
        }
    ' "${1}"
}

rust_workspace_directory() {
    directory="${1}"
    project_directory="${1}"

    while true; do
        if [ -f "${directory}/Cargo.toml" ] && grep -qE '^[[:space:]]*\[workspace\][[:space:]]*$' "${directory}/Cargo.toml"; then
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

resolve_rust_version() {
    directory="${1}"

    while true; do
        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/.rust-version" ]; then
                version="$(project_update_version_from_file "${version_directory}/.rust-version")"
                if is_rust_version "${version}"; then
                    printf '%s\n' "${version}"
                    return
                fi
            fi
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            for toolchain_file in 'rust-toolchain.toml' 'rust-toolchain'; do
                if [ -f "${version_directory}/${toolchain_file}" ]; then
                    version="$(rust_version_from_toolchain_file "${version_directory}/${toolchain_file}")"
                    if is_rust_version "${version}"; then
                        printf '%s\n' "${version}"
                        return
                    fi
                fi
            done
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            for mise_file in '.mise.local.toml' 'mise.local.toml' '.mise.toml' 'mise.toml'; do
                if [ -f "${version_directory}/${mise_file}" ]; then
                    version="$(project_update_version_from_mise_config "${version_directory}/${mise_file}" rust)"
                    if is_rust_version "${version}"; then
                        printf '%s\n' "${version}"
                        return
                    fi
                fi
            done
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/.tool-versions" ]; then
                version="$(project_update_version_from_tool_versions "${version_directory}/.tool-versions" rust)"
                if is_rust_version "${version}"; then
                    printf '%s\n' "${version}"
                    return
                fi
            fi
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/Cargo.toml" ]; then
                version="$(rust_version_from_cargo_toml "${version_directory}/Cargo.toml")"
                if is_rust_version "${version}"; then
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

update_rust_dependencies() (
    cargo_file="${1}"
    update_target="${2}"

    printf '# Updating cargo file at %s\n' "${cargo_file}" >&2

    project_directory="$(cd "$(dirname "${cargo_file}")" && pwd -P)"
    repository_directory="$(project_update_repository_root "${project_directory}")" || return 1
    rust_version="$(resolve_rust_version "${project_directory}")"
    cargo_edit_version="$(sed -nE 's/^cargo-edit = "([0-9]+\.[0-9]+\.[0-9]+)"$/\1/p' "${source_dir}/container-dependencies/cargo-edit/Cargo.toml")"

    project_path="$(project_update_relative_directory "${repository_directory}" "${project_directory}")"

    printf '# Resolved Rust version %s for %s\n' "${rust_version}" "${cargo_file}" >&2

    if [ -z "${cargo_edit_version}" ]; then
        printf 'Unable to determine the locked cargo-edit version\n' >&2
        return 1
    fi

    rust_metadata_directory="$(mktemp -d)" || return 1
    trap 'rm -rf "${rust_metadata_directory}"' 0
    trap 'exit 1' HUP INT TERM
    if ! docker run --rm \
        --mount "type=bind,src=${repository_directory},dst=/workdir,readonly" \
        --workdir "/workdir/${project_path}" \
        --env 'CARGO_HOME=/tmp/cargo' \
        --env 'CARGO_TARGET_DIR=/tmp/cargo-target' \
        --entrypoint cargo "rust:${rust_version}" \
        metadata --format-version 1 --no-deps --offline >"${rust_metadata_directory}/metadata.json"; then
        printf 'Unable to discover Cargo workspace files for %s.\n' "${cargo_file}" >&2
        return 1
    fi
    jq -r '. as $metadata | ([.workspace_root + "/Cargo.toml"] + [.packages[] | select(.id as $id | $metadata.workspace_members | index($id)) | .manifest_path]) | unique[]' \
        "${rust_metadata_directory}/metadata.json" >"${rust_metadata_directory}/manifests" || return 1
    rust_workspace_path="$(jq -r '.workspace_root' "${rust_metadata_directory}/metadata.json")" || return 1
    case "${rust_workspace_path}" in
    /workdir) workspace_directory="${repository_directory}" ;;
    /workdir/*) workspace_directory="${repository_directory}/${rust_workspace_path#/workdir/}" ;;
    *)
        printf 'Cargo workspace is outside the Git repository: %s\n' "${rust_workspace_path}" >&2
        return 1
        ;;
    esac
    cargo_lock_path="${workspace_directory}/Cargo.lock"
    if [ ! -e "${cargo_lock_path}" ]; then
        touch "${cargo_lock_path}" || return 1
    fi
    set -- "${cargo_lock_path}"
    while IFS= read -r rust_manifest; do
        case "${rust_manifest}" in
        /workdir/*) set -- "$@" "${repository_directory}/${rust_manifest#/workdir/}" ;;
        *)
            printf 'Cargo workspace manifest is outside the Git repository: %s\n' "${rust_manifest}" >&2
            return 1
            ;;
        esac
    done <"${rust_metadata_directory}/manifests"

    # shellcheck disable=SC2016
    project_update_run_transaction "${repository_directory}" "$@" -- \
        --mount "type=bind,src=${source_dir}/container-dependencies/cargo-edit,dst=/deps/cargo-edit,readonly" \
        --env "PROJECT_DIRECTORY=/workdir/${project_path}" \
        --env 'CARGO_TARGET_DIR=/tmp/cargo-target' \
        --env "UPDATE_TARGET=${update_target}" \
        --env "CARGO_EDIT_VERSION=${cargo_edit_version}" \
        --entrypoint '/bin/sh' \
        "rust:${rust_version}" \
        -c '
            set -euf
            cd "${PROJECT_DIRECTORY}"

            case "${UPDATE_TARGET}" in
            major)
                cargo fetch --locked --manifest-path "/deps/cargo-edit/Cargo.toml"
                cargo install cargo-edit --version "${CARGO_EDIT_VERSION}" --locked
                cargo upgrade --incompatible
                ;;
            minor)
                cargo fetch --locked --manifest-path "/deps/cargo-edit/Cargo.toml"
                cargo install cargo-edit --version "${CARGO_EDIT_VERSION}" --locked
                cargo upgrade
                ;;
            patch | lock)
                ;;
            esac

            cargo update
        '
)
