# Arch User Repository packages

- `visideck/` builds a release from its git tag. Dagda and office-formats come from the commits that tag pins.
- `visideck-git/` builds the latest `main`.

The two conflict, so only one can be installed.

For each release, update `visideck/PKGBUILD`:

1. Set `pkgver` to the new version and `pkgrel` to 1.
2. Copy `_dagda_commit` and `_office_formats_commit` from `scripts/dagda.sh` and `scripts/office-formats.sh` at the tag.
3. Copy `_odin_version` and the Odin sha256 from Dagda's `dagda.lock` at that commit.

Regenerate `.SRCINFO` with `makepkg --printsrcinfo > .SRCINFO` in each changed folder. Build the package in a clean Arch environment, so only the declared dependencies are installed.

`fontconfig` is a real dependency even though namcap calls it unneeded: VisiDeck loads `libfontconfig.so.1` at run time. The desktop and MIME databases are updated by pacman's own hooks, so they are not dependencies.
