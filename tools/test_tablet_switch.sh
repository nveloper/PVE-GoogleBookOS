#!/bin/sh
# Host test of the decisions in tabletsw/tablet-switch.c.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT HUP INT TERM
${CC:-cc} -Wall -Wextra -Werror -g -fsanitize=address,undefined -o "$T/test" "$ROOT/tools/test_tablet_switch.c"
"$T/test"
