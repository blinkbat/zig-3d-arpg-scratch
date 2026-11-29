#!/bin/sh
# Runs from the checkout root through Git's shell, including on Windows.
exec </dev/null >/dev/null 2>&1
export GIT_TERMINAL_PROMPT=0 GCM_INTERACTIVE=never
asset=src/assets/looks.json
git ls-files --error-unmatch -- "$asset" >/dev/null || exit 2
branch=$(git symbolic-ref --quiet --short HEAD) || exit 2
git diff --quiet HEAD -- "$asset"
case $? in
    0) ;;
    1) git commit --only -m "Save model editor changes" -- "$asset" || exit 2 ;;
    *) exit 2 ;;
esac

remote=$(git config --get "branch.$branch.remote") || exit 3
target=$(git config --get "branch.$branch.merge") || exit 3
head=$(git rev-parse --verify "refs/heads/$branch") || exit 2
# Saving models should never publish other pending development commits.
other=$(git rev-list -1 "$branch@{upstream}..$head" -- . ":(exclude)$asset") || exit 3
[ -z "$other" ] || exit 4
git -c push.followTags=false -c credential.interactive=never push "$remote" "$head:$target" || exit 3
