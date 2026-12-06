#!/usr/bin/env bash
# Purity scan: this repo is public. It must never carry a real IP,
# hostname, username, serial number, email address, or the internal
# names of a site's serving stack (private recipe builds, internal
# image tags, private registries). Examples use IETF documentation
# ranges and placeholders (user gb10, hosts node1..node4).
#
# Two tiers:
#   FAIL  - personal identifiers and internal image tags. Any hit
#           fails the scan (exit 1).
#   REVIEW - recipe and image names generally. Public projects that
#           are credited in this repo (spark-ds41f, TensorFold, and
#           the tools in README Attribution) are legitimate in prose;
#           an uncredited name is a leak. Hits print for a human to
#           judge; --strict makes them fail too.
#
# Site-private terms (your real hostnames, your internal image
# names) must never be written into this repo, not even as scan
# patterns. Keep them in a local file, one extended regex per line,
# and point the scan at it:
#   PURITY_DENYLIST=~/.gb10-ops-denylist bash tests/purity-scan.sh
# Lines from that file are FAIL tier and are not echoed back.
#
# Usage:
#   bash tests/purity-scan.sh [--strict] [path]   # default path: repo root

set -uo pipefail

STRICT=0
ROOT=""
for arg in "$@"; do
    case "$arg" in
        --strict) STRICT=1 ;;
        -h|--help) sed -n '2,28p' "$0"; exit 0 ;;
        *) ROOT="$arg" ;;
    esac
done
if [ -z "$ROOT" ]; then
    ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fi
[ -d "$ROOT" ] || { echo "purity-scan: $ROOT is not a directory" >&2; exit 2; }

FAIL=0
REVIEW=0
note_fail()   { echo "FAIL  $1"; FAIL=1; }
note_review() { echo "REVIEW $1"; REVIEW=1; }

# Scan text files only, never .git, never binaries, never this script
# (its patterns would match themselves).
FILES=$(cd "$ROOT" && find . -path ./.git -prune -o -type f -print \
    | grep -v '^\./tests/purity-scan\.sh$' \
    | while IFS= read -r f; do
        grep -Iq . "$ROOT/$f" 2>/dev/null && echo "$f"
      done)

scan() { # scan <label> <tier> <extended-regex>   (matching is case-insensitive)
    local label="$1" tier="$2" re="$3" hits
    hits=$(cd "$ROOT" && grep -niIE "$re" $FILES 2>/dev/null || true)
    [ -z "$hits" ] && return 0
    while IFS= read -r line; do
        [ "$tier" = fail ] && note_fail "$label: $line" || note_review "$label: $line"
    done <<< "$hits"
}

# --- FAIL: IPv4 outside documentation / loopback / wildcard ranges.
# Documentation ranges (192.0.2.0/24, 198.51.100.0/24, 203.0.113.0/24),
# 0.0.0.0, 127.0.0.0/8 and 255.255.255.255 are the only allowed quads.
IPV4=$(cd "$ROOT" && grep -noIE '([0-9]{1,3}\.){3}[0-9]{1,3}' $FILES 2>/dev/null \
    | grep -vE ':(192\.0\.2|198\.51\.100|203\.0\.113)\.[0-9]{1,3}$' \
    | grep -vE ':127\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$' \
    | grep -vE ':(0\.0\.0\.0|255\.255\.255\.255)$' || true)
[ -n "$IPV4" ] && while IFS= read -r line; do note_fail "ipv4: $line"; done <<< "$IPV4"

# --- FAIL: MAC addresses, email addresses, board serial shapes.
scan "mac"    fail '([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}'
scan "email"  fail '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'
scan "serial" fail '\bSN[0-9]{8,}\b'

# --- FAIL: key material and phone numbers. (These two checks come
# from the scan's earlier form; the two-tier rewrite kept them.)
scan "key-material" fail 'BEGIN ([A-Z]+ )?PRIVATE KEY|ghp_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|sk-[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16}|xox[baprs]-[A-Za-z0-9-]{10,}'
scan "phone"        fail '\+1[-. ][0-9]{3}[-. ][0-9]{3}[-. ][0-9]{4}'

# --- FAIL: home paths with a real (non-placeholder) user. Documented
# placeholders (gb10, user, you, nodeN) are filtered out of the hits.
HOMEHITS=$(cd "$ROOT" && grep -noIE '/(home|Users)/[A-Za-z0-9._-]+' $FILES 2>/dev/null \
    | grep -vE ':/(home|Users)/(gb10|user|you|node[0-9]+)$' || true)
[ -n "$HOMEHITS" ] && while IFS= read -r line; do note_fail "home-path: $line"; done <<< "$HOMEHITS"

# --- FAIL: internal image tags and private registries.
scan "internal-image-tag" fail '\bcandidate-[0-9]+\b'
scan "private-registry"   fail '[A-Za-z0-9.-]+:(5000|4433)/[A-Za-z0-9._/-]+|\b[A-Za-z0-9.-]+\.(local|lan)/[A-Za-z0-9._/-]+:'

# --- REVIEW: recipe and image names. Public, credited projects are
# fine in prose; anything else gets a human look.
scan "recipe-name" review 'tensorfold|spark-ds41f|vllm|tensorrt|llama\.cpp'
scan "image-ref"   review '(^|[[:space:]"])image:[[:space:]]*[A-Za-z0-9._/-]+:[A-Za-z0-9._-]+|docker[[:space:]]+pull[[:space:]]+[A-Za-z0-9._/-]+'

# --- FAIL: site-private denylist (never committed, never echoed).
if [ -n "${PURITY_DENYLIST:-}" ]; then
    if [ -r "$PURITY_DENYLIST" ]; then
        while IFS= read -r re; do
            [ -z "$re" ] && continue
            case "$re" in \#*) continue ;; esac
            hits=$(cd "$ROOT" && grep -nIE "$re" $FILES 2>/dev/null || true)
            [ -n "$hits" ] && while IFS= read -r line; do
                note_fail "denylist: $line"
            done <<< "$hits"
        done < "$PURITY_DENYLIST"
    else
        echo "purity-scan: PURITY_DENYLIST=$PURITY_DENYLIST is not readable" >&2
        exit 2
    fi
fi

# --- ADVISORY: author identities in git history. Reported, never
# counted, never fails: rewriting history is an owner decision, not
# a scan's. (Also from the scan's earlier form.)
if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
    echo "history author identities (advisory, non-noreply only):"
    git -C "$ROOT" log --all --format='%an <%ae>' 2>/dev/null | sort -u \
        | grep -vE 'users\.noreply\.github\.com|noreply@github\.com' \
        | sed 's/^/  /' || true
fi

if [ "$FAIL" -eq 1 ]; then
    echo "purity-scan: FAIL"
    exit 1
fi
if [ "$REVIEW" -eq 1 ] && [ "$STRICT" -eq 1 ]; then
    echo "purity-scan: FAIL (review hits under --strict)"
    exit 1
fi
if [ "$REVIEW" -eq 1 ]; then
    echo "purity-scan: PASS with REVIEW hits (public credited names expected; check each is credited)"
    exit 0
fi
echo "purity-scan: PASS"
exit 0
