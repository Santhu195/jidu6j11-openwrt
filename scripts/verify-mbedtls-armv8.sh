#!/bin/sh
set -eu
[ "$#" -eq 4 ] || { echo "usage: verify-mbedtls-armv8.sh Makefile Config.in sha256.c sha512.c" >&2; exit 2; }
MAKEFILE="$1"
CONFIG="$2"
SHA256="$3"
SHA512="$4"
for f in "$MAKEFILE" "$CONFIG" "$SHA256" "$SHA512"; do [ -s "$f" ]; done
grep -Fqx 'PKG_VERSION:=3.6.8' "$MAKEFILE"
grep -Fqx 'PKG_RELEASE:=3' "$MAKEFILE"
grep -Fq 'CONFIG_MBEDTLS_SHA256_USE_ARMV8_A_CRYPTO_IF_PRESENT' "$MAKEFILE"
grep -Fq 'CONFIG_MBEDTLS_SHA512_USE_A64_CRYPTO_IF_PRESENT' "$MAKEFILE"
grep -Fq 'config MBEDTLS_SHA256_USE_ARMV8_A_CRYPTO_IF_PRESENT' "$CONFIG"
grep -Fq 'config MBEDTLS_SHA512_USE_A64_CRYPTO_IF_PRESENT' "$CONFIG"
grep -Fq 'depends on aarch64' "$CONFIG"
grep -Fq '#pragma GCC target ("+crypto")' "$SHA256"
grep -Fq '#pragma GCC target ("+sha3")' "$SHA512"
echo "mbedTLS 3.6.8 runtime-detected ARMv8 SHA acceleration verified."
