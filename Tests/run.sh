#!/bin/zsh
# Logic test without root or network: ./Tests/run.sh [config.json [added.json]]
set -e
cd "${0:A:h}/.."
out="${TMPDIR:-/tmp}/sitehours-logic"
swiftc -o "$out" Sources/sitehours/Config.swift Tests/main.swift
"$out" "$@"
