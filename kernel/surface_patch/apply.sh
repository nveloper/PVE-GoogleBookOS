#!/bin/sh
# Apply the Surface patches in this folder (Surface Pro 5 and its siblings: Wi-Fi, touch, Type Cover, IPU3 cameras) to the kernel
# source. Run inside the build container; kernel/build_kernel.sh calls it. Needs git (for "git apply").
#
#   sh kernel/surface_patch/apply.sh          SRC=/build/src (kernel source), P=this folder
#
# The tree is patched in place and reused by the next build, so the patches that went in are remembered in SRC/.gbos-surface/. Same set
# again: nothing to do. Changed set: the old one is taken out first. A patch that does not apply stops the build and leaves the tree as
# it was.
set -e
P=${P:-$(cd "$(dirname "$0")" && pwd)}
cd "${SRC:-/build/src}"
DONE=.gbos-surface

set -- "$P"/*.patch
[ -f "$1" ] || { echo "surface: no patches in $P" >&2; exit 1; }

list() { (cd "$1" && for f in *.patch; do [ -f "$f" ] && sha256sum "$f"; done); }
if [ -d $DONE ]; then
  if [ "$(list "$P")" = "$(list $DONE)" ]; then echo "surface: already applied"; exit 0; fi
  for f in $(ls -r $DONE/*.patch 2>/dev/null); do
    git apply -R "$f" || { echo "surface: cannot take out ${f##*/}: start from a fresh kernel source" >&2; exit 1; }
    rm "$f"
  done
  echo "surface: took out the previous set"
fi

mkdir -p $DONE
for f in "$@"; do
  # git apply changes nothing when any hunk fails
  if git apply --whitespace=nowarn "$f"; then
    cp "$f" $DONE/
    echo "surface: applied ${f##*/}"
  else
    echo "surface: ${f##*/} does not apply" >&2
    for g in $(ls -r $DONE/*.patch 2>/dev/null); do git apply -R "$g"; done
    rm -rf $DONE
    exit 1
  fi
done
