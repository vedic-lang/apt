#!/usr/bin/env bash
# Test the actual Debian client in clean amd64 systems. Pass a site directory or "live".
set -euo pipefail
target=${1:?usage: test-install.sh SITE_DIRECTORY_OR_live}
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
mounts=()
expected_versions=
if [[ "$target" == live ]]; then
    curl --fail --silent --show-error --location --retry 3 \
        https://vedic-lang.github.io/apt/vedic.sources -o "$scratch/vedic.sources"
    # Verify the exact certificate APT will trust, independently of the site.
    sed -n '/^Signed-By:$/,$p' "$scratch/vedic.sources" | tail -n +2 |
        sed -e 's/^ //' -e 's/^\.$//' > "$scratch/archive.asc"
    cmp "$(dirname "$0")/../vedic-archive-key.asc" "$scratch/archive.asc"
else
    manifest="$(dirname "$0")/../packages.tsv"
    expected_versions=$(awk '!/^#/ && NF { print $2 }' "$manifest" | sort -V)
    # Exercise the package rename with the actual 1.2.2 installer.
    read -r tag _ _ asset digest _ < <(awk '$1 == "v1.2.2"' "$manifest")
    curl --fail --silent --show-error --location --retry 3 \
        "https://github.com/vedic-lang/vedic/releases/download/$tag/$asset" -o "$scratch/legacy.deb"
    echo "$digest  $scratch/legacy.deb" | sha256sum --check
    site=$(cd "$target" && pwd)
    mounts=(-v "$site:/archive:ro" -v "$scratch/legacy.deb:/tmp/legacy-1.2.2.deb:ro")
    sed 's|^URIs: .*|URIs: file:/archive|' "$site/vedic.sources" > "$scratch/vedic.sources"
fi
chmod 644 "$scratch/vedic.sources"
for distro in debian:13-slim ubuntu:24.04; do
    echo "Testing $target on $distro"
    docker run --rm --platform linux/amd64 -i "${mounts[@]}" \
        -e "EXPECTED_VERSIONS=$expected_versions" \
        -v "$scratch/vedic.sources:/etc/apt/sources.list.d/vedic.sources:ro" "$distro" bash -se <<'TEST'
export DEBIAN_FRONTEND=noninteractive
if ! test -s /etc/ssl/certs/ca-certificates.crt && grep -q 'URIs: https:' /etc/apt/sources.list.d/vedic.sources; then
    # Bootstrap HTTPS using the distribution's own archive.
    distro_source=$(find /etc/apt/sources.list.d -name '*.sources' ! -name vedic.sources -print -quit)
    apt-get -o Dir::Etc::sourcelist="$distro_source" -o Dir::Etc::sourceparts=- update
    apt-get -o Dir::Etc::sourcelist="$distro_source" -o Dir::Etc::sourceparts=- install -y ca-certificates
fi
options=(-o Dir::Etc::sourcelist=/etc/apt/sources.list.d/vedic.sources -o Dir::Etc::sourceparts=-)
apt-get "${options[@]}" --error-on=any update
versions=$(apt-cache "${options[@]}" madison vedic | awk '{print $3}' | sort -Vu)
test -n "$versions"
if [[ -n "$EXPECTED_VERSIONS" ]]; then test "$versions" = "$EXPECTED_VERSIONS"; fi

check_install() {
    local version=$1 cli_version="Vedic v${1%-*}" program='वद("नमस्ते विश्व!");'
    case "$version" in
        1.2.0-*) cli_version="v1.2.0"; program='वद् "नमस्ते विश्व!";' ;;
        1.2.2-*) cli_version="v1.2.2"; program='वद "नमस्ते विश्व!";' ;;
    esac
    printf '%s\n' "$program" > /tmp/hello.ved
    test "$(command -v vedic)" = /usr/bin/vedic
    test "$(dpkg-query -W -f='${Architecture}' vedic)" = amd64
    test "$(dpkg-query -W -f='${Version}' vedic)" = "$version"
    test "$(vedic --version)" = "$cli_version"
    test "$(vedic /tmp/hello.ved)" = 'नमस्ते विश्व!'
    if [[ "$version" == 3.0.0-* ]]; then
        printf '%s\n' 'आवाहन "hello.ved";' > /tmp/import.ved
        test "$(vedic /tmp/import.ved)" = 'नमस्ते विश्व!'
        printf '%s\n' 'अवहन "hello.ved";' > /tmp/import.ved
        local status=0
        vedic /tmp/import.ved > /tmp/output 2>/tmp/error || status=$?
        test "$status" = 65
        test ! -s /tmp/output
        grep -Fq "insert ';' here" /tmp/error
    fi
    if dpkg --compare-versions "$version" ge 3.1.2; then
        # Before 3.1.2 the REPL crashed on its first line.
        printf '%s\n' 'मान क = ५;' 'वद(क + १);' '#exit' | vedic -r > /tmp/repl
        grep -q '६$' /tmp/repl
    fi
    if dpkg --compare-versions "$version" ge 3.1.3; then
        # 3.1.3 appends several .आगम values in call order and counts कुल in characters, not bytes.
        printf '%s\n' 'मान ल = [];' 'ल.आगम("क", "ख");' 'वद(ल);' 'वद(कुल("नमस्ते"));' > /tmp/fixes.ved
        test "$(vedic /tmp/fixes.ved)" = "$(printf '%s\n' '[क, ख]' '६')"
    fi
    printf 'Installed vedic %s and ran Hello World.\n' "$version"
}

current=$(tail -n 1 <<< "$versions")
apt-get "${options[@]}" install -y vedic
check_install "$current"
while IFS= read -r version; do
    if [[ "$version" == "$current" ]]; then continue; fi
    apt-get "${options[@]}" install -y --allow-downgrades "vedic=$version"
    check_install "$version"
    apt-get "${options[@]}" install -y vedic
    check_install "$current"
done <<< "$versions"

if [[ -f /tmp/legacy-1.2.2.deb ]]; then
    apt-get "${options[@]}" remove -y vedic
    dpkg -i /tmp/legacy-1.2.2.deb
    test -x /usr/local/bin/vedic
    apt-get "${options[@]}" install -y vedic=1.2.2-1
    test ! -e /usr/local/bin/vedic
    check_install 1.2.2-1
    apt-get "${options[@]}" install -y vedic
    check_install "$current"
fi
TEST
done
