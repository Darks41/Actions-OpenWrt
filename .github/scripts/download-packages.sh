#!/usr/bin/env bash
# Download every source package the build needs -- bounded, retried, visible.
#
# Why this exists: `make download` drives scripts/download.pl, which hands curl
# only `--connect-timeout 5 --retry 3 --location`. There is no transfer
# timeout, so a connection that completes the handshake and then stops sending
# data hangs forever, and the phase prints nothing while it waits. On
# 2026-11-20 the r4pro build spent 616 s in one silent gap that way: the step
# looked dead, produced no log lines, and each extra minute came out of the
# job's 360 minute ceiling. This wrapper fixes the three parts of that:
#
#   * bounds every transfer. download.pl appends $CURL_OPTIONS to the curl
#     command line and later options win, so --speed-time/--speed-limit apply.
#     A mirror below 32 KB/s for 30 s is aborted after at most 60 s of retries,
#     so a 22 KB/s CDN cannot consume a whole 20 minute slice while a healthy
#     mirror waits behind it. The git based download methods get
#     GIT_HTTP_LOW_SPEED_*.
#   * bounds the phase. make download runs in time slices under a total
#     budget, retried up to three times. The tree's mirror list is reordered
#     after measured runner speed, and its download.pl is patched to resume partial
#     .dl files with curl -C, so a retry continues instead of starting over;
#     the step fails with an explicit ::error:: only when the budget is gone.
#   * makes stalls visible. Every line is timestamped and a heartbeat prints
#     dl/ and tmp/dl sizes plus the number of live curl/git processes every
#     30 s, so the next stall names itself instead of costing an hour of
#     guesswork. The first attempt runs make with V=w (stderr passes through,
#     which is where download.pl prints "+ curl ..."); retries run V=s so the
#     full command trace is in the log when the first attempt did not finish.
#
# Knobs (all optional):
#   DOWNLOAD_DIR            source tree to download for   (openwrt)
#   DOWNLOAD_JOBS           make -j                        (8)
#   DOWNLOAD_BUDGET         total seconds for all attempts  (2400)
#   DOWNLOAD_ATTEMPT_LIMIT  ceiling for one attempt         (1200)
#   DOWNLOAD_ATTEMPTS       number of attempts              (3)
#   DOWNLOAD_HEARTBEAT      heartbeat period in seconds     (30)
set -uo pipefail

DIR=${DOWNLOAD_DIR:-openwrt}
JOBS=${DOWNLOAD_JOBS:-8}
BUDGET=${DOWNLOAD_BUDGET:-2400}
ATTEMPT_LIMIT=${DOWNLOAD_ATTEMPT_LIMIT:-1200}
ATTEMPTS=${DOWNLOAD_ATTEMPTS:-3}
HB=${DOWNLOAD_HEARTBEAT:-30}

now() { date -u +%H:%M:%S; }
log() { printf '%s %s\n' "$(now)" "$*"; }

# download.pl only reaches curl if the tree is new enough to read CURL_OPTIONS;
# an older tree ignores it silently, so say so instead of pretending.
export CURL_OPTIONS=${CURL_OPTIONS:---retry 5 --retry-delay 5 --retry-connrefused --retry-max-time 60 --speed-time 30 --speed-limit 32768}
export GIT_HTTP_LOW_SPEED_LIMIT=${GIT_HTTP_LOW_SPEED_LIMIT:-32768}
export GIT_HTTP_LOW_SPEED_TIME=${GIT_HTTP_LOW_SPEED_TIME:-30}
export GIT_TERMINAL_PROMPT=0

# Timestamp every line of the streamed output. perl is part of the build
# toolchain, so this needs no new package (the runner's awk is mawk, which has
# no strftime).
stamp_stream() {
  perl -pe 'BEGIN { $| = 1 } my @t = gmtime; $_ = sprintf("%02d:%02d:%02d %s", $t[2], $t[1], $t[0], $_)'
}

# The upstream mirror list puts China mirrors first. On a GitHub runner those
# are often an order of magnitude slower than the CDN, and a 148 MB kernel
# source at 56 KB/s cannot finish inside the step. Keep every mirror as a
# fallback, but try the CDN first. For OpenWrt sources the origin host
# (sources.openwrt.org) measured 65 KB/s in the same run where the CDN held
# 22 KB/s, so it goes before the CDN.
prefer_fast_mirrors() {
  local json=scripts/projectsmirrors.json out
  [[ -s $json ]] || return 0
  if out=$(python3 - "$json" <<'PY'
import json, sys
path = sys.argv[1]
order = {
    "KERNEL": [
        "https://cdn.kernel.org/pub",
        "https://mirrors.mit.edu/kernel",
        "https://www.mirrorservice.org/sites/ftp.kernel.org/pub/linux/kernel",
    ],
    "IMMORTALWRT": [
        "https://sources-cdn.immortalwrt.org",
        "https://sources.immortalwrt.org",
    ],
    "OPENWRT": [
        "https://sources.openwrt.org",
        "https://sources.cdn.openwrt.org",
    ],
}
try:
    data = json.load(open(path, encoding="utf-8"))
except Exception as exc:
    print(f"cannot parse {path}: {exc}")
    sys.exit(1)
if not isinstance(data, dict):
    print(f"{path} is not a JSON object")
    sys.exit(1)
parts = []
for key, mirrors in data.items():
    preferred = order.get(key.lstrip("@"))
    if not preferred or not isinstance(mirrors, list):
        continue
    mirrors.sort(key=lambda url: next(
        (i for i, prefix in enumerate(preferred) if url.startswith(prefix)),
        len(preferred),
    ))
    parts.append(f"{key}={mirrors[0] if mirrors else '-'}")
with open(path, "w", encoding="utf-8") as f:
    json.dump(data, f, indent="\t")
    f.write("\n")
print(" ".join(parts) or "no known project mirror lists")
PY
  ); then
    log "mirror priority: $out"
  else
    log "::warning::could not reorder mirrors; using the tree order: $out"
  fi
  return 0
}

# download.pl streams curl to stdout, so curl's `-C -` cannot know the offset.
# Patch the tree's copy to keep partial .dl files and pass the offset explicitly;
# the hash pipe must be seeded with the bytes already on disk. Anchors are
# checked before writing, so an unfamiliar future download.pl is left untouched.
enable_resume() {
  local pl=scripts/download.pl out
  [[ -f $pl ]] || return 0
  if out=$(python3 - "$pl" 2>&1 <<'PY'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
marker = "# CI_RESUME_PATCH"
if marker in text:
    print("already enabled")
    sys.exit(0)
replacements = [
    ("tool", "my $download_tool;\n",
     "my $download_tool;\nmy $resume_from = 0; # CI_RESUME_PATCH\n"),
    ("curl", "\t\t\tshellwords($ENV{CURL_OPTIONS} || ''),\n\t\t\t$url);",
     "\t\t\tshellwords($ENV{CURL_OPTIONS} || ''),\n\t\t\t$resume_from ? ('-C', $resume_from) : (),\n\t\t\t$url);"),
    ("else", "\t} else {\n\t\tif ($mirror =~ /a=snapshot/) {",
     "\t} else {\n\t\t$resume_from = 0;\n\t\tif ($download_tool eq \"curl\" && -s \"$target/$filename.dl\") {\n\t\t\t$resume_from = -s \"$target/$filename.dl\";\n\t\t}\n\t\tif ($mirror =~ /a=snapshot/) {"),
    ("open", "\t\topen OUTPUT, \"> $target/$filename.dl\" or die \"Cannot create file $target/$filename.dl: $!\\n\";",
     "\t\tmy $mode = $resume_from ? \">>\" : \">\";\n\t\topen OUTPUT, $mode, \"$target/$filename.dl\" or die \"Cannot create file $target/$filename.dl: $!\\n\";"),
    ("hash", "\t\t$hash_cmd and do {\n\t\t\topen MD5SUM, \"| $hash_cmd > '$target/$filename.hash'\" or die \"Cannot launch $hash_cmd.\\n\";\n\t\t};",
     "\t\t$hash_cmd and do {\n\t\t\topen MD5SUM, \"| $hash_cmd > '$target/$filename.hash'\" or die \"Cannot launch $hash_cmd.\\n\";\n\t\t};\n\t\tif ($resume_from && $hash_cmd) {\n\t\t\topen PREV, \"<\", \"$target/$filename.dl\" or die \"Cannot read partial download $target/$filename.dl: $!\\n\";\n\t\t\tbinmode PREV;\n\t\t\tmy $prevbuf;\n\t\t\twhile (read PREV, $prevbuf, 1048576) {\n\t\t\t\tprint MD5SUM $prevbuf;\n\t\t\t}\n\t\t\tclose PREV;\n\t\t}"),
    ("fail", "\t\tif ($? >> 8) {\n\t\t\tprint STDERR \"Download failed.\\n\";\n\t\t\tcleanup();\n\t\t\treturn;\n\t\t}",
     "\t\tif ($? >> 8) {\n\t\t\tprint STDERR \"Download failed.\\n\";\n\t\t\tif ($resume_from && $hash_cmd) {\n\t\t\t\tmy $sum = `cat \"$target/$filename.dl\" | $hash_cmd`;\n\t\t\t\tif ($sum =~ /^(\\w+)/ && $1 eq $file_hash) {\n\t\t\t\t\tunlink \"$target/$filename\";\n\t\t\t\t\tmove(\"$target/$filename.dl\", \"$target/$filename\");\n\t\t\t\t\tcleanup();\n\t\t\t\t\treturn;\n\t\t\t\t}\n\t\t\t}\n\t\t\treturn;\n\t\t}"),
]
for name, old, new in replacements:
    count = text.count(old)
    if count != 1:
        sys.exit(f"anchor {name} matched {count} times")
    text = text.replace(old, new)
open(path, "w", encoding="utf-8").write(text)
print("patched")
PY
  ); then
    log "download resume: $out"
  else
    log "::warning::download.pl resume patch skipped: $out"
  fi
  return 0
}

# git based download methods clone into tmp/dl and only move the finished
# tarball into dl/ at the end, so dl/ alone can look frozen while a clone is
# running; the staging size and the live process counts show that work.
staging_size() { [[ -d tmp/dl ]] && du -sh tmp/dl 2>/dev/null | cut -f1 || echo '-'; }
procs() { local n; n=$(pgrep -c -x "$1" 2>/dev/null) || n=0; echo "${n:-0}"; }

heartbeat() {
  local newest
  while sleep "$HB"; do
    newest=$(ls -t "$DL" 2>/dev/null | head -1)
    printf '%s [heartbeat] dl/ %s (%s files), staging %s, curl=%s git=%s, newest: %s\n' \
      "$(now)" "$(dl_size)" "$(dl_count)" "$(staging_size)" "$(procs curl)" "$(procs git)" "${newest:-none}"
  done
}

# dl/ does not exist until make creates it, so report "-" rather than "?".
dl_size() { [[ -d $DL ]] && du -sh "$DL" 2>/dev/null | cut -f1 || echo '-'; }
dl_count() { find "$DL" -type f 2>/dev/null | wc -l; }

# One bounded `make download` run. The download runs in its own session so the
# whole process group can be killed on timeout -- `timeout` would only signal
# make itself, leaving orphaned curl/git children writing into dl/ while the
# next attempt starts. Returns 124 when the slice expired.
run_slice() { # <seconds> [verbosity]
  local limit=$1 vopt=${2:-w} pid state deadline
  setsid bash -c "exec make download -j$JOBS V=$vopt" &
  pid=$!
  deadline=$(( $(date +%s) + limit ))
  while :; do
    kill -0 "$pid" 2>/dev/null || break
    state=$(sed -n 's/^[0-9]* (.*) \(.\).*/\1/p' "/proc/$pid/stat" 2>/dev/null)
    [[ $state == Z ]] && break
    if (( $(date +%s) >= deadline )); then
      log "slice reached ${limit}s; terminating the download process group"
      kill -TERM -- "-$pid" 2>/dev/null || true
      sleep 5
      kill -KILL -- "-$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null
      return 124
    fi
    sleep 2
  done
  wait "$pid"
}

# Stub files: download.pl creates a small empty placeholder for optional
# sources that are missing upstream. They are reported and then removed, as
# the step always did -- a 0 byte file in dl/ would otherwise be extracted.
drop_stubs() {
  find "$DL" -size -1024c -exec ls -l {} \; 2>/dev/null | stamp_stream
  find "$DL" -size -1024c -exec rm -f {} \; 2>/dev/null || true
}

[[ -d $DIR ]] || { log "::error::$DIR does not exist"; exit 1; }
cd "$DIR"
# From here on dl/ is relative to the tree we just entered.
DL=dl

log "curl: $CURL_OPTIONS"
log "git: low-speed-limit=$GIT_HTTP_LOW_SPEED_LIMIT low-speed-time=$GIT_HTTP_LOW_SPEED_TIME"
if ! grep -qs CURL_OPTIONS scripts/download.pl; then
  log "::warning::scripts/download.pl does not read CURL_OPTIONS; transfers are unbounded"
fi

log "make defconfig"
if ! make defconfig 2>&1 | stamp_stream; then
  rc=${PIPESTATUS[0]}
  log "::error::make defconfig failed (rc=$rc)"
  exit 1
fi

prefer_fast_mirrors
enable_resume

start=$(date +%s)
attempt=0
ok=0
heartbeat &
hb_pid=$!
trap 'kill "$hb_pid" 2>/dev/null || true' EXIT

while (( attempt < ATTEMPTS )); do
  attempt=$((attempt + 1))
  left=$((BUDGET - ($(date +%s) - start)))
  if (( left < 180 )); then
    log "no budget left for another attempt (${left}s)"
    break
  fi
  limit=$((left < ATTEMPT_LIMIT ? left : ATTEMPT_LIMIT))
  # Only stderr (where download.pl prints "+ curl ...") on the first attempt;
  # a retry means the first one did not finish, so keep the full trace.
  vopt=w
  (( attempt > 1 )) && vopt=s
  log "download attempt $attempt/$ATTEMPTS (slice ${limit}s, V=$vopt, budget left ${left}s, dl/ $(dl_size), $(dl_count) files)"
  run_slice "$limit" "$vopt" 2>&1 | stamp_stream
  rc=${PIPESTATUS[0]}
  if (( rc == 0 )); then
    ok=1
    break
  fi
  log "::warning::download attempt $attempt failed (rc=$rc, dl/ $(dl_size), $(dl_count) files)"
  # Placeholders left for optional sources would be retried as failures; drop
  # the stubs only, real partial files stay so the next attempt resumes.
  drop_stubs
done

kill "$hb_pid" 2>/dev/null || true
trap - EXIT

if (( ok == 0 )); then
  log "::error::make download failed after $attempt attempt(s) in $(( $(date +%s) - start ))s (dl/ $(dl_size), $(dl_count) files)"
  exit 1
fi

drop_stubs
log "download finished in $(( $(date +%s) - start ))s after $attempt attempt(s): dl/ $(dl_size), $(dl_count) files"
if [[ -n ${GITHUB_OUTPUT:-} ]]; then
  echo "status=success" >>"$GITHUB_OUTPUT"
fi
