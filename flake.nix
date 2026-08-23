{
  description = "clay-cr - Crystal bindings to Clay, a 2D UI layout library in C";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  # No flake-parts, and that is a decision rather than an omission. burl
  # is the reference this was written from and it needs flake-parts
  # because it is five components in one repo; clay-cr is one flat shard
  # with one C archive, so a `perSystem` module system would be
  # scaffolding around a single devShell. Reach for it if this repo ever
  # grows a second buildable thing.
  outputs = { self, nixpkgs }:
    let
      # x86_64-darwin is deliberately absent for the same reason burl's
      # flake omits it: nixpkgs-unstable dropped Intel Macs, and listing
      # an unsupported system fails at *eval*, taking `nix flake check`
      # down with it rather than just that one build.
      systems = [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" ];
      forAllSystems = f:
        nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});

      # Only the four things that are inputs to compiling and testing.
      #
      # Written as a filter on `./.` rather than as a list of paths
      # (`./src`, `./spec`, ...) on purpose: a path literal for a
      # directory that does not exist is an *eval* error, and this repo
      # is assembled by several hands, so `spec/` may legitimately not be
      # there yet. A filter just sees fewer files.
      #
      # What this keeps out is the point: `clay-cr.burl` is 745 KB of
      # committed SQLite that no compile reads, and it changes every time
      # a note is edited. Inside the hashed source it would rebuild the
      # whole check for a note nobody compiled.
      srcFilter = path: type:
        let
          rel = nixpkgs.lib.removePrefix (toString ./. + "/") (toString path);
          top = builtins.head (nixpkgs.lib.splitString "/" rel);
        in
        builtins.elem top [ "src" "spec" "ext" "shard.yml" ];
      src = builtins.path {
        name = "clay-cr-src";
        path = ./.;
        filter = srcFilter;
      };
    in
    {
      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          # `gnumake` is the one here that is easy to leave out and
          # painful to debug: it is *not* on a bare NixOS PATH, so
          # `cd ext && make` -- which is both the documented developer
          # step and this shard's `postinstall` when someone else depends
          # on it -- dies with `make: command not found` and looks like a
          # broken Makefile.
          #
          # `gcc` is nominally redundant, since mkShell always puts
          # stdenv's cc-wrapper on PATH and that is what Crystal shells
          # out to when it links. It is named anyway so that the C half
          # of this shard has a declared compiler rather than an implied
          # one. Note it is `pkgs.gcc`, the *wrapper* -- `gcc-unwrapped`
          # would shadow it with a compiler that cannot find libc.
          packages = with pkgs; [ crystal shards gcc gnumake ];

          # Clay needs no LIBRARY_PATH and no C_INCLUDE_PATH, unlike
          # every C dependency in burl's shells. It has zero dependencies
          # beyond libc, its header sits in this repo, and the Crystal
          # binding names `ext/libclay.a` by absolute path rather than
          # resolving it through `-l`. So there is nothing for the
          # linker or the preprocessor to search for, and adding search
          # paths here would only be cargo.

          # The archive is a build product, so a fresh clone has no
          # `ext/libclay.a` and the first `crystal spec` in it fails at
          # link time. `shards install` will not fix that either: shards
          # runs `postinstall` for *dependencies*, never for the root
          # project, so this shard's own postinstall does nothing when
          # this shard is the thing you are working on. Building it on
          # shell entry closes that gap; `make` no-ops once the object is
          # newer than the source, so it costs nothing on re-entry.
          # Guarded on the Makefile being *here*, because a shellHook's
          # cwd is wherever `nix develop` was invoked from, not the flake
          # root -- `nix develop ~/repos/clay-cr` run from elsewhere has
          # no `ext/` under it. Without the guard that case prints a
          # build warning about a repo the user is not standing in.
          shellHook = ''
            if [ -f ext/Makefile ]; then
              make -C ext >/dev/null || \
                echo "clay-cr: ext/libclay.a did not build -- run 'make -C ext' to see why" >&2
            fi
          '';
        };
      });

      checks = forAllSystems (pkgs: {
        # `nix flake check` builds the archive and runs the suite. This is
        # the whole CI story for a shard with no dependencies: shard.yml
        # declares none, so there is no `shards install` to vendor around
        # -- which is the entire reason burl's equivalent checks are as
        # long as they are.
        spec = pkgs.stdenv.mkDerivation {
          name = "clay-cr-spec";
          inherit src;
          nativeBuildInputs = [ pkgs.crystal pkgs.shards pkgs.gnumake ];
          # Crystal writes its codegen cache to `$HOME/.cache/crystal`
          # and there is no HOME in the sandbox; without these two it
          # fails with a permission error on `/homeless-shelter` that
          # says nothing about caches.
          buildPhase = ''
            runHook preBuild
            export HOME="$TMPDIR"
            export CRYSTAL_CACHE_DIR="$TMPDIR/crystal-cache"
            make -C ext

            # `crystal spec` on a tree with no `spec/` prints nothing and
            # exits 0. Verified, not assumed -- this check passed green
            # against a source tree containing zero spec files before this
            # guard existed, which is the worst possible way for a CI
            # entry to behave.
            #
            # It fires for two distinct reasons and the message has to
            # cover both. The obvious one is that nobody has written a
            # spec yet. The subtle one is that **nix only sees
            # git-tracked files**: a `spec/` full of work sitting
            # untracked in the working tree is invisible to the flake
            # source, so this check tests an empty repo while `crystal
            # spec` in the devShell passes. `git add` is the fix, and no
            # commit is needed -- a dirty tree is fine, an untracked file
            # is not.
            if [ -z "$(find spec -name '*_spec.cr' -print -quit 2>/dev/null)" ]; then
              echo "clay-cr: no spec/*_spec.cr in the flake source." >&2
              echo "  Either no specs exist yet, or they exist and are not git-tracked" >&2
              echo "  (nix reads the git index, not the working tree). Try: git add spec" >&2
              exit 1
            fi
            crystal spec --no-color
            runHook postBuild
          '';
          installPhase = ''
            runHook preInstall
            touch $out
            runHook postInstall
          '';
        };
      });

      formatter = forAllSystems (pkgs: pkgs.nixpkgs-fmt);
    };
}
