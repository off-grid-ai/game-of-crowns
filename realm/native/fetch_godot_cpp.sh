#!/usr/bin/env bash
# godot-cpp, the official GDExtension C++ binding, at a pinned release (10.0.0-stable: carries Godot 4.7's API,
# built with api_version=4.7). Run once before `scons` (CI too).
set -euo pipefail
cd "$(dirname "$0")"
TAG=10.0.0-stable
SHA=507ed9d840c01a3c5b2a39af8bb4000bfac30bf5
if [ ! -d godot-cpp/.git ]; then
	git clone -q --depth 1 --branch "$TAG" https://github.com/godotengine/godot-cpp godot-cpp
fi
[ "$(git -C godot-cpp rev-parse HEAD)" = "$SHA" ] || { echo "godot-cpp is not $TAG ($SHA)" >&2; exit 1; }
touch godot-cpp/.gdignore  # keep Godot's file scan out of the binding's thousands of sources
