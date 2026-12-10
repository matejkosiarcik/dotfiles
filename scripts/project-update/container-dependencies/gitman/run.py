"""Run Gitman for one project; project-update discovers other projects itself."""

import sys

# pylint: disable-next=import-error
from gitman import commands  # pyright: ignore[reportMissingImports]
# pylint: disable-next=import-error
from gitman.cli import main  # pyright: ignore[reportMissingImports]


# Gitman otherwise discovers other project configs under the working directory.
# Their checkout directories and config files are mounted by separate transactions.
commands.find_nested_configs = lambda root, depth, skip_paths: []

if __name__ == "__main__":
    sys.exit(main())
