# Body of tests/agent-secrets-functional.nix, which sets $default and $native
# (rendered activation scripts) and $activationPath.
# SPDX-License-Identifier: AGPL-3.0-only

# stdenv sets nullglob; without a match, `[ -e $pattern ]` would be true.
shopt -u nullglob

root="$PWD/agent-secrets"
keys="$root/keys"
logs="$root/all.log"
dir=out/agents
failures=0
case_name=setup
mkdir -p "$keys"
: > "$logs"

fail() {
  echo "FAIL [$case_name] $1" >&2
  failures=$((failures + 1))
}

ssh-keygen -q -t ed25519 -N "" -C test -f "$keys/ssh"
ssh-keygen -q -t ed25519 -N "" -C test -f "$keys/decoy"
age-keygen -pq -o "$keys/native" 2>/dev/null
age-keygen -o "$keys/second" 2>/dev/null
age-keygen -o "$keys/foreign" 2>/dev/null
SSH="$(cat "$keys/ssh.pub")"
NATIVE="$(age-keygen -y "$keys/native")"
SECOND="$(age-keygen -y "$keys/second")"
FOREIGN="$(age-keygen -y "$keys/foreign")"

# ── Helpers ───────────────────────────────────────────────────────────────

# seal FILE RECIPIENT VALUE — sealed/<FILE>.age holds NAME=secret-value-VALUE.
seal() {
  printf '%s=secret-value-%s\n' "${1##*/}" "$3" | age -r "$2" -o "sealed/$1.age"
}

# start NAME — a fresh home with both identities and four SSH-sealed files.
start() {
  case_name="$1"
  mkdir "$root/$case_name"
  cd "$root/$case_name"
  export HOME="$PWD/home"
  mkdir -p "$HOME/.ssh" sealed/shared sealed/host
  cp "$keys/ssh" "$HOME/.ssh/id_ed25519"
  cp "$keys/native" "$HOME/native.txt"
  seal_all "$SSH" old
}

seal_all() {
  seal shared/COLLIDE "$1" "shared-$2"
  seal shared/SHARED_ONLY "$1" "$2"
  seal host/COLLIDE "$1" "host-$2"
  seal host/HOST_ONLY "$1" "$2"
}

# activation SCRIPT — like Home Manager: one shell with errexit, nounset and
# its own EXIT trap. The later step reports what it sees of this one, and
# happens to use the same variable names for a folder of its own.
activation() {
  rm -rf umask-later outer-trap later
  mkdir -m 0700 later
  echo mine > later/file
  PATH="$activationPath" bash -c '
    [ ! -e no-stderr ] || exec 2>&-
    [ ! -e same-pid ] || mv out/agents/.staging.* "out/agents/.staging.$$"
    set -eu
    set -o pipefail
    [ ! -e earlier-step ] || . ./earlier-step
    trap "echo ran > outer-trap" EXIT
    . "$1"
    umask > umask-later
    STAGING="$PWD/later"
    DECRYPTED_DIR="$PWD/later"
  ' activation "$1" > log 2>&1
}

run() {
  local status=0
  activation "$1" || status=$?
  cat log >> "$logs"
  return "$status"
}

must_run() { run "$1" || { fail "activation failed:"; cat log >&2; }; }
must_fail() { if run "$1"; then fail "activation succeeded"; fi; }

says() { grep -qF -- "$1" log || { fail "log lacks: $1"; cat log >&2; }; }
says_not() { if grep -qF -- "$1" log; then fail "log has: $1"; fi; }

# holds NAME VALUE
holds() {
  [ "$(cat "$dir/$1.env" 2>/dev/null)" = "$1=secret-value-$2" ] || fail "$1 is not $2"
}

holds_all() {
  holds COLLIDE "host-$1"
  holds SHARED_ONLY "$1"
  holds HOST_ONLY "$1"
}

# Outside activation: directory 0500, exactly the declared files, all 0400.
locked() {
  [ "$(ls -A "$dir")" = "COLLIDE.env
HOST_ONLY.env
SHARED_ONLY.env" ] || fail "files: $(ls -A "$dir" | tr '\n' ' ')"
  [ "$(stat -c %a "$dir")" = 500 ] || fail "directory mode $(stat -c %a "$dir")"
  [ -z "$(find "$dir" -mindepth 1 ! \( -type f -perm 0400 \))" ] ||
    fail "unexpected: $(find "$dir" -mindepth 1 -printf '%P (%m) ')"
}

# Same files, not merely the same content: a rewritten file has a new inode.
snapshot() {
  stat -c '%a' "$dir"
  find "$dir" -mindepth 1 -printf '%P %m %i %T@\n' | sort
}
unchanged() { [ "$(snapshot)" = "$1" ] || fail "previous files or modes changed"; }

# ── Option empty: the behavior every existing consumer has ────────────────

start ssh-only
must_run "$default"
says "agent-secrets: using identity $HOME/.ssh/id_ed25519"
holds_all old
locked
[ "$(cat umask-later)" = "$(umask)" ] || fail "umask $(cat umask-later) reached the later steps"
[ -e outer-trap ] || fail "the EXIT trap of the activation shell was replaced"
[ -e later/file ] || fail "the folder of a later step was deleted"
[ "$(stat -c %a later 2>/dev/null)" = 700 ] || fail "the folder of a later step was locked"
chmod 0700 "$dir"
echo x > "$dir/ORPHAN.env"
seal_all "$SSH" new
must_run "$default"
says "removing orphan ORPHAN.env"
holds_all new
locked

# The first key of the list that exists, not the last one.
start first-ssh-key
cp "$keys/decoy" "$HOME/.ssh/id_rsa"
must_run "$default"
says "using identity $HOME/.ssh/id_ed25519"
says_not id_rsa
holds_all old
mv "$HOME/.ssh/id_ed25519" "$HOME/.ssh/id_rsa"
must_run "$default"
says "using identity $HOME/.ssh/id_rsa"
holds_all old

# A name that changes only its case. Where file names ignore case it is the
# same file, elsewhere the old one is an ordinary orphan.
start case-rename
must_run "$default"
chmod 0700 "$dir"
mv "$dir/HOST_ONLY.env" "$dir/moving"
mv "$dir/moving" "$dir/host_only.env"
chmod 0500 "$dir"
seal_all "$SSH" new
must_run "$default"
says "removing orphan host_only.env"
holds_all new
locked

# Shared and host names that differ only in case are two secrets. The run
# fails where they would share one file, and nowhere else.
start case-twins
must_run "$default"
sed 's/HOST_ONLY/shared_only/g' "$default" > twins
seal shared/SHARED_ONLY "$SSH" new
seal host/shared_only "$SSH" new
before="$(snapshot)"
if [ -e "$dir/shared_only.env" ]; then
  must_fail ./twins
  says "agent-secrets: ERROR — SHARED_ONLY and shared_only differ only in case"
  unchanged "$before"
  locked
else
  must_run ./twins
  holds SHARED_ONLY new
  holds shared_only new
fi

# Shell settings that an earlier step left behind.
start earlier-step
while read -r setting; do
  case_name="earlier-step: $setting"
  echo "$setting" > earlier-step
  seal_all "$SSH" "$setting"
  mkdir -p "$dir"
  chmod 0700 "$dir"
  mkdir -p "$dir/.staging.99999999" # no such process
  echo x > "$dir/ORPHAN.env"
  must_run "$default"
  holds_all "$setting"
  locked
done << 'END'
set -f
shopt -s failglob
GLOBIGNORE='*'
shopt -s nullglob dotglob nocaseglob nocasematch extglob
IFS=eo/.
set -aC
set -o posix
END

# The check of retired directories only warns, whatever it finds.
start retired-directory
mkdir -m 0000 retired
must_run "$default"
[ "$(grep -c WARNING log)" = 1 ] || fail "not exactly one warning"
says "WARNING — cannot check retired secrets dir for plaintext .env files: retired"
holds_all old
locked
chmod 0700 retired
echo x > retired/OLD.env
must_run "$default"
says "WARNING — 1 plaintext .env file(s) remain in retired secrets dir: retired"
[ -e retired/OLD.env ] || fail "a retired file was deleted"

# ── Native identities ─────────────────────────────────────────────────────

start native-missing
rm "$HOME/native.txt"
must_run "$native"
says_not WARNING
says_not native.txt
holds_all old
locked

start unset-variable
cp "$keys/decoy" "$HOME/.ssh/decoy"
cp "$keys/foreign" "$HOME/decoy.txt"
must_run "$native"
says_not decoy
holds_all old
locked

start native-next-to-ssh
seal host/HOST_ONLY "$NATIVE" new
must_run "$native"
says "using identity $HOME/.ssh/id_ed25519"
says "using identity $HOME/native.txt"
holds HOST_ONLY new
holds SHARED_ONLY old
holds COLLIDE host-old
locked

for files in two one; do
  start "native-two-identities-in-$files"
  if [ "$files" = two ]; then
    cp "$keys/second" "$HOME/second.txt"
  else
    cat "$keys/second" >> "$HOME/native.txt"
  fi
  seal host/HOST_ONLY "$NATIVE" new
  seal shared/SHARED_ONLY "$SECOND" new
  must_run "$native"
  says_not WARNING
  holds HOST_ONLY new
  holds SHARED_ONLY new
  holds COLLIDE host-old
  locked
done

start native-only
rm "$HOME/.ssh/id_ed25519"
seal_all "$NATIVE" new
must_run "$native"
holds_all new
locked

# A broken SSH key must not lock out the secrets that no longer need it.
start native-next-to-broken-ssh
head -n 3 "$keys/ssh" > "$HOME/.ssh/id_ed25519"
seal_all "$NATIVE" new
must_run "$native"
says "WARNING — skipped, not a usable SSH key: $HOME/.ssh/id_ed25519"
says_not "using identity $HOME/.ssh/id_ed25519"
holds_all new
locked
seal host/HOST_ONLY "$SSH" newer
before="$(snapshot)"
must_fail "$native"
says "WARNING — skipped, not a usable SSH key: $HOME/.ssh/id_ed25519"
says "cannot decrypt HOST_ONLY; the previous files in $dir are unchanged"
unchanged "$before"
locked

# Three malformed files. age-keygen prints them here, see the .nix file.
start native-malformed
secret="$(grep -v '^#' "$keys/native")"
malformed() {
  case "$1" in
    checksum) echo "${secret%????}QQQQ" ;;
    unknown-type) echo "X$secret" ;;
    empty) : ;;
  esac > "$HOME/native.txt"
}
for kind in checksum unknown-type empty; do
  case_name="native-malformed $kind"
  malformed "$kind"
  seal_all "$SSH" "$kind"
  must_run "$native"
  says "WARNING — skipped, not a usable age identity: $HOME/native.txt"
  says_not "using identity $HOME/native.txt"
  holds_all "$kind"
  locked
done
# Now one secret needs exactly that identity.
seal_all "$SSH" new
seal host/HOST_ONLY "$NATIVE" new
for kind in checksum unknown-type empty; do
  case_name="native-malformed-but-needed $kind"
  malformed "$kind"
  before="$(snapshot)"
  must_fail "$native"
  says "WARNING — skipped, not a usable age identity: $HOME/native.txt"
  says "cannot decrypt HOST_ONLY; the previous files in $dir are unchanged"
  unchanged "$before"
  locked
done

# ── Failed runs ───────────────────────────────────────────────────────────

start no-identity
must_run "$default"
rm "$HOME/.ssh/id_ed25519" "$HOME/native.txt"
seal_all "$SSH" new
before="$(snapshot; stat -c %y "$dir")"
must_fail "$default"
says "agent-secrets: ERROR — no SSH identity found among:"
says_not native
must_fail "$native"
says "agent-secrets: ERROR — no SSH identity found among:"
says "  - $HOME/.ssh/id_ed25519"
says "  and no usable native age identity among:"
says "  - $HOME/native.txt"
says '  - $HOME/$UNSET_VARIABLE/decoy.txt'
[ "$(snapshot; stat -c %y "$dir")" = "$before" ] || fail "something was touched"
chmod 0700 "$dir"
rm -r out
must_fail "$native"
[ ! -e out ] || fail "the directory was created"

# Every other secret is new, but one cannot be opened: none is replaced.
start one-unopenable
must_run "$default"
seal_all "$SSH" new
seal host/HOST_ONLY "$FOREIGN" new
before="$(snapshot)"
for script in "$default" "$native"; do
  must_fail "$script"
  says "agent-secrets: ERROR — cannot decrypt HOST_ONLY; the previous files in $dir are unchanged"
  unchanged "$before"
  holds_all old
  locked
done
chmod 0700 "$dir"
echo x > "$dir/ORPHAN.env"
chmod 0500 "$dir"
before="$(snapshot)"
must_fail "$default"
unchanged "$before"

start malformed-ssh-key
must_run "$default"
head -n 3 "$keys/ssh" > "$HOME/.ssh/id_ed25519"
before="$(snapshot)"
must_fail "$default"
says "cannot decrypt COLLIDE"
unchanged "$before"
locked

# Something the module cannot replace. The message must not claim that
# nothing changed.
start target-blocked
mkdir -p "$dir/HOST_ONLY.env/x"
must_fail "$default"
says "agent-secrets: ERROR — cannot replace HOST_ONLY.env; other files may already be new"
says_not unchanged
holds COLLIDE host-old
[ "$(stat -c %a "$dir")" = 500 ] || fail "directory left open"
[ -z "$(find "$dir" -name '.staging*')" ] || fail "staging left behind"
chmod 0700 "$dir"

# An orphan that cannot be deleted stops the run before any file is replaced.
start orphan-blocked
must_run "$default"
chmod 0700 "$dir"
mkdir "$dir/ORPHAN.env"
chmod 0500 "$dir"
seal_all "$SSH" new
before="$(snapshot)"
must_fail "$default"
says ORPHAN.env
unchanged "$before"

if [ -x /usr/bin/chflags ]; then
  start immutable-target
  must_run "$default"
  chmod 0700 "$dir"
  cp "$dir/HOST_ONLY.env" "$dir/ORPHAN.env"
  chmod 0500 "$dir"
  /usr/bin/chflags uchg "$dir/HOST_ONLY.env" "$dir/ORPHAN.env"
  seal_all "$SSH" new
  must_run "$default"
  holds_all new
  locked
  chmod 0700 "$dir"
  /usr/bin/chflags -R nouchg "$dir"
else
  echo "skipped: immutable-target (no /usr/bin/chflags)"
fi

# ── Interrupted and overlapping runs ──────────────────────────────────────

# hold — start an activation ($pid) that waits for its last secret, a FIFO,
# with the others already decrypted in staging.
hold() {
  rm -f sealed/host/HOST_ONLY.age
  mkfifo sealed/host/HOST_ONLY.age
  set -m
  activation "$default" &
  pid=$!
  set +m
  for _ in $(seq 300); do
    [ -e "$dir"/.staging*/HOST_ONLY.env ] && break
    sleep 0.1
  done
}

staging() {
  find "$dir"/.staging* -printf '%f %m %s\n' 2>/dev/null | sed -E 's/^(\.staging)[.0-9]*/\1/' | sort || true
}

# hold_and_signal SIGNAL — stop the whole held activation.
hold_and_signal() {
  hold
  modes="$(staging)"
  kill -s "$1" -- "-$pid"
  wait "$pid" 2>/dev/null || true
  # The step itself runs further down in that process group and may still be
  # cleaning up.
  for _ in $(seq 300); do
    kill -0 -- "-$pid" 2>/dev/null || break
    sleep 0.1
  done
  cat log >> "$logs"
  rm sealed/host/HOST_ONLY.age
}

for signal in TERM INT HUP KILL; do
  start "signal-$signal"
  must_run "$default"
  seal_all "$SSH" new
  before="$(snapshot)"
  hold_and_signal "$signal"
  # Plaintext is in there now: the folder is 0700 and every file 0400.
  grep -q '^SHARED_ONLY.env 400 [1-9]' <<< "$modes" || fail "no plaintext was held: $modes"
  [ "$(cut -d' ' -f1,2 <<< "$modes")" = ".staging 700
COLLIDE.env 400
HOST_ONLY.env 400
SHARED_ONLY.env 400" ] || fail "staging modes: $modes"
  if [ "$signal" != KILL ]; then
    unchanged "$before"
    locked
  fi
done

# The killed run could not clean up. Any later run does, even one that stops
# for want of an identity or even earlier, and even when the directory is
# locked.
[ -e "$dir"/.staging.*/SHARED_ONLY.env ] || fail "nothing was left to clean up"
holds_all old
cp -a "$dir"/.staging.* kept
chmod 0500 "$dir"
rm "$HOME/.ssh/id_ed25519"
must_fail "$default"
unchanged "$before"
locked
cp "$keys/ssh" "$HOME/.ssh/id_ed25519"
chmod 0700 "$dir"
cp -a kept "$dir/.staging.kept"
# The first warning cannot be printed: the earliest possible failure.
mkdir -m 0000 retired
touch no-stderr
must_fail "$default"
unchanged "$before"
locked
rmdir retired
rm no-stderr
# The process id can come back, even as the one of this very run.
chmod 0700 "$dir"
cp -a kept "$dir/.staging.kept"
touch same-pid
seal_all "$SSH" new
must_run "$default"
holds_all new
locked

# A leftover that cannot be removed (its subfolder is read-only). That must
# neither stop the run nor leave the directory open, not even if the warning
# cannot be printed.
start leftover-stays
must_run "$default"
chmod 0700 "$dir"
mkdir -p "$dir/.staging.kept/sub"
echo x > "$dir/.staging.kept/sub/file"
chmod 0500 "$dir/.staging.kept/sub"
seal_all "$SSH" new
must_run "$default"
says "WARNING — cannot remove the plaintext a killed run left in $dir/.staging.kept"
holds_all new
[ "$(stat -c %a "$dir")" = 500 ] || fail "directory left open"
touch no-stderr
must_fail "$default"
[ "$(stat -c %a "$dir")" = 500 ] || fail "directory left open without stderr"
rm no-stderr
chmod 0700 "$dir/.staging.kept/sub"
must_run "$default"
says_not WARNING
locked

# A second activation completes while the first one still decrypts. Then the
# first one goes on: it either wins as the later run, or fails.
for end in completes fails; do
  start "overlap-first-$end"
  must_run "$default"
  seal_all "$SSH" new
  mv sealed/host/HOST_ONLY.age last.age
  [ "$end" = completes ] || echo junk > last.age
  hold
  before="$(staging)"
  mkdir -p other/sealed/shared other/sealed/host
  cd other
  ln -s ../out out
  seal_all "$SSH" newer
  must_run "$default"
  holds_all newer
  [ "$(stat -c %a "$dir")" = 500 ] || fail "directory left open"
  cd ..
  [ "$(staging)" = "$before" ] || fail "the folder of the running activation was touched"
  timeout 30 bash -c 'cat last.age > sealed/host/HOST_ONLY.age' || fail "the first activation is gone"
  status=0
  wait "$pid" || status=$?
  cat log >> "$logs"
  if [ "$end" = completes ]; then
    [ "$status" = 0 ] || { fail "the first activation failed:"; cat log >&2; }
    holds_all new
  else
    [ "$status" != 0 ] || fail "the first activation succeeded"
    says "cannot decrypt HOST_ONLY"
    holds_all newer
  fi
  locked
done

# ── No output of any run holds key material or plaintext ──────────────────

case_name=output
# Pieces of every key line, so that a partial or quoted line is found too.
{
  grep -hv -e '^#' -e '^-----' "$keys/native" "$keys/second" "$keys/foreign" "$keys/ssh" "$keys/decoy"
  printf '%s\n' "$NATIVE" "$SECOND" "$FOREIGN" "$(cut -d' ' -f2 "$keys/ssh.pub")"
} | fold -w 20 | grep -E '.{12}' > patterns
echo secret-value- >> patterns
for sample in "$keys/native" "$keys/ssh" "$keys/ssh.pub" "$dir/HOST_ONLY.env"; do
  grep -qFf patterns "$sample" || fail "the search does not recognize ${sample##*/}"
done
[ "$(grep -c 'using identity' "$logs")" -gt 10 ] || fail "the collected log is incomplete"
if grep -qFf patterns "$logs"; then
  fail "key material or a secret value was printed ($(grep -cFf patterns "$logs") lines)"
fi

cd "$root"
chmod -R u+rwX "$root"
[ "$failures" = 0 ] || { echo "agent-secrets functional tests: $failures failed" >&2; exit 1; }
echo "agent-secrets functional tests: ok"
