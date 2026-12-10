#!/usr/bin/env python3
"""Print the application policy of a packaged blueprint.

The request validator takes the hash of the state validator, so the policy a
registry's configuration token and request outputs carry is the validator with
that hash applied, not the hash the blueprint states for the unapplied
validator. The computation is the compatibility record's own.

    applied_application_hash.py BLUEPRINT
"""

import runpy
import sys
from pathlib import Path

record = runpy.run_path(str(Path(__file__).with_name("compatibility_record.py")))
print(record["read_packaged_policy"](sys.argv[1]))
