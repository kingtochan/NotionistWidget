#!/bin/sh
# Remove extended attributes that break ad-hoc codesign on iCloud/GitHub checkouts.
set -eu

if [ -n "${CODESIGNING_FOLDER_PATH:-}" ] && [ -e "${CODESIGNING_FOLDER_PATH}" ]; then
  /usr/bin/xattr -cr "${CODESIGNING_FOLDER_PATH}"
elif [ -n "${TARGET_BUILD_DIR:-}" ] && [ -n "${FULL_PRODUCT_NAME:-}" ]; then
  product="${TARGET_BUILD_DIR}/${FULL_PRODUCT_NAME}"
  if [ -e "$product" ]; then
    /usr/bin/xattr -cr "$product"
  fi
fi
