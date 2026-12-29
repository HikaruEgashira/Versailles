#!/bin/bash
# Packages Versailles for Ubuntu 26.04 with GNOME: builds the app and puts it, the extension of the shell and the Settings
# window in a .deb. Everything lands in ~/.versailles-build/, outside the repository.
#
# Usage: scripts/package-linux.sh [--diagnostics | --for-release] [--report-url URL] [VERSION]
#
#   --diagnostics   adds the command `versailles-linux`. For a test machine, never for people: the version says so.
#   --report-url    the HTTPS address that receives "Report a problem"; VERSAILLES_REPORT_URL when set. Without it the app only
#                   copies or saves a report.
#   --for-release   stops before building when there is no report address, or the version is not X.Y.Z. It
#                   builds everything again.
#
# Needs, besides Swift: libglib2.0-dev libsecret-1-dev libpng-dev libturbojpeg0-dev libpulse-dev libsqlite3-dev dpkg-dev openssl
set -euo pipefail
# What is installed is written by the administrator alone, whatever the one who packages it has set.
umask 022
cd "$(dirname "$0")/.."

usage() { echo "usage: scripts/package-linux.sh [--diagnostics | --for-release] [--report-url URL] [VERSION]" >&2; exit 2; }
fail() { echo "package-linux: ERROR: $1" >&2; exit 1; }

PROGRAMS=(VersaillesLinuxApp)
REPORT_URL="${VERSAILLES_REPORT_URL:-}"
FOR_RELEASE=0
while [[ "${1:-}" == --* ]]; do
    case "$1" in
        --diagnostics) PROGRAMS=(VersaillesLinuxApp versailles-linux) ;;
        --for-release) FOR_RELEASE=1 ;;
        --report-url) (( $# >= 2 )) || usage; REPORT_URL="$2"; shift ;;
        *) usage ;;
    esac
    shift
done
(( $# <= 1 && (FOR_RELEASE == 0 || ${#PROGRAMS[@]} == 1) )) || usage
if [[ -n "$REPORT_URL" ]]; then
    # The same the app takes: https, with no account, query nor fragment, in plain letters.
    LC_ALL=C grep -Eqx 'https://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._~%/-]*)?' <<< "$REPORT_URL" && [[ "$REPORT_URL" != *$'\n'* ]] ||
        fail "the report address must be a clean https:// address, without credentials, query or fragment"
elif (( FOR_RELEASE )); then
    fail "a package to publish needs a report address: pass --report-url or set VERSAILLES_REPORT_URL"
fi
VERSION="${1:-$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//')}"
VERSION="${VERSION:-0.0.0}"
[[ "$VERSION" =~ ^[0-9][0-9A-Za-z.+~]*$ ]] || { echo "package-linux: '$VERSION' is not a version" >&2; exit 2; }
if (( FOR_RELEASE )) && ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then fail "a package to publish has a version X.Y.Z, and not $VERSION"; fi
# With "~" it comes before the version for people, so that one always takes its place.
(( ${#PROGRAMS[@]} == 1 )) || VERSION+="~diagnostics"
ARCH="$(dpkg --print-architecture)"
OUT="$HOME/.versailles-build"
STAGE="$OUT/linux/versailles"
EXTENSION="versailles@versailles.dev"
APP="dev.versailles.Versailles"

# The new build system of Swift 6.4 stops at the planning of this package.
BUILD=(swift build --build-system native -c release --static-swift-stdlib --scratch-path "$OUT/linux/swift")
# From nothing for people: a build over another left code that reserved a class with the size it had before, and the app died as it opened.
if (( FOR_RELEASE )); then rm -rf "$OUT/linux/swift"; fi
for product in "${PROGRAMS[@]}"; do "${BUILD[@]}" --product "$product"; done
BIN="$("${BUILD[@]}" --show-bin-path)"

rm -rf "$STAGE"
LIB="$STAGE/usr/lib/versailles" SHARE="$STAGE/usr/share"
SHELL_FOLDER="$SHARE/gnome-shell/extensions/$EXTENSION"
install -d "$LIB" "$SHELL_FOLDER" "$STAGE/DEBIAN"
install -m 755 -s "${PROGRAMS[@]/#/$BIN/}" "$LIB/"
install -m 644 Resources/linux/settings.js Resources/linux/settings-view.js Resources/linux/settings.css Resources/linux/settings-scenes.js Resources/linux/settings-art.js Resources/linux/settings-rows.js Resources/linux/key-press-motion.js Resources/linux/way-back.js Resources/linux/AdwaitaSans-Regular.ttf Resources/NameSound/versailles.f16 "$LIB/"
printf '%s\n' "$VERSION" > "$LIB/version.txt"
# What puts the next version in, as the administrator, and the key it checks it with: the one of the app.
install -m 755 Resources/linux/versailles-install "$LIB/"
scripts/update-public-key.sh > "$LIB/update-key.pem"
install -D -m 644 Resources/linux/dev.versailles.install.policy "$SHARE/polkit-1/actions/dev.versailles.install.policy"
if [[ -n "$REPORT_URL" ]]; then printf '%s\n' "$REPORT_URL" > "$LIB/report_url.txt"; fi
install -m 644 "Resources/linux/$EXTENSION"/* "$SHELL_FOLDER/"
install -m 644 "Resources/linux/$EXTENSION/look.js" "Resources/linux/$EXTENSION/motion.js" "Resources/linux/$EXTENSION/back.js" "$LIB/"
# GNOME reads the extension only at login: by this the app knows that the one it talks to came in another package.
sed -i "s/^{\$/{\n  \"version-name\": \"$VERSION\",/" "$SHELL_FOLDER/metadata.json"
grep -qF "\"version-name\": \"$VERSION\"" "$SHELL_FOLDER/metadata.json" || { echo "package-linux: metadata.json did not take the version" >&2; exit 1; }
# Of whoever builds it, who may have left a copy there.
rm -f "$SHELL_FOLDER/development.js"
install -m 644 Resources/AppIcon/AppIcon.svg "$SHELL_FOLDER/versailles.svg"
if (( ${#PROGRAMS[@]} > 1 )); then
    install -d "$STAGE/usr/bin"
    ln -s ../lib/versailles/versailles-linux "$STAGE/usr/bin/versailles-linux"
fi
install -D -m 644 Resources/AppIcon/AppIcon.svg "$SHARE/icons/hicolor/scalable/apps/$APP.svg"
install -D -m 644 "Resources/linux/$APP.desktop" "$SHARE/applications/$APP.desktop"
install -D -m 644 LICENSE "$SHARE/doc/versailles/copyright"
install -m 644 NOTICE Resources/linux/AdwaitaSans-OFL.txt "$SHARE/doc/versailles/"

# The libraries the programs are linked to, with the versions they need.
install -d "$OUT/linux/deps/debian"
printf 'Source: versailles\n\nPackage: versailles\nArchitecture: any\n' > "$OUT/linux/deps/debian/control"
LIBRARIES="$(cd "$OUT/linux/deps" && dpkg-shlibdeps -O "${PROGRAMS[@]/#/$LIB/}" | sed -n 's/^shlibs:Depends=//p')"

cat > "$STAGE/DEBIAN/control" <<END
Package: versailles
Version: $VERSION
Architecture: $ARCH
Maintainer: The Versailles Authors <noreply@github.com>
Installed-Size: $(du -sk "$STAGE/usr" | cut -f1)
Depends: $LIBRARIES, gnome-shell (>= 50~), gnome-shell (<< 51~), gjs, gir1.2-gtk-4.0, gir1.2-adw-1, at-spi2-core, espeak-ng, curl, tar, bzip2, unzip, ca-certificates, openssl, pkexec
Recommends: gnome-keyring
Section: utils
Priority: optional
Homepage: https://github.com/Grasel-Labs/Versailles
Description: voice assistant that reads the screen and acts on it
 Say or type what you want done, and Versailles does it in the programs you
 already use: it opens, clicks, writes and answers.
 .
 After installing, log out and in again: GNOME turns the extension on then.
END

# The version before, which `versailles-install` keeps, goes away with the program.
cat > "$STAGE/DEBIAN/postrm" <<'END'
#!/bin/sh
set -e
case "$1" in remove | purge) rm -rf /var/lib/versailles ;; esac
END
chmod 755 "$STAGE/DEBIAN/postrm"

DEB="$OUT/versailles_${VERSION}_$ARCH.deb"
dpkg-deb --root-owner-group --build "$STAGE" "$DEB" >/dev/null
echo "$DEB"
