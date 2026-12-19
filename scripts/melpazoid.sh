#!/usr/bin/env bash
# melpazoid <https://github.com/riscy/melpazoid>: the checks MELPA's reviewers
# run on a recipe (its build, package-lint, byte-compile, checkdoc, and its
# own), in a container with the newest Emacs, as `make melpazoid` and CI run
# them. A warning fails the run as an error does (WARN_IS_ERROR=false: said
# only).
#
#   scripts/melpazoid.sh
#
# Needs Docker, python3 and git. MELPAZOID (default .deps/melpazoid) is
# melpazoid's clone, cloned if it isn't there; RECIPE the recipe, as it will
# be written for MELPA; EXIST_OK=true once Agent UI is on MELPA.

set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
MELPAZOID=${MELPAZOID:-${DEPS_DIR:-$ROOT/.deps}/melpazoid}
RECIPE=${RECIPE:-'(agent-ui :fetcher github :repo "smyrgeorge/agent-ui" :files (:defaults "bin" "skills" "assets"))'}

case "${1:-}" in
  -h|--help) sed -n '2,/^$/{s/^# \{0,1\}//;p;}' "$0"; exit 0 ;;
esac
command -v docker >/dev/null || { echo "melpazoid.sh: needs Docker" >&2; exit 2; }
command -v python3 >/dev/null || { echo "melpazoid.sh: needs python3" >&2; exit 2; }
[ -d "$MELPAZOID" ] || git clone --depth 1 https://github.com/riscy/melpazoid "$MELPAZOID"

# melpazoid run from a copy of its own, whose image gets Emacs's source from
# another mirror when mirrors.kernel.org fails: from GitHub's runners it
# often doesn't answer (curl giving up after 135 s) or breaks off, and tar
# then fails the image's build. Each mirror tried thrice, 20 s at most to
# connect. melpazoid's download changed: its own, said.
tmp=$(mktemp -d "${TMPDIR:-/tmp}/agent-ui-melpazoid.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/melpazoid"
cp -R "$MELPAZOID/Makefile" "$MELPAZOID/docker" "$MELPAZOID/melpazoid" "$tmp/melpazoid/"
python3 - "$tmp/melpazoid/docker/Dockerfile" <<'EOF'
import sys
path = sys.argv[1]
old = 'curl -fsSL https://mirrors.kernel.org/gnu/emacs/emacs-${EMACS_VERSION}.tar.gz | tar -xz -C /tmp'
new = ('for mirror in https://mirrors.kernel.org/gnu https://ftpmirror.gnu.org https://ftp.gnu.org/gnu; do'
       ' curl -fsSL --connect-timeout 20 --retry 2 --retry-all-errors -o /tmp/emacs.tar.gz'
       ' "$mirror/emacs/emacs-${EMACS_VERSION}.tar.gz" && break; done'
       ' && tar -xzf /tmp/emacs.tar.gz -C /tmp')
with open(path, encoding='utf-8') as f:
    text = f.read()
if old in text:
    with open(path, 'w', encoding='utf-8') as f:
        f.write(text.replace(old, new, 1))
else:
    print("melpazoid.sh: melpazoid's Dockerfile gets Emacs's source another way: its own kept", file=sys.stderr)
EOF

# PYTHONHASHSEED: melpazoid writes Package-Requires into its image's setup
# (_requirements.el) from a set, in another order each run otherwise, and
# Docker would install MELPA's packages again each time. Its Docker through
# scripts/melpazoid-docker.sh: a failing build of its image shows Docker's
# output and is tried again (a DOCKER given, podman, is the one it runs).
docker=${DOCKER:-docker}
LOCAL_REPO="$ROOT" RECIPE="$RECIPE" EXIST_OK=${EXIST_OK:-false} WARN_IS_ERROR=${WARN_IS_ERROR:-true} \
  MELPAZOID_DOCKER="$docker" DOCKER="$ROOT/scripts/melpazoid-docker.sh" \
  PYTHONHASHSEED=0 make -C "$tmp/melpazoid"
