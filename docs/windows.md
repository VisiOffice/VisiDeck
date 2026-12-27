# The Windows installer

Each VisiDeck release carries `visideck-<version>-windows-x64-setup.exe`,
built by [`.github/workflows/windows.yml`](../.github/workflows/windows.yml)
with Dagda's packager and the Dagda installer. Running it shows a
one-screen installer window with VisiDeck's name, icon and version, and
installs for the current user (no administrator rights) into
`%LOCALAPPDATA%\Programs\VisiDeck`, with a Start menu entry and an entry in
the Apps list. `.vdeck` and `.visideck` files then open in VisiDeck when
double-clicked; `.pptx` files list VisiDeck under **Open with** without
changing the app that opens them by default. Installing a newer release upgrades in place;
**Uninstall** in the Apps list (or `uninstall.exe` in the app folder)
removes the app, its shortcut and its file associations, and leaves your
documents alone. `visideck-<version>-windows-x64.zip` is the same app
folder, to unpack and run without installing.

Settings live in `%LOCALAPPDATA%\visideck`, recovery copies in
`%LOCALAPPDATA%\visideck\recovery`.

## What the workflow does

On every pull request, push to `main`, `v*` tag and published release:

1. **Build** (`package` job, Windows runner). Fetches the pinned Dagda
   (`scripts/dagda.sh`), the pinned office-formats
   (`scripts/office-formats.sh`) and Dagda's pinned Odin compiler
   (`.deps/dagda/scripts/setup-odin.ps1`), installs SDL3 and FreeType with
   vcpkg, and runs `scripts/native.sh windows` in Git Bash. That builds
   `build/visideck.exe` with `-subsystem:windows`, so no console window
   opens beside it, and `-resource:packaging/windows/visideck.rc`, which
   builds in the app icon. `tests/packaging/windows_exe_check.ps1` checks
   both in the finished executable.
2. **Package.** Builds Dagda's installer window (`tools/installer-ui`) and
   runs

   ```powershell
   python .deps/dagda/scripts/dagda-package.py windows --installer dagda --require-installer `
     --setup-ui build/dagda-setup-ui.exe --manifest packaging/package.json `
     --binary build/visideck.exe --dll-dir C:\vcpkg\installed\x64-windows\bin `
     --out dist/windows --version <version>
   ```

   The packager copies every DLL the app needs (SDL3, FreeType and their
   dependencies, the Visual C++ runtime) beside it, proves nothing else is
   needed, writes `THIRD-PARTY.txt`, and builds the zip and `setup.exe`.
   The version is the tag without its `v` for a release, otherwise
   `version` from `packaging/package.json`. A second copy is packaged one
   patch version higher, for the upgrade test only; it is never released.
3. **Install** (`install` job, a fresh Windows runner that built nothing).
   `tests/packaging/windows_install.ps1` installs `setup.exe` silently
   with a PATH of Windows' own folders, checks the files, the Apps list
   entry, the Start menu entry and the three file associations, then starts
   `visideck.exe` through each association's registered open command on a
   document in a folder with spaces and accented letters, rendering one
   frame headless (`--snap`, `--tree`) to check the document opened. It
   then reinstalls, upgrades in place, and uninstalls, checking that
   nothing is left behind.
4. **Release** (`release` job, `v*` tags and published releases only).
   Attaches `setup.exe`, the zip and their `.sha256` files to the GitHub
   release, replacing files of the same name. A tag pushed before its
   release exists only builds; publishing the release runs the workflow
   again and attaches them.

Every run also uploads them as the `visideck-windows` artifact, so a pull
request's installer can be downloaded from its run and tried by hand.

## The manifest: `packaging/package.json`

The fields are Dagda's (see `.deps/dagda/docs/packaging.md`). Three are
permanent:

- `windows.app_id` (`{FF660704-BE03-40C9-B33A-713DDDC0E136}`) is how
  Windows recognises an installed VisiDeck as the same app, so a newer
  `setup.exe` upgrades it instead of installing a second copy. **Never
  change it.**
- `id` (`com.visioffice.VisiDeck`) names the file-type registrations
  (`com.visioffice.VisiDeck.vdeck`, ...).
- the document types' `uti`s.

`version` should match the latest release; CI overrides it from the tag.
`opens_files` is `true` because `visideck <document>` opens the document.

## Icons

`packaging/linux/visideck.svg` is the logo: three slides stacked at an
angle. At 16 px that blurs, so `packaging/icons/visideck-16.svg` is a
simpler front-on drawing for that size only. `scripts/app-icon.sh` renders
them to `packaging/icons/visideck-<size>.png` (the manifest's icons, used by
the installer window, the Start menu entry and the file types) and writes
`packaging/windows/visideck.ico` (built into `visideck.exe`). The outputs
are committed; run the script after changing either SVG.

## Signing

Packages are unsigned unless a release run finds signing secrets, so
Windows warns about an unknown publisher when it is downloaded and the installer
window says "Unverified publisher". To sign releases, add one of these as
repository secrets; pull request runs never use them, and the packager
never prints them:

- `DAGDA_WINDOWS_SIGN_COMMAND`: a JSON array running your signing tool,
  with `"{file}"` where the file goes, for a cloud signing service or
  hardware token. The packager runs it on `visideck.exe`, every unsigned
  DLL, `uninstall.exe` and `setup.exe`.
- `DAGDA_WINDOWS_SIGN_SHA1`: the thumbprint of a code signing certificate
  already in the runner's certificate store (a self-hosted runner), with
  `DAGDA_TIMESTAMP_URL`, your certificate authority's RFC 3161 server.

## Building on a Windows machine

With Git for Windows, Python 3, the MSVC build tools and vcpkg's
`sdl3:x64-windows` and `freetype:x64-windows`, from Git Bash in the
checkout:

```sh
bash scripts/dagda.sh
bash scripts/office-formats.sh
powershell -ExecutionPolicy Bypass -File .deps/dagda/scripts/setup-odin.ps1
LIB='C:\vcpkg\installed\x64-windows\lib' MSYS_NO_PATHCONV=1 \
  ODIN="$PWD/.deps/dagda/.tools/odin-dev-2026-12a/odin.exe" DAGDA_DIR=.deps/dagda \
  bash scripts/native.sh windows
```

then build the installer window and package as the workflow does.

## Platform code

The editor and `vdeck` share code with Linux except for a few files with a
`#+build` line: `atomic_write/inspect_*.odin` (checking a save destination),
`native/recovery_*.odin` (where recovery copies live, locking an orphaned
copy, and whether its process is still running) and `native/vdeck_*.odin`
(the time limit and standard input and output). `scripts/test.sh`
type-checks the Windows build on Linux, so a POSIX-only call is caught
before CI.
