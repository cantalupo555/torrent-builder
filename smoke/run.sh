#!/usr/bin/env bash
# Copy the smoke fixtures into the target directory and clean its temp folder.
TARGET=$1
cp -r fixtures/ "$TARGET"/smoke
rm -rf $TARGET/tmp
