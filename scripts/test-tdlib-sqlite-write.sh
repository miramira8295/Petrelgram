#!/usr/bin/env bash
# Usage: scripts/test-tdlib-sqlite-write.sh /path/to/patched/tdlib
set -eu
td_src=$(cd "${1:?Pass a TDLib checkout with the Petrelgram SQLite patch applied}" && pwd)
test_src=$(cd "$(dirname "$0")" && pwd)/test-tdlib-sqlite-write.cpp
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/db"
python3 "$(dirname "$test_src")/test-tdlib-sqlite-consumers.py" "$td_src" > "$work/consumers.cpp"
cat > "$work/CMakeLists.txt" <<'CMAKE'
cmake_minimum_required(VERSION 3.16)
project(petrel_sqlite_test LANGUAGES C CXX)
add_subdirectory("${TD_SOURCE}" td EXCLUDE_FROM_ALL)
add_executable(kv_regression "${REGRESSION_SOURCE}" consumers.cpp)
target_compile_features(kv_regression PRIVATE cxx_std_17)
target_link_libraries(kv_regression PRIVATE tddb)
CMAKE
cmake -S "$work" -B "$work/build" -DCMAKE_BUILD_TYPE=Release \
  -DTD_GIT_COMMIT_HASH="$(git -C "$td_src" rev-parse HEAD)" \
  -DTD_SOURCE="$td_src" -DREGRESSION_SOURCE="$test_src"
cmake --build "$work/build" --target kv_regression --parallel "${CMAKE_BUILD_PARALLEL_LEVEL:-4}"
"$work/build/kv_regression" "$work/db"
