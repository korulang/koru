#!/bin/sh
set -eu
python3 "$(dirname "$0")/strict.py" koru_profile.snapshot.json
