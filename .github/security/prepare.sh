#!/bin/bash
# Set up the feeds and the configuration. usage: prepare.sh <source tree> <ipq807x|x86> <feed pins file>
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
cd "${1:?}"; config=${2:?}; . "${3:?}"
export GIT_COMMITTER_NAME=ci GIT_COMMITTER_EMAIL=ci@localhost
feed() { # name url sha: a pinned checkout plus our patches
	git init -q "ci-feeds/$1"
	git -C "ci-feeds/$1" fetch -q --depth 1 "$2" "$3"
	git -C "ci-feeds/$1" checkout -q FETCH_HEAD
	for p in "$here/patches/$1"-*.patch; do [ ! -f "$p" ] || git -C "ci-feeds/$1" am -q "$p"; done
	echo "src-link $1 $PWD/ci-feeds/$1"
}
rm -rf ci-feeds
{
	feed packages https://github.com/openwrt/packages.git "$PACKAGES"
	feed luci https://github.com/openwrt/luci.git "$LUCI"
	feed routing https://github.com/openwrt/routing.git "$ROUTING"
	feed nss_packages https://github.com/JuliusBairaktaris/nss-packages.git "$NSS"
} >feeds.conf
./scripts/feeds update -a >/dev/null
./scripts/feeds install -a >/dev/null 2>&1
cat "$here/common.config" "$here/$config.config" >.config
[ "$config" != ipq807x ] || cat seeds/qualcommax-nss-wifi.seed >>.config
make defconfig >/dev/null
# defconfig silently drops what it cannot satisfy.
grep -E '^CONFIG_[A-Za-z0-9_-]+=y' "$here/common.config" "$here/$config.config" -h | while read -r l; do
	grep -qxF -- "$l" .config || { echo "::error::$l was dropped from the configuration"; exit 1; }
done
