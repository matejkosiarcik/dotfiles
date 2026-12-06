#!/usr/bin/env python3
"""Make pip-compile's local file URLs relative to the project directory."""

import os
import re
import sys
from pathlib import Path
from urllib.parse import quote, unquote, urlsplit


def main() -> None:
    work_root = os.path.realpath(sys.argv[1])
    lockfile = Path(sys.argv[2])

    def replace_url(match) -> str:
        url = urlsplit(match.group(0))
        if url.netloc not in ("", "localhost"):
            raise ValueError(f"Unsupported local dependency URL: {match.group(0)}")
        local_path = os.path.realpath(unquote(url.path))
        if os.path.commonpath((work_root, local_path)) != work_root:
            raise ValueError(f"Local dependency is outside the Git repository: {local_path}")
        relative_path = os.path.relpath(local_path, os.getcwd())
        result = "file:" + quote(relative_path, safe="/")
        if url.query:
            result += "?" + url.query
        if url.fragment:
            result += "#" + url.fragment
        return result

    contents = lockfile.read_text(encoding="utf-8")
    contents = re.sub(r"file://[^\s\\;]+", replace_url, contents)
    lockfile.write_text(contents, encoding="utf-8")


if __name__ == "__main__":
    try:
        main()
    except ValueError as error:
        print(error, file=sys.stderr)
        sys.exit(1)
