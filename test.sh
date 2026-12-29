#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p .build
cat Sources/main.swift Tests/Fixtures.swift > .build/TestRunner.swift
sh scripts/compile.sh -D ARCHIVE_TEST .build/TestRunner.swift -o .build/test-runner
.build/test-runner
