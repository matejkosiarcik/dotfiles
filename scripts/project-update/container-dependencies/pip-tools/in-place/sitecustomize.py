"""Let pip-compile write bind-mounted lockfiles without an atomic rename."""

import os
import sys

if os.path.basename(sys.argv[0]) == "pip-compile":
    # Click is installed with pip-compile in the updater container.
    # pylint: disable-next=import-error
    import click  # pyright: ignore[reportMissingImports]

    original_init = click.File.__init__

    def init_in_place(self, *args, **kwargs):
        if args and args[0] == "w+b" and kwargs.get("atomic") is True:
            kwargs["atomic"] = False
        return original_init(self, *args, **kwargs)

    click.File.__init__ = init_in_place
