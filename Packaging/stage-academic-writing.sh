#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

destination="${1:?Specify the AcademicWritingSkill resource directory}"
if [[ -n "${YANYE_SCHOLARWRITE_SOURCE:-}" ]]; then
    source="$YANYE_SCHOLARWRITE_SOURCE"
    mkdir -p "$destination/integrations"
    cp -R "$source/LICENSE" "$source/SKILL.md" "$source/references" "$destination/"
    cp -R "$source/integrations/yanye" "$destination/integrations/"
    exit 0
fi

repository="https://gitee.com/jiahaomai152XMMMM/scholarwrite.git"
revision="22ebbf30c86007e4b0d23dee18cd8b1d56f90386"
cache="$PWD/.build/scholarwrite"
archive="$cache/$revision.tar"

if [[ ! -f "$archive" ]]; then
    mkdir -p "$cache"
    staging="$(mktemp -d "$cache/fetch.XXXXXX")"
    trap 'rm -rf "$staging"' EXIT
    git init --bare --quiet "$staging/repo"
    git -C "$staging/repo" fetch --quiet --depth 1 --no-tags "$repository" "$revision"
    paths=(LICENSE SKILL.md references)
    if git -C "$staging/repo" cat-file -e "$revision:integrations/yanye" 2>/dev/null; then
        paths+=(integrations/yanye)
    fi
    git -C "$staging/repo" archive --format=tar "$revision" "${paths[@]}" > "$staging/skill.tar"
    mv -f "$staging/skill.tar" "$archive"
fi

mkdir -p "$destination"
tar -xf "$archive" -C "$destination"
if [[ ! -e "$destination/integrations/yanye" ]]; then
    # Compatibility snapshot for published ScholarWrite revisions before version 1 of the integration.
    mkdir -p "$destination/integrations"
    cp -R Packaging/LegacyScholarWriteReview "$destination/integrations/yanye"
fi
