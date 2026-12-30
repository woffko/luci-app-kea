#!/bin/sh

# Run the ucode tests of the backend library.
#
#   test/run-ucode-tests.sh              tests that need only ucode with "fs"
#   test/run-ucode-tests.sh --target     also the tests in test/ucode/target,
#                                        which need OpenWrt with Kea installed
#   test/run-ucode-tests.sh --installed  test the library installed in
#                                        /usr/share/ucode instead of the
#                                        one in luci-app-kea/ucode
#
# Set UCODE to the interpreter to use (default: ucode from PATH).

set -eu

ROOT_DIR="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
UCODE="${UCODE:-ucode}"
# A test starts a second interpreter, for a stand-in of a control socket.
export UCODE
TARGET=0
INSTALLED=0

for arg in "$@"; do
	case "$arg" in
		--target) TARGET=1 ;;
		--installed) INSTALLED=1 ;;
		*) echo "Usage: $0 [--target] [--installed]" >&2; exit 2 ;;
	esac
done

command -v "$UCODE" >/dev/null 2>&1 || {
	echo "ucode interpreter not found: $UCODE" >&2
	exit 2
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# The library is installed as the "luci.kea" modules. Give the repository
# copy the same name on a search path of its own.
if [ "$INSTALLED" = 0 ]; then
	ln -s "$ROOT_DIR/luci-app-kea/ucode" "$TMP/luci"
fi

# The test of what a reader gets runs the plugin of rpcd, with stand-ins for two modules.
KEA_PLUGIN=/usr/share/rpcd/ucode/luci.kea
KEA_ACL=/usr/share/rpcd/acl.d/luci-app-kea.json

if [ "$INSTALLED" = 0 ]; then
	KEA_PLUGIN="$ROOT_DIR/luci-app-kea/root$KEA_PLUGIN"
	KEA_ACL="$ROOT_DIR/luci-app-kea/root$KEA_ACL"
fi

export KEA_PLUGIN KEA_ACL

run() {
	echo "# $1"

	file="$ROOT_DIR/$1"
	set --
	[ "$INSTALLED" = 1 ] || set -- -L "$TMP/*.uc"
	[ "${file##*/}" != reader.uc ] || set -- "$@" -L "$ROOT_DIR/test/ucode/stand-ins/*.uc"

	"$UCODE" "$@" "$file"
}

FILES="test/ucode/expr.uc test/ucode/answer.uc test/ucode/net.uc test/ucode/jsonc.uc test/ucode/config.uc test/ucode/pair.uc test/ucode/pairing.uc test/ucode/importer.uc test/ucode/runtime.uc test/ucode/openwrt.uc test/ucode/cluster.uc test/ucode/setup.uc test/ucode/reader.uc"

if [ "$TARGET" = 1 ]; then
	FILES="$FILES test/ucode/target/config.uc test/ucode/target/service.uc test/ucode/target/import.uc test/ucode/target/runtime.uc test/ucode/target/node.uc test/ucode/target/changes.uc test/ucode/target/answer.uc"
fi

FAILED=0

for file in $FILES; do
	run "$file" || FAILED=1
done

if [ "$FAILED" = 1 ]; then
	echo "ucode tests FAILED"
	exit 1
fi

echo "all ucode tests passed"
