#!/bin/bash
# Merge upstream and move the kernel to $3. When the newest upstream conflicts, merge up to the
# last commit that does not, unless a security fix would be left out: that needs a manual update.
# usage: update.sh <source tree> <upstream sha> <kernel version>
set -euo pipefail
cd "${1:?}"; upstream=${2:?} version=${3:?}
series=${version%.*} point=${version##*.}
export GIT_AUTHOR_NAME=ci GIT_AUTHOR_EMAIL=ci@localhost GIT_COMMITTER_NAME=ci GIT_COMMITTER_EMAIL=ci@localhost

merges() { git merge-tree --write-tree HEAD "$1" >/dev/null 2>&1; }
newest=$upstream
if ! merges "$newest"; then
	upstream=$(git merge-base HEAD "$newest")
	for c in $(git rev-list --first-parent "$upstream..$newest"); do
		if merges "$c"; then upstream=$c; break; fi
	done
	echo "::warning::upstream conflicts with the security branch, held back these commits:"
	git log --format='  %h %s' "$upstream..$newest"
	# merge-tree exits with 1 when there are conflicts, which is what is wanted here.
	{ git merge-tree --write-tree --name-only --no-messages HEAD "$newest" || true; } |
		sed '1d; s/^/  conflict: /'
	missed=$(git log --format='  %h %s' -i -E --grep='CVE-|security|vulnerab' "$upstream..$newest")
	if [ -n "$missed" ]; then
		echo "::error::security fixes are among them, the security branch needs a manual update"
		echo "$missed"
		exit 1
	fi
fi
git merge --no-edit "$upstream" >/dev/null

details=target/linux/generic/kernel-$series
old=$(sed -n "s/^LINUX_VERSION-$series = \.//p" "$details")
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
base=https://cdn.kernel.org/pub/linux/kernel/v${series%%.*}.x
if [ "$point" -gt "$old" ]; then
	sum=$(curl -sSf --retry 3 "$base/sha256sums.asc" | awk -v f="linux-$version.tar.xz" '$2==f{print $1}')
	[ -n "$sum" ] || { echo "::error::no checksum for $version"; exit 1; }
	printf 'LINUX_VERSION-%s = .%s\nLINUX_KERNEL_HASH-%s = %s\n' "$series" "$point" "$version" "$sum" >"$details"
	for p in $(seq $((old + 1)) "$point"); do curl -sSf --retry 3 "$base/ChangeLog-$series.$p"; done >"$work/log"
	# A stable release carries many of the backports: drop a patch whose subject it lists.
	python3 - "$work/log" "$series" <<'P' | xargs -r git rm -q
import glob, re, sys
log, series = sys.argv[1:]
subjects = {l.strip().lower() for l in open(log, errors='replace') if l.startswith('    ')}
for p in glob.glob(f'target/linux/generic/*-{series}/*.patch') + glob.glob(f'target/linux/*/patches-{series}/*.patch'):
    m = re.search(r'^Subject: (.*(?:\n[ \t].*)*)', open(p, errors='replace').read(), re.M)
    if m and re.sub(r'\s+', ' ', re.sub(r'^\[[^]]*\]\s*', '', m[1])).strip().lower() in subjects:
        print(p)
P
	git add -A target/linux
	git diff --cached --stat
	git commit -qm "kernel: bump $series to $version"
fi

# Every remaining patch has to apply before hours are spent on a build.
version=$series$(sed -n "s/^LINUX_VERSION-$series = //p" "$details")
mkdir -p dl
curl -sSf --retry 3 -o "dl/linux-$version.tar.xz" "$base/linux-$version.tar.xz"
echo "$(sed -n "s/^LINUX_KERNEL_HASH-$version = //p" "$details")  dl/linux-$version.tar.xz" | sha256sum -c --quiet
root=$PWD
apply() (
	mkdir "$work/$1"; tar -xf "$root/dl/linux-$version.tar.xz" -C "$work/$1" --strip-components=1; cd "$work/$1"
	for d in "$root"/target/linux/{generic,$1}/files{,-$series}; do [ ! -d "$d" ] || cp -a "$d/." .; done
	bad=0
	for p in "$root"/target/linux/generic/{backport,pending,hack}-$series/*.patch "$root/target/linux/$1/patches-$series"/*.patch; do
		[ -f "$p" ] || continue
		patch -s -f -p1 -i "$p" >/dev/null 2>&1 || { echo "::error::$1: ${p#"$root"/} does not apply"; bad=1; }
	done
	exit $bad
)
apply qualcommax & a=$!; apply x86 & b=$!
wait $a; wait $b
echo "all kernel patches apply to $version"
# This can differ from what was requested, so report what is really built.
printf '%s\n' "kernel=$version" "upstream=$upstream" "held=$(git rev-list --count "$upstream..$newest")" \
	>>"${GITHUB_OUTPUT:-/dev/stdout}"
