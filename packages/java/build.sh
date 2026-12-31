#!/bin/sh
set -e
cd "$(dirname "$0")"
rm -rf build
mkdir -p build/main build/test
javac --release 17 -Xlint:all -d build/main src/main/java/org/rojson/*.java
javac --release 17 -Xlint:all -d build/test src/main/java/org/rojson/*.java src/test/java/org/rojson/*.java
jar --create --file build/rojson-0.5.0.jar -C build/main .
