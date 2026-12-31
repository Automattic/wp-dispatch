#!/bin/zsh
# Checks a deployed counter end to end, against its real database (MySQL on Spacefast), before any
# traffic goes to it. Run it against a throwaway test Space first, then the real one.
#
#   counter/tools/smoke.sh https://<space>.space.fast [--writes]
#
# Without --writes it only checks redirects and access (nothing is counted except as "bot", since
# curl's user agent counts as a bot). With --writes it also posts test batches under a random install
# ID and checks they were counted: use it on the throwaway Space, not the real one.
set -e
URL=${1:?usage: smoke.sh <url> [--writes]}
WRITES=false; [[ "$2" == "--writes" ]] && WRITES=true
TOKEN_FILE=~/.config/dispatch-counts/token
ok() { print "✓ $1" }
bad() { print "✗ $1" >&2; FAILED=1 }
FAILED=0
loc() { curl -sS -o /dev/null -w '%{http_code} %{redirect_url}' -A "${2:-curl/8}" "$URL$1" }

[[ "$(loc /download)" == "302 https://dispatchapp.space.fast/get/latest.zip" ]] && ok "/download redirects to /get/latest.zip" || bad "/download: $(loc /download)"
[[ "$(loc /update/0.7.0.zip 'Dispatch/0.7.0 Sparkle/2.10.0')" == "302 https://dispatchapp.space.fast/releases/Dispatch-0.7.0.zip" ]] && ok "/update/<v>.zip redirects to that zip" || bad "/update: $(loc /update/0.7.0.zip)"
[[ "$(loc /update/latest.zip)" == 404* ]] && ok "/update refuses a name that isn't a version" || bad "/update/latest.zip: $(loc /update/latest.zip)"

# Access: the page and the counts are private; the token reads counts and can't post.
for p in / /api/counts; do
  code=$(curl -sS -o /dev/null -w '%{http_code}' "$URL$p")
  [[ $code == 200 ]] && bad "$p is open to anyone" || ok "$p is private signed out ($code)"
done
if [[ -r $TOKEN_FILE ]]; then
  code=$(print -r -- "X-SF-Authorization: Bearer $(<$TOKEN_FILE)" | curl -sS -o /dev/null -w '%{http_code}' -H @- "$URL/api/counts")
  [[ $code == 200 ]] && ok "the token reads /api/counts" || bad "the token can't read /api/counts ($code)"
  code=$(print -r -- "X-SF-Authorization: Bearer $(<$TOKEN_FILE)" | curl -sS -o /dev/null -w '%{http_code}' -H @- "$URL/")
  [[ $code == 200 ]] && bad "the token opens the counts page too" || ok "the token opens only /api/counts ($code)"
else
  print "  (no token in $TOKEN_FILE: skipped the token checks)"
fi

code=$(curl -sS -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' -d '{"install":"x"}' "$URL/api/events")
[[ $code == 422 ]] && ok "/api/events refuses a bad batch" || bad "/api/events bad batch: $code"
code=$(curl -sS -o /dev/null -w '%{http_code}' "$URL/api/prune")
[[ $code == 204 ]] && ok "/api/prune runs" || bad "/api/prune: $code"

if $WRITES; then
  ID=$(openssl rand -hex 32)
  body() { print -r -- "{\"install\":\"$ID\",\"app\":\"0.0.1\",\"os\":15,\"events\":[{\"name\":\"post_liked\",\"n\":$1}]}" }
  # Two at once: both must count (atomic upserts on MySQL).
  curl -sS -o /dev/null -X POST -H 'content-type: application/json' -d "$(body 2)" "$URL/api/events" &
  curl -sS -o /dev/null -X POST -H 'content-type: application/json' -d "$(body 3)" "$URL/api/events" &
  wait
  if [[ -r $TOKEN_FILE ]]; then
    n=$(print -r -- "X-SF-Authorization: Bearer $(<$TOKEN_FILE)" | curl -sS -H @- "$URL/api/counts" \
      | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const e=JSON.parse(s).events.find(e=>e.event==="post_liked");console.log(e?e.today:0)})')
    (( n >= 5 )) && ok "two batches at once both counted ($n post_liked today)" || bad "concurrent batches: post_liked today is $n, expected at least 5"
  fi
fi

(( FAILED )) && { print "Something failed." >&2; exit 1 }
print "All good."
