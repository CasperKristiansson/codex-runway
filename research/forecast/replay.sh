#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d /private/tmp/runway-replay.XXXXXX)"
trap 'rm -rf "$work"' EXIT
swiftc -O -swift-version 6 Sources/CodexRunway/{ProfileModels,Models,AnalyticsModels,CapacityDemand,CapacityForecast,ForecastJournal}.swift research/forecast/replay/main.swift -o "$work/replay"
"$work/replay"
