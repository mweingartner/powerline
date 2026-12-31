#!/bin/zsh
# Prepare the signed GitHub release assets without publishing them.
set -euo pipefail
if (( $# != 3 )); then
    echo "Usage: $0 <Sparkle bin directory> <Powerline-X.Y.Z.dmg> <release notes.html>" >&2
    exit 1
fi
tools=${1:A}
disk=${2:A}
notes=${3:A}
version=${disk:t:r}
version=${version#Powerline-}
account=com.mweingar.Powerline
repo=https://github.com/mweingartner/powerline
[[ ${disk:t} == "Powerline-$version.dmg" && $version == <->.<->.<-> && -f "$disk" && -f "$notes" ]]
expected=$(plutil -extract SUPublicEDKey raw -o - "${0:A:h:h}/Powerline/Info.plist")
[[ "$("$tools/generate_keys" --account "$account" -p)" == "$expected" ]] || {
    echo 'The signing account must match the public key in Powerline.' >&2
    exit 1
}

# Work on one stable release at a time. Never modify previous signed assets.
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
cp "$disk" "$stage/"
cp "$notes" "$stage/Powerline-$version.html"
"$tools/generate_appcast" --account "$account" --maximum-deltas 0 --embed-release-notes \
    --link "$repo/releases/tag/v$version" \
    --download-url-prefix "$repo/releases/download/v$version/" "$stage"
feed="$stage/appcast.xml"
"$tools/sign_update" --account "$account" --verify "$feed"
field() { /usr/bin/xmllint --xpath "string($1)" "$feed"; }
[[ "$(field '/rss/channel/*[local-name()="bundleIdentifier"]')" == "$account" ]]
[[ "$(field '/rss/channel/item/*[local-name()="shortVersionString"]')" == "$version" ]]
[[ "$(field '/rss/channel/item/enclosure/@url')" == "$repo/releases/download/v$version/${disk:t}" ]]
signature=$(field '/rss/channel/item/enclosure/@*[local-name()="edSignature"]')
"$tools/sign_update" --account "$account" --verify "$disk" "$signature"
cd "${disk:h}"
shasum -a 256 "${disk:t}" > "${disk:t}.sha256"
cp "$feed" appcast.xml
