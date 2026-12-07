#!/usr/bin/env bash
#
# Copyright 2026 Davils
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#

# Releases a set of Davils libraries in dependency order.
#
#   scripts/release-train.sh [--dry-run] [--reruns N] <library>...
#
# The order comes from the workspace graph (./gradlew workspaceGraph). Libraries of one level run
# side by side, levels one after the other. For each library:
#
#   1. develop is clean, contains origin/develop, every unreleased commit is signed, gradle.properties
#      names a plain X.Y.Z and CHANGELOG.md has an entry for it.
#   2. Libraries of the train it depends on are raised to their new version in the catalog; locks
#      and verification metadata are written again with local mode off, in one signed commit.
#   3. develop is pushed and its pipeline has to pass.
#   4. main is moved to that commit (fast-forward only), the tag X.Y.Z is pushed, and the pipeline
#      of the tag has to pass: it publishes the release and resolves it as a consumer.
#   5. The GitHub release vX.Y.Z is created from the CHANGELOG entry.
#
# Every step checks the remote state first, so a run that stopped can be started again with the
# same arguments: what is released is skipped. The first failure stops the train and names what
# did not run. The script signs with the key of the person who runs it, so it runs on a developer
# machine and never in CI.

set -euo pipefail

readonly OWNER="davils-com"
readonly WORKSPACE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly RT_METADATA_TASKS="${RT_METADATA_TASKS:-check}"

dry_run=false
reruns=1
libraries=()

die() { echo "release-train: $*" >&2; exit 1; }
log() { echo "[$(date +%H:%M:%S)] $*"; }

while (($#)); do
    case "$1" in
        --dry-run) dry_run=true ;;
        --reruns) shift; reruns="${1:?--reruns needs a number}" ;;
        -h | --help) sed -n '18,40p' "$0"; exit 0 ;;
        -*) die "unknown option $1" ;;
        *) libraries+=("$1") ;;
    esac
    shift
done
((${#libraries[@]})) || die "name at least one library"

if [[ -n "${CI:-}" || -n "${GITHUB_ACTIONS:-}" ]]; then
    die "the release train signs with your key and never runs in CI"
fi
for tool in git gh jq curl; do command -v "$tool" >/dev/null || die "$tool is missing"; done

# --- the graph ---------------------------------------------------------------------------------

(cd "$WORKSPACE" && ./gradlew -q workspaceGraph) || die "could not write the workspace graph"
readonly GRAPH="$WORKSPACE/build/workspace-graph.json"
readonly ROOT="$(cd "$WORKSPACE/.." && pwd)"

for library in "${libraries[@]}"; do
    jq -e --arg n "$library" 'any(.[]; .name == $n)' "$GRAPH" >/dev/null || die "$library is not in the workspace"
    [[ "$library" != kortex && "$library" != kiro ]] || die "$library never takes part in a release"
done

train_json="$(printf '%s\n' "${libraries[@]}" | jq -R . | jq -s 'unique')"

# Levels of the train: a library comes after every library of the train it depends on, directly or
# through libraries outside the train.
levels_json="$(jq --argjson train "$train_json" '
    (map({key: .name, value: .dependsOn}) | from_entries) as $edges
    | def closure($n): [$edges[$n][]] as $d | ($d + ([$d[] | closure(.)] | add // [])) | unique;
    [ $train[] | {name: ., after: [closure(.)[] | select(. as $x | $train | index($x))]} ] as $nodes
    | def level($n): ([$nodes[] | select(.name == $n) | .after[] | level(.) + 1] | max // 0);
    [ $nodes[] | {name, level: level(.name)} ] | group_by(.level) | map(map(.name))
' "$GRAPH")"

path_of() { jq -r --arg n "$1" '.[] | select(.name == $n) | .path' "$GRAPH"; }
deps_of() { jq -r --arg n "$1" '.[] | select(.name == $n) | .dependsOn[]' "$GRAPH"; }
in_train() { jq -e --arg n "$1" 'index($n) != null' <<<"$train_json" >/dev/null; }
version_of() { sed -n 's/^version=//p' "$ROOT/$(path_of "$1")/gradle.properties" | head -1; }

# --- the steps of one library --------------------------------------------------------------------

wait_for_pipeline() { # repo sha what
    local repo="$1" sha="$2" what="$3" id attempt=0
    for _ in $(seq 1 60); do
        id="$(gh run list -R "$OWNER/$repo" --commit "$sha" --workflow Pipeline --event push \
            --json databaseId,headBranch --jq "map(select(.headBranch == \"$what\")) | .[0].databaseId // empty")"
        [[ -n "$id" ]] && break
        sleep 10
    done
    [[ -n "$id" ]] || { log "$repo: no pipeline started for $what at ${sha:0:7}"; return 1; }
    while true; do
        if gh run watch "$id" -R "$OWNER/$repo" --exit-status --interval 30 >/dev/null 2>&1; then
            log "$repo: pipeline of $what passed (run $id)"
            return 0
        fi
        if ((attempt < reruns)); then
            attempt=$((attempt + 1))
            log "$repo: pipeline of $what failed (run $id), running its failed jobs again ($attempt/$reruns)"
            gh run rerun "$id" -R "$OWNER/$repo" --failed
            sleep 20
        else
            log "$repo: pipeline of $what failed: https://github.com/$OWNER/$repo/actions/runs/$id"
            return 1
        fi
    done
}

release_notes() { # dir version
    local dir="$1" version="$2"
    echo "### $version"
    awk -v v="$version" '
        $0 ~ "^## " v " " {f = 1; next}
        /^## / {if (f) exit}
        f' "$dir/CHANGELOG.md" | sed 's/^### /#### /'
}

release_one() { # library
    local library="$1" repo dir version sha
    repo="$library"
    dir="$ROOT/$(path_of "$library")"
    cd "$dir"
    version="$(version_of "$library")"

    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { log "$repo: version '$version' is not a release"; return 1; }
    grep -q "^## $version - " CHANGELOG.md || { log "$repo: CHANGELOG.md has no entry for $version"; return 1; }

    git fetch -q origin --tags
    if git rev-parse -q --verify "refs/tags/$version" >/dev/null; then
        log "$repo: $version is tagged already"
        # The tag pipeline publishes the release. A tag whose pipeline failed has published nothing,
        # so it is never taken as done: its pipeline has to pass, with its failed jobs run again.
        if ! $dry_run; then
            wait_for_pipeline "$repo" "$(git rev-parse "refs/tags/$version^{commit}")" "$version" || return 1
        fi
    else
        [[ "$(git branch --show-current)" == develop ]] || { log "$repo: not on develop"; return 1; }
        [[ -z "$(git status --porcelain)" ]] || { log "$repo: the working tree is not clean"; return 1; }
        git merge-base --is-ancestor origin/develop HEAD || { log "$repo: develop lacks commits of origin/develop"; return 1; }
        git merge-base --is-ancestor origin/main HEAD || { log "$repo: main has commits develop lacks"; return 1; }

        local raised=()
        local dependency new
        for dependency in $(deps_of "$library"); do
            in_train "$dependency" || continue
            new="$(version_of "$dependency")"
            if grep -qE "^$dependency = \"" gradle/libs.versions.toml &&
                ! grep -qE "^$dependency = \"$new\"" gradle/libs.versions.toml; then
                raised+=("$dependency $new")
            fi
        done
        # A library of the train it depends on was built locally until now, so its locks could not
        # be written against the release. Write them again whenever one is in the train, even when
        # the catalog names the new version already, and commit only what changed.
        local upstream=()
        for dependency in $(deps_of "$library"); do
            in_train "$dependency" && upstream+=("$dependency $(version_of "$dependency")")
        done
        if ((${#upstream[@]})); then
            local entry
            for entry in "${raised[@]}"; do
                set -- $entry
                if $dry_run; then
                    log "$repo: would raise $1 to $2"
                else
                    sed -i -E "s/^$1 = \"[^\"]*\"/$1 = \"$2\"/" gradle/libs.versions.toml
                fi
            done
            if $dry_run; then
                log "$repo: would write locks and verification metadata against $(printf '%s, ' "${upstream[@]}" | sed 's/, $//')"
            else
                ./gradlew -Pkreate.local=false kreateResolveAndLockAll :build-logic:dependencies \
                    --write-locks --no-configuration-cache -q
                ./gradlew -Pkreate.local=false --write-verification-metadata pgp,sha256 --export-keys \
                    --no-configuration-cache -q $RT_METADATA_TASKS
                if [[ -n "$(git status --porcelain)" ]]; then
                    git add -A
                    git commit -S -q -m "build: depend on the released $(printf '%s, ' "${upstream[@]}" | sed 's/, $//')"
                fi
            fi
        fi

        local unsigned
        unsigned="$(git log --format='%h %G?' origin/main..HEAD | awk '$2 != "G" {print $1}')"
        [[ -z "$unsigned" ]] || { log "$repo: unsigned commits: $unsigned"; return 1; }

        if $dry_run; then
            log "$repo: would release $version from develop $(git rev-parse --short HEAD)"
            return 0
        fi

        sha="$(git rev-parse HEAD)"
        if [[ "$(git rev-parse origin/develop)" != "$sha" ]]; then
            git push -q origin develop
        fi
        wait_for_pipeline "$repo" "$sha" develop || return 1

        git push -q origin "$sha:refs/heads/main"
        git tag "$version" "$sha"
        git push -q origin "refs/tags/$version"
        wait_for_pipeline "$repo" "$sha" "$version" || return 1
    fi

    if $dry_run; then return 0; fi
    if gh release view "$version" -R "$OWNER/$repo" >/dev/null 2>&1; then
        log "$repo: the GitHub release of $version exists"
    else
        release_notes "$dir" "$version" | gh release create "$version" -R "$OWNER/$repo" --verify-tag \
            --title "v$version" --notes-file - >/dev/null
        log "$repo: released $version: https://github.com/$OWNER/$repo/releases/tag/$version"
    fi
}

# --- the train -----------------------------------------------------------------------------------

readonly LOGS="$WORKSPACE/build/release-train/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$LOGS"
level_count="$(jq length <<<"$levels_json")"
log "Train: $(jq -c . <<<"$levels_json") (logs in $LOGS)"

done_list=()
for ((i = 0; i < level_count; i++)); do
    mapfile -t members < <(jq -r ".[$i][]" <<<"$levels_json")
    log "Level $((i + 1)): ${members[*]}"
    pids=()
    for library in "${members[@]}"; do
        (release_one "$library") >"$LOGS/$library.log" 2>&1 &
        pids+=("$!")
    done
    failed=()
    for j in "${!members[@]}"; do
        if wait "${pids[$j]}"; then
            done_list+=("${members[$j]}")
            tail -n 1 "$LOGS/${members[$j]}.log"
        else
            failed+=("${members[$j]}")
        fi
    done
    if ((${#failed[@]})); then
        for library in "${failed[@]}"; do
            echo "--- $library ($LOGS/$library.log)" >&2
            tail -n 20 "$LOGS/$library.log" >&2
        done
        not_run="$(jq -r "[.[$((i + 1)):][][]] | join(\", \")" <<<"$levels_json")"
        die "stopped. Failed: ${failed[*]}. Done: ${done_list[*]:-none}. Not run: ${not_run:-none}. Fix it and run the same command again."
    fi
done
log "Done: ${done_list[*]}"
