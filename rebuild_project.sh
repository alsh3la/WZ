#!/bin/bash
# Run from ~/Documents/WZ
set -e
command -v xcodegen >/dev/null || brew install xcodegen
command -v pod >/dev/null || { echo "Install CocoaPods first: sudo gem install cocoapods"; exit 1; }
xcodegen generate --spec project.yml
pod install
open Wz.xcworkspace
