# Maintaining clay-cr

Two loops keep this shard alive: following upstream Clay, and cutting a
release. Both are `just` tasks. `just` with no arguments lists them.

Nothing here is needed to use the shard. A consumer runs `shards install`.

## What you need

`just`, `git`, `make`, a C compiler, Crystal, and `bash`. `nix develop`
provides all of them.

## How Clay is vendored, and why this way

The shard ships one file from upstream: `ext/clay.h`. `ext/clay.pin`
records which one, as the ref it was taken at, the commit that ref named
and the file's sha256.

| | What a consumer gets from `shards install` |
|---|---|
| Git submodule | An empty directory. shards copies the tree at the tag and does not initialise submodules, so `clay.h` is missing and `postinstall` cannot build. Tested with shards 0.20.0. |
| Git subtree | All of upstream in every install: 126 files and 7.1 MB at v0.14, for a 260 KB header. |
| One vendored file and a pin | The header, and nothing else. |

A submodule's promise is that the copy is provably upstream's. The pin
keeps that promise in three places:

- `spec/upstream_pin_spec.cr` fails, offline and on every `crystal spec`,
  if `ext/clay.h` is not the file the pin describes.
- `just upstream-verify` fetches upstream at the pinned commit and
  compares the header byte for byte.
- `ClayCR::CLAY_VERSION`, `ClayCR::CLAY_COMMIT` and `ClayCR::CLAY_SHA256`
  are read from the pin when a program compiles, so the constants cannot
  drift from the file.

Never edit `ext/clay.h` or `ext/clay.pin` by hand.

## Every day

```sh
just check       # archive, pin, bound functions, layout spec, suite, examples
just fmt-check
```

`just check` needs no network and is what CI runs on every push.

## Following upstream

```sh
just upstream-status         # the pin, and upstream's newest release tag
just upstream-update         # take the newest tag and run every check
just upstream-update v0.15   # or a tag you name
```

`upstream-update` is `upstream-fetch` followed by `upstream-check`:

1. **Fetch.** Copies upstream's `clay.h` at the tag over `ext/clay.h` and
   rewrites the pin. It prints how much of the header changed and every
   exported declaration that was added, removed or changed. Lines marked
   `[bound]` are functions `src/clay-cr/lib_clay.cr` declares.
2. **Rebuild** `ext/libclay.a` from clean. The v0.14 header compiles with
   no warnings under `-Wall -Wextra`, so a new warning is news.
3. **Bound functions.** Fails if the binding declares a function the new
   header no longer exports.
4. **Layout spec.** Regenerates `spec/struct_layout_spec.cr` from the C
   compiler, against the new header.
5. **Suite and examples.** The suite now asserts the new sizes and
   offsets against the Crystal structs, so a struct that changed upstream
   fails by name.

Then, by hand:

- Read `git diff spec/struct_layout_spec.cr`. Every changed number is an
  ABI change, and the matching struct in `lib_clay.cr` has to follow it.
- Read each `[bound]` line against its `fun`. A changed argument list
  does not fail to compile. Crystal trusts the declaration.
- If upstream added a struct or a field the binding should cover, add it
  to `ext/layout_probe.c`. The probe's list of fields is written by hand.
  A struct that only grew is still caught, by its size.
- Update the Clay row in the README's compatibility table and add a
  changelog entry that names the new tag. `just release-check` fails
  until both name the pinned tag.
- Commit `ext/clay.h`, `ext/clay.pin` and `spec/struct_layout_spec.cr`
  together.

To back out: `git restore ext spec`.

### Looking ahead

`just upstream-update main` vendors upstream's main branch. It is the
quickest way to see what the next release will ask of the binding. Do it
on a throwaway branch: `just release-check` refuses a pin that is not a
release tag.

### Without anyone looking

`.github/workflows/upstream.yml` runs on the GitHub mirror every Monday.
It verifies the vendored header against upstream, and if upstream has a
newer release it runs `just upstream-update` for that tag, pushes the
result to a branch named `upstream/TAG` and opens a pull request that
says whether the checks pass. The run then fails on purpose, so it shows
up as needing a look. It never touches master and never tags.

GitHub only lets a workflow open pull requests if the repository allows
it, under Settings, Actions, General. Without that, the branch is still
pushed and the run's summary says so.

## Releasing

A release is a git tag named `v` plus the version in `shard.yml`. shards
resolves versions from tags on whichever remote the consumer names, so
the tag goes to every remote: sourcehut, which is home, and the GitHub
mirror, which is what shards.info reads.

```sh
git remote -v                  # origin (sourcehut) and github should both be listed
just release-prepare 0.2.0     # version into shard.yml, changelog heading, commit
just release-check 0.2.0       # every precondition; changes nothing
just release 0.2.0             # check again, tag v0.2.0, push master and the tag
```

Write the changelog entry under `## Unreleased` as you work.
`release-prepare` renames that heading.

`release` checks, in order:

- on master, with a clean tree
- `shard.yml` and the changelog say the version, and no `Unreleased`
  section is left
- Clay is pinned to a release tag, and the README and the changelog
  entry name it
- the tag is not already used for another commit, here or on a remote
- every remote is reachable, and none has commits this checkout lacks
- `ext/clay.h` is upstream's file (`just upstream-verify`)
- `just check` and `just fmt-check`

Then it asks once, tags, and pushes master and the tag to each remote.
If a push fails partway, fix the remote and run the same command again.
It reuses the tag and pushes only where it is missing.

A published version is never moved. If a tag is wrong, release the next
version.

### Versions

The shard has its own version, and the Clay it binds is recorded in the
pin and in `ClayCR::CLAY_VERSION`. Before 1.0, taking a new Clay release
is a minor version: Clay's releases change struct layouts, and a consumer
who draws from `LibClay` structs is affected.

### Remotes

```sh
git remote add github git@github.com:developmeh/clay-cr.git
```

`RELEASE_REMOTES="origin"` limits a release to the remotes you name.
