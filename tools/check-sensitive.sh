#!/usr/bin/env bash
# Scan files tracked or staged in git for things that must not be published:
#   - real AWS account IDs (any 12-digit number except AWS documentation placeholders)
#   - email addresses in file contents (except example.com / noreply addresses)
#   - a commit identity (git user.email) containing a denylisted term
#   - AWS access keys and private key blocks
#   - any term listed in .sensitive-terms (git-ignored; one term per line,
#     e.g. company, customer or internal tool names)
#
# Usage:  tools/check-sensitive.sh            # scan tracked + staged files
#         tools/check-sensitive.sh --install  # also install as a git pre-commit hook
set -uo pipefail
root="$(git rev-parse --show-toplevel)"
cd "$root"

if [[ "${1:-}" == "--install" ]]; then
  hook="$root/.git/hooks/pre-commit"
  printf '#!/usr/bin/env bash\nexec "%s/tools/check-sensitive.sh"\n' "$root" >"$hook"
  chmod +x "$hook"
  echo "Installed pre-commit hook -> $hook"
fi

files=$( { git ls-files; git diff --cached --name-only --diff-filter=ACM; } | sort -u \
         | grep -v -E '(^|/)\.terraform\.lock\.hcl$|\.png$|\.jpg$|^tools/check-sensitive\.sh$' )
[[ -z "$files" ]] && exit 0

fail=0
report() { echo "  $1"; fail=1; }

# 12-digit numbers that are not AWS doc placeholders
hits=$(grep -n -o -E '\b[0-9]{12}\b' $files 2>/dev/null \
       | grep -v -E ':(111122223333|123456789012|444455556666|555555555555|000000000000)$' || true)
[[ -n "$hits" ]] && { echo "Possible AWS account IDs:"; while read -r l; do report "$l"; done <<<"$hits"; }

# Email addresses
hits=$(grep -n -o -E '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' $files 2>/dev/null \
       | grep -v -i -E '@(example\.(com|org|net)|users\.noreply\.github\.com|anthropic\.com)$' || true)
[[ -n "$hits" ]] && { echo "Email addresses:"; while read -r l; do report "$l"; done <<<"$hits"; }

# Credentials
hits=$(grep -n -E '(AKIA|ASIA)[A-Z0-9]{16}|-----BEGIN [A-Z ]*PRIVATE KEY-----|aws_secret_access_key' $files 2>/dev/null || true)
[[ -n "$hits" ]] && { echo "Possible credentials:"; while read -r l; do report "$l"; done <<<"$hits"; }

# Custom denylist
if [[ -f .sensitive-terms ]]; then
  while IFS= read -r term; do
    [[ -z "$term" || "$term" == \#* ]] && continue
    hits=$(grep -n -i -F -- "$term" $files 2>/dev/null || true)
    [[ -n "$hits" ]] && { echo "Denylisted term '$term':"; while read -r l; do report "$l"; done <<<"$hits"; }
  done < .sensitive-terms
fi

# Commit identity about to be used
email=$(git config user.email || true)
if [[ -z "$email" ]]; then
  echo "git user.email is not set for this repo - set a personal address first:"
  echo "  git config user.email '<personal-email>'"
  fail=1
elif [[ -f .sensitive-terms ]]; then
  # Refuse a commit identity that contains a denylisted term (e.g. a work domain).
  while IFS= read -r term; do
    [[ -z "$term" || "$term" == \#* ]] && continue
    if grep -q -i -F -- "$term" <<<"$email"; then
      echo "git user.email '$email' contains denylisted term '$term' - use a personal address:"
      echo "  git config user.email '<personal-email>'"
      fail=1
    fi
  done < .sensitive-terms
fi

if [[ $fail -eq 0 ]]; then echo "check-sensitive: OK"; else echo "check-sensitive: FAILED"; fi
exit $fail
