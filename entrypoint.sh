#!/usr/bin/env bash
set -euo pipefail

DENYLIST_FILE="/chars.denylist.txt"
API_BASE="${GITHUB_API_URL:-https://api.github.com}"

count_denylist_chars() {
    local body="$1"
    local total=0

    while IFS= read -r char || [[ -n "$char" ]]; do
        [[ -z "$char" ]] && continue
        count=$(printf '%s' "$body" | grep -oF "$char" | wc -l)
        total=$((total + count))
    done < "$DENYLIST_FILE"

    echo "$total"
}

is_ignored_user() {
    local username="$1"
    local ignore_file="$2"

    [[ -z "$ignore_file" ]] && return 1
    [[ ! -f "$ignore_file" ]] && return 1

    grep -qxF "$username" "$ignore_file"
}

get_pr_commit_messages() {
    local repo="$1"
    local number="$2"
    local token="$3"

    curl -s \
        -H "Authorization: token $token" \
        -H "Accept: application/vnd.github.v3+json" \
        "${API_BASE}/repos/${repo}/pulls/${number}/commits" \
        | jq -r '.[].commit.message'
}

determine_likelihood() {
    local count="$1"
    local medium_threshold="$2"
    local high_threshold="$3"

    if [ "$count" -ge "$high_threshold" ]; then
        echo "ai: high"
    elif [ "$count" -ge "$medium_threshold" ]; then
        echo "ai: medium"
    else
        echo "ai: low"
    fi
}

ensure_label_exists() {
    local repo="$1"
    local label="$2"
    local color="$3"
    local token="$4"

    http_code=$(curl -s -o /dev/null -w "%{http_code}" -X POST \
        -H "Authorization: token $token" \
        -H "Accept: application/vnd.github.v3+json" \
        "${API_BASE}/repos/${repo}/labels" \
        -d "{\"name\": \"${label}\", \"color\": \"${color}\"}")

    # 201 = created, 422 = already exists — both are acceptable
    if [ "$http_code" != "201" ] && [ "$http_code" != "422" ]; then
        echo "Warning: unexpected response $http_code when ensuring label '${label}' exists" >&2
    fi
}

remove_ai_labels() {
    local repo="$1"
    local number="$2"
    local token="$3"

    current_ai_labels=$(curl -s \
        -H "Authorization: token $token" \
        -H "Accept: application/vnd.github.v3+json" \
        "${API_BASE}/repos/${repo}/issues/${number}/labels" \
        | jq -r '.[] | select(.name | startswith("ai: ")) | .name')

    while IFS= read -r label_name; do
        [[ -z "$label_name" ]] && continue
        encoded_label="${label_name// /%20}"
        curl -s -o /dev/null -X DELETE \
            -H "Authorization: token $token" \
            -H "Accept: application/vnd.github.v3+json" \
            "${API_BASE}/repos/${repo}/issues/${number}/labels/${encoded_label}"
    done <<< "$current_ai_labels"
}

apply_label() {
    local repo="$1"
    local number="$2"
    local label="$3"
    local token="$4"

    http_code=$(curl -s -o /dev/null -w "%{http_code}" -X POST \
        -H "Authorization: token $token" \
        -H "Accept: application/vnd.github.v3+json" \
        "${API_BASE}/repos/${repo}/issues/${number}/labels" \
        -d "{\"labels\": [\"${label}\"]}")

    if [ "$http_code" != "200" ]; then
        echo "Error: failed to apply label '${label}' (HTTP ${http_code})" >&2
        exit 1
    fi
}

main() {
    local token="${GITHUB_TOKEN}"
    local medium_threshold="${MEDIUM_THRESHOLD:-5}"
    local high_threshold="${HIGH_THRESHOLD:-10}"
    local ignore_users_file="${IGNORE_USERS_FILE:-}"
    local repo="${GITHUB_REPOSITORY}"
    local event_name="${GITHUB_EVENT_NAME}"

    if [ "$event_name" = "issues" ]; then
        number=$(jq -r '.issue.number' "$GITHUB_EVENT_PATH")
        author=$(jq -r '.issue.user.login' "$GITHUB_EVENT_PATH")
        body=$(jq -r '.issue.body // ""' "$GITHUB_EVENT_PATH")
    elif [ "$event_name" = "pull_request" ]; then
        number=$(jq -r '.pull_request.number' "$GITHUB_EVENT_PATH")
        author=$(jq -r '.pull_request.user.login' "$GITHUB_EVENT_PATH")
        body=$(jq -r '.pull_request.body // ""' "$GITHUB_EVENT_PATH")
    else
        echo "Unsupported event: $event_name" >&2
        exit 1
    fi

    if is_ignored_user "$author" "$ignore_users_file"; then
        echo "Skipping ${event_name} #${number}: author '${author}' is in the ignore list."
        exit 0
    fi

    echo "Scanning ${event_name} #${number}..."

    count=$(count_denylist_chars "$body")

    if [ "$event_name" = "pull_request" ]; then
        commit_messages=$(get_pr_commit_messages "$repo" "$number" "$token")
        commit_count=$(count_denylist_chars "$commit_messages")
        echo "Denylist character count (body): $count, (commits): $commit_count"
        count=$((count + commit_count))
    else
        echo "Denylist character count: $count"
    fi

    label=$(determine_likelihood "$count" "$medium_threshold" "$high_threshold")
    echo "Likelihood: $label"

    ensure_label_exists "$repo" "ai: low"    "0e8a16" "$token"
    ensure_label_exists "$repo" "ai: medium" "e4a10a" "$token"
    ensure_label_exists "$repo" "ai: high"   "d73a4a" "$token"

    remove_ai_labels "$repo" "$number" "$token"
    apply_label "$repo" "$number" "$label" "$token"

    echo "Done. Applied '${label}' to ${event_name} #${number}."
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main
fi
