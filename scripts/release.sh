#!/bin/sh
# Builds dist/: the web page, an unsigned IPA and the matching source (GPL).
# Builds from a clean export of HEAD in a temporary folder, so no local paths or signing data end up in the app.
set -eu
cd "$(dirname "$0")/.."
root=$PWD
tmp=$(mktemp -d /tmp/yazciz.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/src" "$tmp/Payload"
git archive HEAD | tar -x -C "$tmp/src"
xcodebuild -quiet -project "$tmp/src/SparkSync.xcodeproj" -target SparkSync -sdk iphoneos -configuration Release \
  SYMROOT="$tmp/build" OBJROOT="$tmp/obj" CODE_SIGNING_ALLOWED=NO \
  DEPLOYMENT_POSTPROCESSING=YES STRIP_INSTALLED_PRODUCT=YES build
cp -R "$tmp/build/Release-iphoneos/SparkSync.app" "$tmp/Payload/"
rm -rf dist && mkdir dist
(cd "$tmp" && zip -qry "$root/dist/Yazciz.ipa" Payload)
git archive --prefix=yazciz/ -o dist/source.zip HEAD
cp site/index.html dist/
