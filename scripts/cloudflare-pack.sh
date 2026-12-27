#!/usr/bin/env bash
# Shared by the Nix and just builds. Installations extract directly into worker/.
set -euo pipefail

worker="${1:?expected a deployment directory}"
archive="${2:?expected an output archive}"

# GNU tar: fix file order, timestamps, owners and modes. Omit gzip's name and time.
rm -f -- "$archive"
tar -C "$worker" \
  --sort=name --mtime="@$SOURCE_DATE_EPOCH" \
  --owner=0 --group=0 --numeric-owner --mode=u+rwX,go=rX \
  --pax-option=exthdr.name=%d/PaxHeaders/%f,delete=atime,delete=ctime \
  --use-compress-program="gzip -9 -n" \
  -cf "$archive" VERSION app deploy.sh engine live migrations
