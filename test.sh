#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
swiftc -swift-version 5 $(ls Sources/*.swift | grep -v main.swift) tests/*.swift -o build/tests
build/tests
