# Test font

`LiberationSans-Regular.ttf` is Liberation Sans 2.1.5, unchanged, from the
upstream release `liberation-fonts-ttf-2.1.5.tar.gz`
(<https://github.com/liberationfonts/liberation-fonts/releases/tag/2.1.5>,
SHA-256 `7191c669bf38899f73a2094ed00f7b800553364f90e2637010a69c0e268f25d0`).
The file's SHA-256 is
`76d04c18ea243f426b7de1f3ad208e927008f961dc5945e5aad352d0dfde8ee8`.

It is licensed under the SIL Open Font License 1.1; the license is
`LiberationSans-LICENSE.txt`, copied from the same release.

The static vdeck tests (`tests/vdeck/test_vdeck_static.py`) point
`DAGDA_FONT` at it, so they draw with a known font on any machine and in a
container that has no fonts. It is also the font docs/vdeck.md says to ship
with `vdeck-static`.
