#!/usr/bin/env bash
#
# release.sh — cut a clay-cr release: check everything, tag, push.
#
# A release of a shard is a git tag. `shards` resolves `version: ~> 0.1.0`
# from tags named `v0.1.0`, read from whichever remote the consumer names,
# so the tag has to land on every remote the shard is published from.
#
#     tools/release.sh prepare VERSION   # write VERSION into shard.yml and
#                                        # the changelog heading, and commit
#     tools/release.sh check VERSION     # every precondition, changes nothing
#     tools/release.sh release VERSION   # check, tag vVERSION, push branch and tag
#
# VERSION is bare: 0.1.0, not v0.1.0.
#
# `release` can be run again after a failed push. It reuses a tag that
# already points at HEAD and pushes only to the remotes that lack it.
#
# Environment:
#     RELEASE_BRANCH    branch releases are cut from (default: master)
#     RELEASE_REMOTES   remotes to push to (default: every configured remote)
#     RELEASE_YES=1     do not ask before tagging and pushing
#     RELEASE_OFFLINE=1 skip the comparison of ext/clay.h with upstream

set -euo pipefail

repo_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$repo_root"

die() { echo "release.sh: $*" >&2; exit 1; }
step() { echo "-- $*"; }

branch=${RELEASE_BRANCH:-master}
# Every configured remote, origin first: it is home, and if a push is
# going to be refused it should be refused there before a mirror has the tag.
read -r -a remotes <<< "${RELEASE_REMOTES:-$( { git remote | grep -x origin; git remote | grep -vx origin; } | tr '\n' ' ')}"

shard_version() { sed -n 's/^version: *//p' shard.yml; }
pin() { sed -n "s/^$1=//p" ext/clay.pin; }

need_version() {
    [[ "${1:-}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
        || die "VERSION must look like 0.1.0 (no leading v), got '${1:-}'"
}

need_clean_tree() {
    [ -z "$(git status --porcelain)" ] \
        || die "the working tree has uncommitted changes:
$(git status --short)"
}

cmd_prepare() {
    local version=$1
    need_version "$version"
    need_clean_tree

    if [ "$(shard_version)" != "$version" ]; then
        sed -i.bak "s/^version: .*/version: $version/" shard.yml && rm -f shard.yml.bak
        step "shard.yml: version $version"
    fi

    if grep -q "^## v$version\$" CHANGELOG.md; then
        :
    elif grep -q '^## Unreleased$' CHANGELOG.md; then
        sed -i.bak "s/^## Unreleased\$/## v$version/" CHANGELOG.md && rm -f CHANGELOG.md.bak
        step "CHANGELOG.md: Unreleased is now v$version"
    else
        die "CHANGELOG.md has neither '## v$version' nor '## Unreleased'.
Write the section for this release first."
    fi

    if [ -z "$(git status --porcelain)" ]; then
        step "shard.yml and CHANGELOG.md already say $version; nothing to commit"
    else
        git add shard.yml CHANGELOG.md
        git commit -q -m "Release v$version"
        step "committed: Release v$version"
    fi
    echo "Next: just release $version"
}

cmd_check() {
    local version=$1 tag="v$1" remote head
    need_version "$version"
    head=$(git rev-parse HEAD)

    step "on $branch, with a clean tree"
    [ "$(git rev-parse --abbrev-ref HEAD)" = "$branch" ] \
        || die "releases are cut from $branch, and this is $(git rev-parse --abbrev-ref HEAD)"
    need_clean_tree

    step "shard.yml and CHANGELOG.md say $version"
    [ "$(shard_version)" = "$version" ] \
        || die "shard.yml says $(shard_version). Run: just release-prepare $version"
    grep -q "^## $tag\$" CHANGELOG.md \
        || die "CHANGELOG.md has no '## $tag' section. Run: just release-prepare $version"
    ! grep -q '^## Unreleased$' CHANGELOG.md \
        || die "CHANGELOG.md still has an Unreleased section above $tag"

    step "Clay is pinned to a release tag"
    [[ "$(pin ref)" =~ ^v[0-9]+(\.[0-9]+)*$ ]] \
        || die "ext/clay.pin pins '$(pin ref)', which is not a release tag. Do not ship a branch."

    step "README.md and CHANGELOG.md name Clay $(pin ref)"
    grep -q "$(pin ref)" README.md \
        || die "README.md does not mention $(pin ref). Its compatibility table names the pinned Clay."
    awk -v tag="## $tag" '$0 == tag { on = 1; next } /^## / { on = 0 } on' CHANGELOG.md | grep -q "$(pin ref)" \
        || die "the $tag section of CHANGELOG.md does not say which Clay it binds ($(pin ref))"

    step "tag $tag is free, or already here"
    if git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
        [ "$(git rev-parse "refs/tags/$tag^{commit}")" = "$head" ] \
            || die "tag $tag exists and points at $(git rev-parse --short "refs/tags/$tag^{commit}"), not at HEAD.
A published version is not moved. Pick the next version."
    fi

    [ "${#remotes[@]}" -gt 0 ] || die "no git remotes to release to"
    for remote in "${remotes[@]}"; do
        step "remote $remote is reachable and has nothing this checkout lacks"
        git ls-remote "$remote" >/dev/null 2>&1 \
            || die "cannot reach remote $remote ($(git remote get-url "$remote" 2>/dev/null || echo 'not configured'))"
        git fetch -q "$remote" "$branch" 2>/dev/null || {
            echo "   $remote has no $branch yet; the release will create it"
            continue
        }
        git merge-base --is-ancestor FETCH_HEAD HEAD \
            || die "$remote/$branch has commits this checkout does not. Pull first."
        local remote_tag
        remote_tag=$(git ls-remote "$remote" "refs/tags/$tag^{}" "refs/tags/$tag" \
            | awk 'NR==1 || /\^\{\}$/ { c=$1 } END { print c }')
        if [ -n "$remote_tag" ] && [ "$remote_tag" != "$head" ]; then
            die "$remote already has $tag at ${remote_tag:0:7}, not at HEAD. Pick the next version."
        fi
    done

    if [ "${RELEASE_OFFLINE:-}" = 1 ]; then
        step "skipping the upstream comparison (RELEASE_OFFLINE=1)"
    else
        step "ext/clay.h is upstream's file"
        tools/upstream.sh verify
    fi

    step "just check"
    just check
    step "just fmt-check"
    just fmt-check

    echo "Ready: $tag at ${head:0:7}, Clay $(pin ref), to ${remotes[*]}."
}

cmd_release() {
    local version=$1 tag="v$1" remote head answer
    cmd_check "$version"
    head=$(git rev-parse HEAD)

    if [ "${RELEASE_YES:-}" != 1 ]; then
        printf 'Tag %s at %s and push %s and the tag to: %s? [y/N] ' \
            "$tag" "${head:0:7}" "$branch" "${remotes[*]}"
        read -r answer
        [[ "$answer" =~ ^[Yy]$ ]] || die "stopped; nothing was tagged or pushed"
    fi

    if git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
        step "tag $tag already points at HEAD"
    else
        git tag -a "$tag" -m "clay-cr $version" -m "Clay $(pin ref) ($(pin commit))"
        step "tagged $tag"
    fi

    for remote in "${remotes[@]}"; do
        step "pushing $branch and $tag to $remote"
        git push -q "$remote" "$branch" "refs/tags/$tag" || die "push to $remote failed.
$tag exists locally. Fix the remote and run the same command again:
it will push only where the tag is missing."
    done

    echo "Released $tag to ${remotes[*]}."
    echo "Consumers get it with:  version: ~> $version"
}

case "${1:-}" in
    prepare) cmd_prepare "${2:-}" ;;
    check)   cmd_check "${2:-}" ;;
    release) cmd_release "${2:-}" ;;
    -h|--help|"") sed -n '2,25p' "${BASH_SOURCE[0]}" ;;
    *) die "unknown command: $1 (try --help)" ;;
esac
