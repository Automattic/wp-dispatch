#!/bin/zsh
# Checks a deployed counter end to end, against its real database (MySQL on Spacefast), before any
# traffic goes to it. Run it against a throwaway test Space first, then the real one.
#
#   counter/tools/smoke.sh https://<space>.space.fast [--writes] [--off]
#
# --off: the Space has COUNTS_OFF set. Batches are taken without a word (204, even a bad one) and, with
# --writes, nothing may move.
#
# Without --writes it counts nothing: redirects are checked with HEAD, which the counter never counts,
# so it's safe on the real Space. With --writes it also downloads as Sparkle and posts test batches
# under a random install ID, and checks the counts moved by exactly that much: only on the throwaway
# Space. Both need the read-only token in ~/.config/dispatch-counts/token.
set -e
URL=${1:?usage: smoke.sh <url> [--writes]}
WRITES=false; OFF=false
for a in "${@:2}"; do
  case $a in
    --writes) WRITES=true ;;
    --off) OFF=true ;;
    *) print "Unknown option $a" >&2; exit 2 ;;
  esac
done
TOKEN_FILE=~/.config/dispatch-counts/token
[[ -r $TOKEN_FILE ]] || { print "No token in $TOKEN_FILE: make the read-only token first." >&2; exit 1 }
FAILED=0
ok() { print "✓ $1" }
bad() { print "✗ $1" >&2; FAILED=1 }
# Spacefast reads a machine token from X-SF-Authorization. Passed on stdin so it never shows in ps.
authed() { print -r -- "X-SF-Authorization: Bearer $(<$TOKEN_FILE)" | curl -sS -H @- "$@" }
head302() { curl -sS -I -o /dev/null -w '%{http_code} %{redirect_url}' -A "${2:-Mozilla/5.0}" "$URL$1" }
counts() { authed "$URL/api/counts" }
num() { node -e "let s='';process.stdin.on('data',d=>s+=d).on('end',()=>{const c=JSON.parse(s);console.log(Number(($1))||0)})" }

# Redirects, uncounted.
[[ "$(head302 /download)" == "302 https://dispatchapp.space.fast/get/latest.zip" ]] && ok "/download redirects to /get/latest.zip" || bad "/download: $(head302 /download)"
[[ "$(head302 /update/0.7.0.zip)" == "302 https://dispatchapp.space.fast/releases/Dispatch-0.7.0.zip" ]] && ok "/update/<v>.zip redirects to that zip" || bad "/update: $(head302 /update/0.7.0.zip)"
[[ "$(head302 /update/latest.zip)" == 404* ]] && ok "/update refuses a name that isn't a version" || bad "/update/latest.zip: $(head302 /update/latest.zip)"

# Access: signed out, the page and the counts must be refused or sent to sign-in. A 500 isn't "private".
for p in / /api/counts; do
  code=$(curl -sS -o /dev/null -w '%{http_code}' "$URL$p")
  [[ $code == 401 || $code == 403 || $code == 302 || $code == 303 ]] && ok "$p is private signed out ($code)" || bad "$p signed out: $code"
done
code=$(authed -o /dev/null -w '%{http_code}' "$URL/api/counts")
[[ $code == 200 ]] && ok "the token reads /api/counts" || bad "the token can't read /api/counts ($code)"
code=$(authed -o /dev/null -w '%{http_code}' "$URL/")
[[ $code != 200 ]] && ok "the token doesn't open the counts page ($code)" || bad "the token opens the counts page too"

code=$(curl -sS -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' -d '{"install":"x"}' "$URL/api/events")
if $OFF; then
  [[ $code == 204 ]] && ok "/api/events takes a batch without a word while it's off" || bad "/api/events while off: $code"
else
  [[ $code == 422 ]] && ok "/api/events refuses a bad batch" || bad "/api/events bad batch: $code"
fi
code=$(curl -sS -o /dev/null -w '%{http_code}' "$URL/api/prune")
[[ $code == 204 ]] && ok "/api/prune runs" || bad "/api/prune: $code"

if $WRITES; then
  before=$(counts)
  liked0=$(print -r -- $before | num 'c.events.filter(e=>e.event==="post_liked").reduce((a,e)=>a+e.today,0)')
  upd0=$(print -r -- $before | num 'c.downloads.update.today')
  # One Sparkle update download.
  got=$(curl -sS -o /dev/null -w '%{http_code} %{redirect_url}' -A 'Dispatch/0.0.1 Sparkle/2.10.0' "$URL/update/0.7.0.zip")
  [[ $got == "302 https://dispatchapp.space.fast/releases/Dispatch-0.7.0.zip" ]] && ok "a Sparkle GET redirects to the zip" || bad "Sparkle GET: $got"
  # Two batches at once: both must count (atomic upserts on MySQL).
  ID=$(openssl rand -hex 32)
  body() { print -r -- "{\"install\":\"$ID\",\"app\":\"0.0.1\",\"os\":15,\"events\":[{\"name\":\"post_liked\",\"n\":$1}]}" }
  s1=$(mktemp); s2=$(mktemp)
  curl -sS -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' -d "$(body 2)" "$URL/api/events" > $s1 &
  curl -sS -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' -d "$(body 3)" "$URL/api/events" > $s2 &
  wait
  [[ "$(<$s1) $(<$s2)" == "204 204" ]] && ok "both batches were taken" || bad "batch answers: $(<$s1) $(<$s2)"
  rm -f $s1 $s2
  after=$(counts)
  liked1=$(print -r -- $after | num 'c.events.filter(e=>e.event==="post_liked").reduce((a,e)=>a+e.today,0)')
  upd1=$(print -r -- $after | num 'c.downloads.update.today')
  if $OFF; then
    (( liked1 == liked0 && upd1 == upd0 )) && ok "nothing was counted while it's off" || bad "counts moved while off: post_liked $(( liked1 - liked0 )), updates $(( upd1 - upd0 ))"
  else
    (( liked1 - liked0 == 5 )) && ok "two batches at once added exactly 5" || bad "post_liked moved by $(( liked1 - liked0 )), expected 5"
    (( upd1 - upd0 == 1 )) && ok "the Sparkle download counted as one update" || bad "updates moved by $(( upd1 - upd0 )), expected 1"
    print "  To check COUNTS_OFF: set it on the Space (sf env set COUNTS_OFF 1 --no-secret), run this again with --writes --off, then remove it."
  fi
fi

(( FAILED )) && { print "Something failed." >&2; exit 1 }
print "All good."
