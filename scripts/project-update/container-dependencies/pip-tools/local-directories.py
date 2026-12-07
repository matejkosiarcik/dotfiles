"""Find directly referenced local Python package directories."""

import json
import os
import sys
from urllib.parse import unquote, urlsplit


def local_path(value):
    url = urlsplit(value)
    if url.scheme and url.scheme != "file":
        return None
    if url.netloc not in ("", "localhost"):
        raise ValueError("Unsupported local dependency URL: " + value)
    return os.path.realpath(unquote(url.path))


def requirements_paths(filename, included_files=None):
    from pip._internal.network.session import PipSession  # pylint: disable=import-outside-toplevel
    from pip._internal.req import req_file  # pylint: disable=import-outside-toplevel
    from pip._internal.req.constructors import install_req_from_parsed_requirement  # pylint: disable=import-outside-toplevel

    original_get_file_content = req_file.get_file_content

    def track_file(*args, **kwargs):
        location, content = original_get_file_content(*args, **kwargs)
        url = urlsplit(location)
        if included_files is not None and url.scheme in ("", "file"):
            path = local_path(location)
            if path:
                included_files.append(path)
        return location, content

    req_file.get_file_content = track_file
    try:
        with PipSession() as session:
            for parsed in req_file.parse_requirements(filename, session=session):
                requirement = install_req_from_parsed_requirement(parsed)
                if requirement.link and requirement.link.is_file:
                    yield os.path.realpath(requirement.link.file_path)
    finally:
        req_file.get_file_content = original_get_file_content


def pipfile_paths(filename):
    try:
        import tomllib  # pylint: disable=import-outside-toplevel
    except ImportError:
        from pip._vendor import tomli as tomllib  # pylint: disable=import-outside-toplevel

    with open(filename, "rb") as pipfile:
        config = tomllib.load(pipfile)
    for section in ("packages", "dev-packages"):
        for dependency in config.get(section, {}).values():
            if isinstance(dependency, dict):
                value = dependency.get("path") or dependency.get("file")
                if isinstance(value, str):
                    path = local_path(value)
                    if path:
                        yield path


def main():
    root = os.path.realpath("/workdir")
    kind, filename = sys.argv[1:]
    included_files = []
    paths = requirements_paths(filename, included_files) if kind == "requirements" else pipfile_paths(filename)
    directories = []
    for path in sorted(set(paths)):
        if os.path.commonpath((root, path)) != root:
            raise ValueError("Local Python dependency is outside the Git repository: " + path)
        if os.path.isdir(path):
            if "\n" in path or "," in path:
                raise ValueError("Local Python dependency path contains a comma or newline: " + path)
            directories.append(path)
    for path in included_files:
        if os.path.commonpath((root, path)) != root:
            raise ValueError("Included Python requirements file is outside the Git repository: " + path)
        if "\n" in path or "," in path:
            raise ValueError("Included Python requirements file contains a comma or newline: " + path)
    print(json.dumps({"directories": directories, "requirements_files": sorted(set(included_files))}))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError) as error:
        print(error, file=sys.stderr)
        sys.exit(1)
