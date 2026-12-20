#!/bin/bash
# Entrypoint wrapper for slskdN.
#
# slskdN has no native *_FILE support, so emulate the FILE__ convention used by the
# other services in this stack: FILE__FOO=/run/secrets/x  ->  FOO=<contents of x>
#
# Then hand over to the image's own start script, exactly like the image ENTRYPOINT
# (/usr/local/bin/slskdn-container-start /usr/bin/tini --).
set -euo pipefail

while IFS= read -r name; do
  target="${name#FILE__}"
  path="${!name}"
  if [[ -z "$target" ]]; then
    echo "entrypoint: ignoring malformed variable '$name'" >&2
    continue
  fi
  if [[ ! -r "$path" ]]; then
    echo "entrypoint: $name points to '$path', which is not a readable file" >&2
    exit 1
  fi
  value="$(< "$path")" # command substitution strips trailing newlines
  if [[ -z "$value" ]]; then
    echo "entrypoint: secret file '$path' for $target is empty" >&2
    exit 1
  fi
  export "$target=$value"
  unset "$name"
done < <(compgen -e | grep '^FILE__' || true)

exec /usr/local/bin/slskdn-container-start /usr/bin/tini -- "$@"
