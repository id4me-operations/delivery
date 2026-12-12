#!/usr/bin/env bash
set -euo pipefail

case "${1:?usage: ledger-project.sh <owner>}" in
  id4me-operations) echo prj_3deca42db1c5354d ;;
esac
