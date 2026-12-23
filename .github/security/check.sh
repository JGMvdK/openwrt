#!/bin/bash
# Decide whether a security build is due. Writes need, upstream, kernel and reason to $GITHUB_OUTPUT.
set -euo pipefail
cd "${1:?source tree}"
out=${GITHUB_OUTPUT:-/dev/stdout}
series=$(sed -n 's/^KERNEL_PATCHVER:=//p' target/linux/qualcommax/Makefile)

git remote get-url upstream >/dev/null 2>&1 ||
	git remote add upstream https://github.com/openwrt/openwrt.git
git fetch -q --no-tags upstream main
upstream=$(git rev-parse upstream/main)
latest=$(curl -sSf --retry 3 "https://cdn.kernel.org/pub/linux/kernel/v${series%%.*}.x/sha256sums.asc" |
	grep -oE "linux-${series//./\\.}\.[0-9]+\.tar\.xz" | sed 's/^linux-//; s/\.tar\.xz$//' | sort -V | tail -1)
[ -n "$latest" ] || { echo "no $series release found on kernel.org" >&2; exit 1; }

# The body of the last release records what it was built from.
last=$(gh release list -R "$GITHUB_REPOSITORY" --exclude-drafts --limit 30 --json tagName,publishedAt \
	-q '[.[]|select(.tagName|startswith("security-"))][0]|select(.)|.tagName+" "+.publishedAt')
need=false reason="nothing security relevant changed"
if [ "${GITHUB_EVENT_NAME:-}" = workflow_dispatch ] || [ -z "$last" ]; then
	need=true reason="manual run or first release"
else
	read -r tag date <<<"$last"
	body=$(gh release view "$tag" -R "$GITHUB_REPOSITORY" --json body -q .body)
	old_up=$(sed -n 's/^upstream: //p' <<<"$body") old_kernel=$(sed -n 's/^kernel: //p' <<<"$body")
	urgent=$(for r in openwrt uhttpd odhcpd luci packages; do
		gh api "repos/openwrt/$r/security-advisories?per_page=50" \
			-q ".[]|select(.published_at>\"$date\" and (.severity==\"high\" or .severity==\"critical\"))|.ghsa_id"
	done)
	age=$((($(date +%s) - $(date -d "$date" +%s)) / 86400))
	if [ -n "$urgent" ]; then
		need=true reason="new high or critical advisories: $(tr '\n' ' ' <<<"$urgent")"
	elif [ "$age" -ge 7 ]; then
		# kernel.org mirrors can lag: an older listing is not a new kernel.
		newest=$(printf '%s\n' "$latest" "$old_kernel" | sort -V | tail -1)
		fixes=$(git log --oneline -i -E --grep='CVE-|security|vulnerab' "$old_up..$upstream" -- package | wc -l)
		if [ "$newest" != "$old_kernel" ] || [ "$fixes" -gt 0 ]; then
			need=true reason="kernel $old_kernel -> $latest, $fixes security related package commits"
		fi
	fi
fi
printf '%s\n' "need=$need" "upstream=$upstream" "kernel=$latest" "reason=$reason" | tee -a "$out"
