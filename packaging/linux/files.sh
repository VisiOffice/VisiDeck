# Shared by the user install scripts and the Arch package staging step.
install_visideck_files() {
  local root=$1 prefix=$2
  install -Dm755 -- "$root/build/visideck" "$prefix/bin/visideck"
  install -Dm755 -- "$root/build/vdeck" "$prefix/bin/vdeck"
  install -Dm644 -- "$root/packaging/linux/visideck.desktop" "$prefix/share/applications/visideck.desktop"
  install -Dm644 -- "$root/packaging/linux/visideck.svg" "$prefix/share/icons/hicolor/scalable/apps/visideck.svg"
  install -Dm644 -- "$root/packaging/linux/visideck.xml" "$prefix/share/mime/packages/visideck.xml"
}

refresh_visideck_databases() {
  local share=$1/share
  if [[ -d "$share/applications" ]] && command -v update-desktop-database >/dev/null; then
    update-desktop-database "$share/applications"
  fi
  if [[ -d "$share/mime/packages" ]] && command -v update-mime-database >/dev/null; then
    update-mime-database "$share/mime"
  fi
}
