#!/bin/zsh
set -euo pipefail

build_dir="$(mktemp -d /private/tmp/codex-runway-checks.XXXXXX)"
trap 'rm -rf "$build_dir"' EXIT

swiftc -swift-version 6 -parse-as-library Sources/CodexRunway/ProfileModels.swift Sources/CodexRunway/Models.swift Sources/CodexRunway/CapacityDemand.swift Sources/CodexRunway/CapacityForecast.swift Sources/CodexRunway/ForecastJournal.swift Sources/CodexRunway/AnalyticsModels.swift Sources/CodexRunway/AnalyticsArchiveStore.swift Sources/CodexRunway/AnalyticsClient.swift Sources/CodexRunway/CodexAppServerClient.swift Sources/CodexRunway/SavedLoginStore.swift Sources/CodexRunway/CodexAuthFile.swift Sources/CodexRunway/CodexLoginSwitcher.swift Sources/CodexRunway/CodexDesktopLifecycle.swift Sources/CodexRunway/LoginRecoveryStore.swift Sources/CodexRunway/CodexAccountOnboarding.swift Sources/CodexRunway/RunwayDisplayPreferences.swift Sources/CodexRunway/WeeklyReserve.swift Sources/CodexRunway/RunwayStore.swift scripts/StatusChecks/main.swift -o "$build_dir/status-checks"
"$build_dir/status-checks"
swiftc -swift-version 6 -parse-as-library Sources/CodexRunway/ProfileModels.swift Sources/CodexRunway/AnalyticsModels.swift Sources/CodexRunway/AnalyticsArchiveStore.swift Sources/CodexRunway/AnalyticsClient.swift scripts/AnalyticsChecks/main.swift -o "$build_dir/analytics-checks"
"$build_dir/analytics-checks"
swiftc -swift-version 6 -parse-as-library Sources/CodexRunway/ProfileModels.swift Sources/CodexRunway/Models.swift Sources/CodexRunway/CapacityDemand.swift Sources/CodexRunway/CapacityForecast.swift Sources/CodexRunway/ForecastJournal.swift Sources/CodexRunway/AnalyticsModels.swift Sources/CodexRunway/CapacityDisplayLayout.swift scripts/CapacityChecks/main.swift -o "$build_dir/capacity-checks"
"$build_dir/capacity-checks"
swiftc -swift-version 6 -parse-as-library Sources/CodexRunway/CapacityHoverSelection.swift scripts/HoverChecks/main.swift -o "$build_dir/hover-checks"
"$build_dir/hover-checks"
swiftc -swift-version 6 -parse-as-library Sources/CodexRunway/ProfileModels.swift scripts/ProfileChecks/main.swift -o "$build_dir/profile-checks"
"$build_dir/profile-checks"
swiftc -swift-version 6 -parse-as-library Sources/CodexRunway/RunwayScroller.swift scripts/ScrollerChecks/main.swift -o "$build_dir/scroller-checks"
"$build_dir/scroller-checks"
swiftc -swift-version 6 -parse-as-library Sources/CodexRunway/RunwayBackupStore.swift scripts/BackupChecks/main.swift -o "$build_dir/backup-checks"
"$build_dir/backup-checks"

swiftc -swift-version 6 -parse-as-library Sources/CodexRunway/ProfileModels.swift Sources/CodexRunway/Models.swift Sources/CodexRunway/CapacityDemand.swift Sources/CodexRunway/CapacityForecast.swift Sources/CodexRunway/ForecastJournal.swift Sources/CodexRunway/AnalyticsModels.swift Sources/CodexRunway/AnalyticsArchiveStore.swift Sources/CodexRunway/AnalyticsClient.swift Sources/CodexRunway/CodexAppServerClient.swift Sources/CodexRunway/SavedLoginStore.swift Sources/CodexRunway/CodexAuthFile.swift Sources/CodexRunway/CodexLoginSwitcher.swift Sources/CodexRunway/CodexDesktopLifecycle.swift Sources/CodexRunway/LoginRecoveryStore.swift Sources/CodexRunway/CodexAccountOnboarding.swift Sources/CodexRunway/RunwayDisplayPreferences.swift Sources/CodexRunway/WeeklyReserve.swift Sources/CodexRunway/RunwayStore.swift scripts/LoginChecks/main.swift -o "$build_dir/login-checks"
"$build_dir/login-checks"

swiftc -swift-version 6 -parse-as-library Sources/CodexRunway/ProfileModels.swift Sources/CodexRunway/Models.swift Sources/CodexRunway/CapacityDemand.swift Sources/CodexRunway/CapacityForecast.swift Sources/CodexRunway/ForecastJournal.swift Sources/CodexRunway/AnalyticsModels.swift Sources/CodexRunway/AnalyticsArchiveStore.swift Sources/CodexRunway/AnalyticsClient.swift Sources/CodexRunway/CodexAppServerClient.swift Sources/CodexRunway/SavedLoginStore.swift Sources/CodexRunway/CodexAuthFile.swift Sources/CodexRunway/CodexLoginSwitcher.swift Sources/CodexRunway/CodexDesktopLifecycle.swift Sources/CodexRunway/LoginRecoveryStore.swift Sources/CodexRunway/CodexAccountOnboarding.swift Sources/CodexRunway/RunwayDisplayPreferences.swift Sources/CodexRunway/WeeklyReserve.swift Sources/CodexRunway/RunwayStore.swift scripts/SelectionChecks/main.swift -o "$build_dir/selection-checks"
"$build_dir/selection-checks"

swiftc -swift-version 6 -parse-as-library Sources/CodexRunway/ProfileModels.swift Sources/CodexRunway/Models.swift Sources/CodexRunway/CapacityDemand.swift Sources/CodexRunway/CapacityForecast.swift Sources/CodexRunway/ForecastJournal.swift Sources/CodexRunway/AnalyticsModels.swift Sources/CodexRunway/AnalyticsArchiveStore.swift Sources/CodexRunway/AnalyticsClient.swift Sources/CodexRunway/CodexAppServerClient.swift Sources/CodexRunway/SavedLoginStore.swift Sources/CodexRunway/CodexAuthFile.swift Sources/CodexRunway/CodexLoginSwitcher.swift Sources/CodexRunway/CodexDesktopLifecycle.swift Sources/CodexRunway/LoginRecoveryStore.swift Sources/CodexRunway/CodexAccountOnboarding.swift Sources/CodexRunway/RunwayDisplayPreferences.swift Sources/CodexRunway/WeeklyReserve.swift Sources/CodexRunway/RunwayStore.swift scripts/ReserveChecks/main.swift -o "$build_dir/reserve-checks"
"$build_dir/reserve-checks"
