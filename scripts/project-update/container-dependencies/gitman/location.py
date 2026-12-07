"""Locate Gitman's checkout directory within the mounted repository."""

import os
import sys

# Gitman is installed in the updater container.
# pylint: disable-next=import-error
from gitman.models import Config  # pyright: ignore[reportMissingImports]


def main():
    location = Config(os.getcwd(), sys.argv[1]).location
    if not isinstance(location, str) or not location:
        raise ValueError("Gitman configuration must specify a checkout location")
    root = os.path.realpath("/workdir")
    path = os.path.realpath(location)
    if os.path.commonpath((root, path)) != root:
        raise ValueError("Gitman checkout location is outside the Git repository: " + path)
    if "\n" in path or "," in path:
        raise ValueError("Gitman checkout location contains a comma or newline: " + path)
    print(path)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError) as error:
        print(error, file=sys.stderr)
        sys.exit(1)
