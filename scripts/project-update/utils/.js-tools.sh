#!/bin/sh
set -euf

source_dir="${source_dir:?source_dir must be set before sourcing this file}"

detect_nodejs_package_manager() {
    if [ -e "${1}/pnpm-lock.yaml" ]; then
        printf '%s\n' 'pnpm'
    elif [ -e "${1}/yarn.lock" ]; then
        printf '%s\n' 'yarn'
    elif [ -e "${1}/bun.lock" ] || [ -e "${1}/bun.lockb" ]; then
        printf '%s\n' 'bun'
    else
        printf '%s\n' 'npm'
    fi
}

nodejs_workspace_directory() (
    workspace_candidate="${1}"
    workspace_limit="${2}"
    while true; do
        if [ -f "${workspace_candidate}/pnpm-workspace.yaml" ]; then
            printf '%s\n' "${workspace_candidate}"
            return
        fi
        if [ -f "${workspace_candidate}/package.json" ] && jq -e '(.workspaces // null) != null' "${workspace_candidate}/package.json" >/dev/null 2>&1; then
            printf '%s\n' "${workspace_candidate}"
            return
        fi
        if [ "${workspace_candidate}" = "${workspace_limit}" ]; then
            break
        fi
        workspace_candidate="$(dirname "${workspace_candidate}")"
    done
    printf '%s\n' "${1}"
)

is_nodejs_version() {
    printf '%s\n' "${1}" | grep -qE '^(latest|lts|lts-[[:alnum:]-]+|[0-9]+(\.[0-9]+){0,2})$'
}

normalize_nodejs_version() {
    version="${1}"

    case "${version}" in
    v*)
        version="${version#v}"
        ;;
    node | latest)
        version='latest'
        ;;
    lts/'*')
        version='lts'
        ;;
    lts/*)
        version="lts-${version#lts/}"
        ;;
    *) ;;
    esac

    if is_nodejs_version "${version}"; then
        printf '%s\n' "${version}"
    fi
}

nodejs_version_from_version_file() {
    sed -n -E 's~[[:space:]]*#.*$~~;s~^[[:space:]]+~~;s~[[:space:]]+$~~;/^[^=[:space:]]+$/{ p; q; }' <"${1}"
}

nodejs_version_from_tool_versions() {
    awk '
        {
            sub(/[[:space:]]*#.*/, "")
            if ($1 == "node" || $1 == "nodejs") {
                print $2
                exit
            }
        }
    ' "${1}"
}

nodejs_version_from_mise_config() {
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
            if (line ~ /^[[:space:]]*\[tools\.(node|nodejs)\][[:space:]]*$/) {
                section = "nodejs"
                next
            }
            if (line ~ /^[[:space:]]*\[/) {
                section = ""
                next
            }

            key = trim($1)
            value = trim($2)
            gsub(/^[\"\047]|[\"\047]$/, "", value)
            if ((section == "tools" && (key == "node" || key == "nodejs")) || (section == "nodejs" && key == "version")) {
                print value
                exit
            }
        }
    ' "${1}"
}

nodejs_version_from_package_json() {
    if ! command -v node >/dev/null 2>&1; then
        return
    fi

    node -e '
        const fs = require("fs");
        try {
            const packageJson = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
            const version = (packageJson.volta && packageJson.volta.node) || (packageJson.engines && packageJson.engines.node);
            if (typeof version === "string") {
                process.stdout.write(version);
            }
        } catch {
            process.exitCode = 1;
        }
    ' "${1}" 2>/dev/null || true
}

resolve_nodejs_version() {
    directory="${1}"

    while true; do
        for version_directory in "${directory}" "${directory}/.config"; do
            for version_file in '.node-version' '.nvmrc'; do
                if [ -f "${version_directory}/${version_file}" ]; then
                    version="$(nodejs_version_from_version_file "${version_directory}/${version_file}")"
                    version="$(normalize_nodejs_version "${version}")"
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
                    version="$(nodejs_version_from_mise_config "${version_directory}/${mise_file}")"
                    version="$(normalize_nodejs_version "${version}")"
                    if [ -n "${version}" ]; then
                        printf '%s\n' "${version}"
                        return
                    fi
                fi
            done
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/.tool-versions" ]; then
                version="$(nodejs_version_from_tool_versions "${version_directory}/.tool-versions")"
                version="$(normalize_nodejs_version "${version}")"
                if [ -n "${version}" ]; then
                    printf '%s\n' "${version}"
                    return
                fi
            fi
        done

        for version_directory in "${directory}" "${directory}/.config"; do
            if [ -f "${version_directory}/package.json" ]; then
                version="$(nodejs_version_from_package_json "${version_directory}/package.json")"
                version="$(normalize_nodejs_version "${version}")"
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

update_nodejs_dependencies() (
    package_file="${1}"
    update_target="${2}"
    package_directory="$(dirname "${package_file}")"
    package_directory="$(cd "${package_directory}" && pwd -P)"
    repository_directory="$(project_update_repository_root "${package_directory}")" || return 1
    project_path="$(project_update_relative_directory "${repository_directory}" "${package_directory}")"
    nodejs_workspace="$(nodejs_workspace_directory "${package_directory}" "${repository_directory}")"
    package_manager="$(detect_nodejs_package_manager "${package_directory}")"
    if [ "${package_manager}" = 'npm' ] && [ ! -e "${package_directory}/package-lock.json" ] && [ "${nodejs_workspace}" != "${package_directory}" ]; then
        package_manager="$(detect_nodejs_package_manager "${nodejs_workspace}")"
    fi
    if [ "${package_manager}" = 'npm' ] && [ ! -e "${package_directory}/package-lock.json" ] && [ ! -e "${nodejs_workspace}/package-lock.json" ]; then
        if [ -f "${nodejs_workspace}/pnpm-workspace.yaml" ]; then
            package_manager='pnpm'
        elif [ -f "${nodejs_workspace}/package.json" ]; then
            declared_package_manager="$(jq -r '.packageManager // "" | split("@")[0]' "${nodejs_workspace}/package.json")"
            case "${declared_package_manager}" in
            npm | pnpm | yarn | bun) package_manager="${declared_package_manager}" ;;
            *) ;;
            esac
        fi
    fi
    nodejs_version="$(resolve_nodejs_version "$(cd "${package_directory}" && pwd -P)")"
    ncu_target="${update_target}"

    if [ "${update_target}" = 'major' ]; then
        ncu_target='latest'
    fi

    printf '# Updating %s package file at %s\n' "${package_manager}" "${package_file}" >&2
    printf '# Resolved NodeJS version %s for %s\n' "${nodejs_version}" "${package_file}" >&2

    if [ ! -e "${HOME}/.npmrc" ] || [ "$(wc -c <"${HOME}/.npmrc")" -eq '0' ]; then
        printf '# Placeholder\n' >>"${HOME}/.npmrc"
    fi

    tmpdir="$(mktemp -d)" || return 1
    trap 'rm -rf "${tmpdir}"' 0
    trap 'exit 1' HUP INT TERM
    cp -R "${repository_directory}/." "${tmpdir}/"
    tmp_project_directory="${tmpdir}/${project_path}"

    if [ "${update_target}" != 'lock' ]; then
        # shellcheck disable=SC2016
        run_update_command docker run --rm \
            --mount "type=bind,src=${tmpdir},dst=/app,readonly=false" \
            --mount "type=bind,src=${HOME}/.npmrc,dst=/root/.npmrc,readonly=true" \
            --mount "type=bind,src=${source_dir}/container-dependencies/npm-check-updates,dst=/deps/npm-check-updates,readonly" \
            --env "NCU_TARGET=${ncu_target}" \
            --env "PACKAGE_MANAGER=${package_manager}" \
            --env "PROJECT_DIRECTORY=/app/${project_path}" \
            --entrypoint '/bin/sh' \
            --user 'root' \
            "node:${nodejs_version}" \
            -c '
                set -euf
                mkdir "/tmp/deps"
                cp "/deps/npm-check-updates/package.json" "/deps/npm-check-updates/package-lock.json" "/tmp/deps/"
                npm ci --prefix "/tmp/deps" --no-audit --no-fund --no-progress --no-save --loglevel=error
                export PATH="/tmp/deps/node_modules/.bin:${PATH}"
                ncu --upgrade --cwd "${PROJECT_DIRECTORY}" --packageManager "${PACKAGE_MANAGER}" --target "${NCU_TARGET}"
            '
    fi

    case "${package_manager}" in
    npm)
        # shellcheck disable=SC2016
        run_update_command docker run --rm \
            --mount "type=bind,src=${tmpdir},dst=/app,readonly=false" \
            --mount "type=bind,src=${HOME}/.npmrc,dst=/root/.npmrc,readonly=true" \
            --env CYPRESS_INSTALL_BINARY='0' \
            --env PUPPETEER_SKIP_CHROMIUM_DOWNLOAD='true' \
            --env PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD='1' \
            --env NODE_OPTIONS='--dns-result-order=ipv4first' \
            --env PROJECT_DIRECTORY="/app/${project_path}" \
            --entrypoint '/bin/sh' \
            --user 'root' \
            "node:${nodejs_version}" \
            -c '
                set -euf
                cd "${PROJECT_DIRECTORY}"
                npm install --ignore-scripts --no-progress --no-audit --no-fund --loglevel=error
                npm dedupe --ignore-scripts --no-progress --no-audit --no-fund --loglevel=error
            '
        lockfile='package-lock.json'
        ;;
    pnpm)
        # shellcheck disable=SC2016
        run_update_command docker run --rm \
            --mount "type=bind,src=${tmpdir},dst=/app,readonly=false" \
            --mount "type=bind,src=${HOME}/.npmrc,dst=/root/.npmrc,readonly=true" \
            --mount "type=bind,src=${source_dir}/container-dependencies/corepack,dst=/deps/corepack,readonly" \
            --env CYPRESS_INSTALL_BINARY='0' \
            --env PUPPETEER_SKIP_CHROMIUM_DOWNLOAD='true' \
            --env PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD='1' \
            --env NODE_OPTIONS='--dns-result-order=ipv4first' \
            --env PROJECT_DIRECTORY="/app/${project_path}" \
            --entrypoint '/bin/sh' \
            --user 'root' \
            "node:${nodejs_version}" \
            -c '
                set -euf
                mkdir "/tmp/deps"
                cp "/deps/corepack/package.json" "/deps/corepack/package-lock.json" "/tmp/deps/"
                npm ci --prefix "/tmp/deps" --no-audit --no-fund --no-progress --no-save --loglevel=error
                export PATH="/tmp/deps/node_modules/.bin:${PATH}"
                corepack pnpm install --dir "${PROJECT_DIRECTORY}" --lockfile-only --ignore-scripts --no-frozen-lockfile --reporter=silent
            '
        lockfile='pnpm-lock.yaml'
        ;;
    yarn)
        # shellcheck disable=SC2016
        run_update_command docker run --rm \
            --mount "type=bind,src=${tmpdir},dst=/app,readonly=false" \
            --mount "type=bind,src=${HOME}/.npmrc,dst=/root/.npmrc,readonly=true" \
            --mount "type=bind,src=${source_dir}/container-dependencies/corepack,dst=/deps/corepack,readonly" \
            --env CYPRESS_INSTALL_BINARY='0' \
            --env PUPPETEER_SKIP_CHROMIUM_DOWNLOAD='true' \
            --env PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD='1' \
            --env NODE_OPTIONS='--dns-result-order=ipv4first' \
            --env PROJECT_DIRECTORY="/app/${project_path}" \
            --entrypoint '/bin/sh' \
            --user 'root' \
            "node:${nodejs_version}" \
            -c '
                set -euf
                mkdir "/tmp/deps"
                cp "/deps/corepack/package.json" "/deps/corepack/package-lock.json" "/tmp/deps/"
                npm ci --prefix "/tmp/deps" --no-audit --no-fund --no-progress --no-save --loglevel=error
                export PATH="/tmp/deps/node_modules/.bin:${PATH}"
                if corepack yarn --version | grep -q "^1\\."; then
                    corepack yarn install --cwd "${PROJECT_DIRECTORY}" --ignore-scripts --non-interactive --no-progress
                else
                    corepack yarn install --cwd "${PROJECT_DIRECTORY}" --mode=update-lockfile
                fi
            '
        lockfile='yarn.lock'
        ;;
    bun)
        # shellcheck disable=SC2016
        run_update_command docker run --rm \
            --mount "type=bind,src=${tmpdir},dst=/app,readonly=false" \
            --mount "type=bind,src=${HOME}/.npmrc,dst=/root/.npmrc,readonly=true" \
            --env CYPRESS_INSTALL_BINARY='0' \
            --env PUPPETEER_SKIP_CHROMIUM_DOWNLOAD='true' \
            --env PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD='1' \
            --env NODE_OPTIONS='--dns-result-order=ipv4first' \
            --env PROJECT_DIRECTORY="/app/${project_path}" \
            --entrypoint '/bin/sh' \
            --user 'root' \
            oven/bun:latest \
            -c '
                set -euf
                cd "${PROJECT_DIRECTORY}"
                bun install --lockfile-only --ignore-scripts --no-progress
            '
        bun_lock_directory="${tmp_project_directory}"
        while [ ! -f "${bun_lock_directory}/bun.lock" ] && [ "${bun_lock_directory}" != "${tmpdir}" ]; do
            bun_lock_directory="$(dirname "${bun_lock_directory}")"
        done
        if [ -f "${bun_lock_directory}/bun.lock" ]; then
            lockfile='bun.lock'
        else
            lockfile='bun.lockb'
        fi
        ;;
    *)
        printf 'Unsupported NodeJS package manager %s\n' "${package_manager}" >&2
        rm -rf "${tmpdir}"
        exit 1
        ;;
    esac

    lockfile_directory="${tmp_project_directory}"
    while [ ! -f "${lockfile_directory}/${lockfile}" ] && [ "${lockfile_directory}" != "${tmpdir}" ]; do
        lockfile_directory="$(dirname "${lockfile_directory}")"
    done
    if [ ! -f "${lockfile_directory}/${lockfile}" ]; then
        printf 'Unable to find generated %s for %s\n' "${lockfile}" "${package_file}" >&2
        return 1
    fi
    if [ "${lockfile_directory}" = "${tmpdir}" ]; then
        lockfile_destination="${repository_directory}/${lockfile}"
    else
        lockfile_destination="${repository_directory}/${lockfile_directory#"${tmpdir}/"}/${lockfile}"
    fi
    cat "${tmp_project_directory}/package.json" >"${package_directory}/package.json"
    cat "${lockfile_directory}/${lockfile}" >"${lockfile_destination}"
    if [ "${package_manager}" = 'bun' ] && [ "${lockfile}" = 'bun.lock' ] && [ -e "${package_directory}/bun.lockb" ]; then
        rm "${package_directory}/bun.lockb"
    fi
)
