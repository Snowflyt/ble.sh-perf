#!/usr/bin/env bash
# Usage: bash --noprofile --norc test/benchmark/long-command.sh BASELINE_BLE_SH CANDIDATE_BLE_SH
# Runs in a disposable home with no shell or ble.sh configuration.

if [[ $1 == --worker ]]; then
  source "$2" --lib || exit 1
  ble-import lib/core-syntax
  cd "$3" || exit 1

  if [[ $4 == check ]]; then
    for mode in default disabled zero; do
      case $mode in
        default) bleopt highlight_filename=1 highlight_eval_word_limit=200 ;;
        disabled) bleopt highlight_filename= ;;
        zero) bleopt highlight_filename=1 highlight_eval_word_limit=0 ;;
      esac
      for text in \
        'echo file dir symlink broken executable . .. not-found _x -x 123' \
        'echo --flag=file file.txt ./file dir/file /dev/null' \
        'echo "$HOME" $USER ${USER} ~ /tmp' \
        'echo "a b" a\ b "日本語" café' \
        'echo a* [a-z] {a,b}' \
        'echo foo:bar foo,bar https://example.com' \
        'echo >file <not-found' \
        'echo `foo` $(bar) ${foo:-bar}' \
        'if true; then echo foo; fi' \
        'echo "unfinished' \
        $'echo abc\n\tdef\177\001' \
        'echo'; do
        ble/syntax/highlight "$text" bash
        printf '%s\0%s\0%s\0' "$mode" "$text" "$ret"
      done
      printf -v payload '%500s' ''; payload=${payload// /x}
      for text in \
        "echo '$payload'" \
        "echo '$payload' abc" \
        "echo '$payload' abXc" \
        "echo '$payload' café" \
        "echo '日本語$payload'" \
        "echo '$payload" \
        "echo $payload"; do
        ble/syntax/highlight "$text" bash perf_cache
        printf '%s\0%s\0%s\0' "$mode-incremental" "$text" "$ret"
      done
      builtin unset perf_cache_INITIALIZED
    done
    exit 0
  fi

  TIMEFORMAT='%3R'
  for n in 1000 5000; do
    printf -v payload '%*s' "$n" ''; payload=${payload// /x}
    for kind in literal words unique; do
      case $kind in
        literal) text="echo '$payload'" ;;
        words) text="echo ${payload//xxxxx/word }" ;;
        unique) text=echo; for ((j=0;j<n/5;j++)); do text="$text w$j"; done ;;
      esac
      for ((sample=0;sample<3;sample++)); do
        printf '%s\t%s\t%s\t' "$kind" "${#text}" "$sample"
        { time ble/syntax/highlight "$text" bash; } 2>&1
      done
    done
  done
  exit 0
fi

if (($# != 2)); then
  printf 'Usage: %s BASELINE_BLE_SH CANDIDATE_BLE_SH\n' "$0" >&2
  exit 2
fi
set -e
script=$(cd "$(dirname "$0")" && pwd -P)/$(basename "$0")
baseline=$(cd "$(dirname "$1")" && pwd -P)/$(basename "$1")
candidate=$(cd "$(dirname "$2")" && pwd -P)/$(basename "$2")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/blesh-perf.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch"/{home,config,data,run,tmp,fixtures,baseline,candidate}
chmod 700 "$scratch/run"
touch "$scratch/fixtures/file" "$scratch/fixtures/file.txt" "$scratch/fixtures/executable"
chmod +x "$scratch/fixtures/executable"
mkdir "$scratch/fixtures/dir"
ln -s file "$scratch/fixtures/symlink"
ln -s missing "$scratch/fixtures/broken"

run() {
  env -i PATH="$PATH" USER="$(id -un)" HOME="$scratch/home" \
    XDG_CACHE_HOME="$scratch/$1" XDG_CONFIG_HOME="$scratch/config" \
    XDG_DATA_HOME="$scratch/data" XDG_RUNTIME_DIR="$scratch/run" \
    TMPDIR="$scratch/tmp" LANG="${LANG:-C}" TERM=xterm-256color \
    "$BASH" --noprofile --norc "$script" --worker "$2" "$scratch/fixtures" "$3"
}

printf 'Bash %s, awk %s\n' "$BASH_VERSION" "$(command -v awk)"
run baseline "$baseline" check > "$scratch/ref"
run candidate "$candidate" check > "$scratch/got"
cmp "$scratch/ref" "$scratch/got"
printf 'PASS: byte-identical highlighted output\n'
for version in baseline candidate; do
  case $version in baseline) build=$baseline;; candidate) build=$candidate;; esac
  printf '\n%s\ncase\tchars\tsample\tseconds\n' "$version"
  run "$version" "$build" bench
done
