#!/usr/bin/env bash
# Usage: bash --noprofile --norc test/benchmark/long-command.sh BASELINE_BLE_SH CANDIDATE_BLE_SH [--check-only]
# Runs in a disposable home with no shell or ble.sh configuration.

if [[ $1 == --worker ]]; then
  source "$2" --lib || exit 1
  ble-import lib/core-syntax
  cd "$3" || exit 1

  function update-line {
    local text=$1 beg=$2 end=$3 end0=$4 x=0 y=0
    ble/textmap#update-dirty-range "$beg" "$end" "$end0"
    COLUMNS=${5:-80} ble/textmap#update "$text" "${6-}"
    ble/syntax/parse "$text" '' "$beg" "$end" "$end0"
    local HIGHLIGHT_BUFF HIGHLIGHT_UMIN HIGHLIGHT_UMAX
    ble/highlight/layer/update "$text" '' "$beg" "$end" "$end0"
    IFS= builtin eval 'ret="${'"$HIGHLIGHT_BUFF"'[*]}"'
  }

  # Missing and empty records are equivalent in the sparse parser/color tables.
  function dump-nonempty {
    local name=$1 index value
    builtin eval '
      for index in "${!'$1'[@]}"; do
        value=${'$1'[index]}
        [[ $value ]] && printf "%s %s %q\n" "$name" "$index" "$value"
      done'
    return 0
  }

  if [[ $4 == check ]]; then
    # The single-result and full-result calls share the same cache.
    (
      shopt -s nullglob
      for word in literal 'file*' 'missing-*' '""' '"space file"' 'a{b,c}' 'x\ y'; do
        for mode in full single full single; do
          ret=() count=
          opts=cached:count
          [[ $mode == single ]] && opts=$opts:single
          ble/syntax:bash/simple-word/eval "$word" "$opts"
          printf '%s %s %s %s\0' "$word" "$mode" "$?" "$count"
          printf '<%q>' "${ret[@]}"
          printf '\0'
        done
      done
    )
    for mode in default disabled zero; do
      ble/syntax:bash/simple-word/eval/.cache-clear
      case $mode in
        default) bleopt highlight_filename=1 highlight_eval_word_limit=200 ;;
        disabled) bleopt highlight_filename= ;;
        zero) bleopt highlight_filename=1 highlight_eval_word_limit=0 ;;
      esac
      for text in \
        'echo file dir symlink broken executable . .. not-found _x -x 123' \
        'echo --flag=file file.txt ./file dir/file /dev/null' \
        $'echo alpha\tbeta gamma --flag=foo foo+bar 123>file' \
        'echo $(echo aa bb) cc dd' \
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
    for text in 'foo a $(bar b c) d; echo e f' 'if true; then echo a b; fi' \
      'x=a foo b >file c' 'foo a | bar b c' 'echo $(echo $(echo x) y) z' \
      'for x in a b; do echo $x; done' 'foo ${a:-b} $(c d) e' \
      'echo $(foo a b' 'f() { echo a; }; f b c' 'declare a=1 b=2' \
      'echo a <(bar b c) d' 'case x in a) echo b c;; esac'; do
      ble/syntax/initialize-vars
      ble/syntax/parse "$text" ''
      for j in "${!_ble_syntax_tree[@]}"; do
        [[ ${_ble_syntax_tree[j]} ]] || continue
        ble/string#split-words fields "${_ble_syntax_tree[j]}"
        for ((k=0;k<${#fields[@]};k+=_ble_syntax_TREE_WIDTH)); do
          if ble/syntax:bash/extract-command-by-noderef "$((j+1)):$k" treeinfo; then
            declare -p comp_words tree_words comp_line comp_point comp_cword
          fi
        done
      done
    done

    # Extraction must also work without treeinfo and with globbing disabled.
    (
      set -f
      ble/syntax/initialize-vars
      text='echo $(echo inner word) outer'
      ble/syntax/parse "$text" ''
      for j in "${!_ble_syntax_tree[@]}"; do
        [[ ${_ble_syntax_tree[j]} ]] || continue
        if ble/syntax:bash/extract-command-by-noderef "$((j+1)):0"; then
          declare -p comp_words tree_words comp_line comp_point comp_cword
        fi
        [[ $- == *f* ]] || exit 1
      done
    )

    # Custom chroma receives the same command and cursor context, even when
    # invoked via an alias or an executable path.
    (
      shopt -s expand_aliases
      alias perf-alias='perf-command --from-alias'
      function ble/cmdinfo/cmd:perf-command/chroma {
        declare -p comp_words tree_words comp_line comp_point comp_cword
      }
      for text in 'perf-command one two' 'perf-alias one two' \
        './perf-command one "two words"' 'echo $(perf-command nested)' \
        'declare -a items' 'echo -- -x' 'echo --flag=file -x' \
        'echo "$HOME" --file=./file' 'echo -n file'; do
        ble/syntax/highlight "$text" bash
        printf '%s\0%s\0' "$text" "$ret"
      done
    )

    # Compare the entire parser state after edits, not only the visible color.
    printf -v payload '%100s' ''
    words=${payload// /word }
    payload=${payload// /x}
    for text in "echo $words" "echo $words tail" "echo $words; echo $words" \
      "echo $words | cat $words" "echo $words >foo $words" \
      "echo $words \$(echo nested) $words" "echo '$payload' $words" \
      "echo $words'quoted'" "echo $words\"unfinished" "echo $words café"; do
      for edit in insert replace delete; do
        case $edit in
          insert) pos=6 replacement=X remove=0 ;;
          replace) pos=19 replacement=Y remove=1 ;;
          delete) pos=150 replacement= remove=1 ;;
        esac
        ble/syntax/initialize-vars
        ble/syntax/parse "$text" ''
        changed=${text:0:pos}$replacement${text:pos+remove}
        ble/syntax/parse "$changed" '' "$pos" "$((pos+${#replacement}))" "$((pos+remove))"
        for name in stat tree nest attr; do dump-nonempty "_ble_syntax_$name"; done
        declare -p \
          _ble_syntax_word_umin _ble_syntax_word_umax _ble_syntax_vanishing_word_umin \
          _ble_syntax_vanishing_word_umax _ble_syntax_attr_umin _ble_syntax_attr_umax
      done
    done

    # Literal argument and whitespace fusion must preserve every checkpoint.
    for text in $'echo one  two\tthree ' $'echo one \t\n echo two' \
      $'echo one  \\\n two' 'echo $(echo one two) three four' \
      $'cat <<EOF\nhello\nEOF\necho one  two' 'echo one  123>file'; do
      for ((pos=5;pos<${#text};pos+=3)); do
        ble/syntax/initialize-vars
        ble/syntax/parse "$text" ''
        for name in stat tree nest attr; do dump-nonempty "_ble_syntax_$name"; done
        changed=${text:0:pos}$' \t'${text:pos+1}
        ble/syntax/parse "$changed" '' "$pos" "$((pos+2))" "$((pos+1))"
        for name in stat tree nest attr; do dump-nonempty "_ble_syntax_$name"; done
        ble/syntax/parse "$text" '' "$pos" "$((pos+1))" "$((pos+2))"
        for name in stat tree nest attr; do dump-nonempty "_ble_syntax_$name"; done
      done
    done

    # histdb also uses the range enumerator, including already colored words.
    (
      function collect-word {
        [[ $wtype && ! ${wtype//[0-9]} ]] &&
          ble/array#push collected_words "${_ble_syntax_text:wbeg:wlen}"
      }
      ble/syntax/initialize-vars
      text='echo file $(echo dir) three'
      update-line "$text" 0 "${#text}" 0
      collected_words=()
      ble/syntax/tree-enumerate-in-range 0 "${#text}" collect-word
      declare -p collected_words
    )

    # Truecolor flags are wider than the integer precision of ordinary AWK.
    # Use adjacent colors differing only in the bold bit.
    (
      ble-color-setface syntax_quoted 'fg=#123456,bg=#abcdef'
      ble-color-setface syntax_quotation 'fg=#123456,bg=#abcdef,bold'
      ble-color-setface syntax_error 'fg=#abcdef,bg=#123456'
      printf -v payload '%1000s' ''; payload=${payload// /x}
      for text in "echo '$payload'" "echo '$payload" "echo '$payload' 中文 \"$payload\"" \
        "echo ${payload//xxxxx/file }" $'echo \t中文\n'"$payload"; do (
        ble/syntax/initialize-vars
        update-line "$text" 0 "${#text}" 0
        printf '%s\0' "$ret"
        declare -p _ble_highlight_layer_syntax1_table _ble_highlight_layer_syntax_buff
        dump-nonempty _ble_highlight_layer_syntax2_table
        dump-nonempty _ble_highlight_layer_syntax3_table
        new=${text:0:350}Z${text:350}
        update-line "$new" 350 351 350
        printf '%s\0' "$ret"
        declare -p _ble_highlight_layer_syntax1_table _ble_highlight_layer_syntax_buff
        dump-nonempty _ble_highlight_layer_syntax2_table
        dump-nonempty _ble_highlight_layer_syntax3_table
        update-line "$text" 350 350 351
        printf '%s\0' "$ret"
        declare -p _ble_highlight_layer_syntax1_table _ble_highlight_layer_syntax_buff
        dump-nonempty _ble_highlight_layer_syntax2_table
        dump-nonempty _ble_highlight_layer_syntax3_table
      ); done
    )

    for cols in 5 80; do
      for opts in '' relative; do (
        ble/syntax/initialize-vars
        old=
        for text in 'abc def' $'abc\n\tdef\177\001' '中文 hello 世界' \
          'ábc 日本語' '😀 ascii 👩‍💻 emoji' 'abcdefghijklmnopqrstuvwxyz' ''; do
          update-line "$text" 0 "${#text}" "${#old}" "$cols" "$opts"
          printf '%s\0' "$ret"
          declare -p _ble_textmap_pos _ble_textmap_glyph _ble_textmap_ichg
          old=$text
        done
        printf -v text '%500s' ''; text=${text// /x}
        update-line "$text" 0 "${#text}" 0 "$cols" "$opts"
        new=${text:0:250}a${text:250}
        update-line "$new" 250 251 250 "$cols" "$opts"
        printf '%s\0' "$ret"
        declare -p _ble_textmap_pos _ble_textmap_glyph _ble_textmap_ichg

        # Grow, replace, and shrink the tail, including grapheme extensions.
        old=$new
        for suffix in 'a b' $'\t\n' '中文' '👩‍💻' $'\u0301' '' ' '; do
          n=${#old}
          new=$old$suffix
          update-line "$new" "$n" "${#new}" "$n" "$cols" "$opts"
          printf '%s\0' "$ret"
          declare -p _ble_textmap_pos _ble_textmap_glyph _ble_textmap_ichg
          declare -p _ble_highlight_layer_plain_buff
          new=${new:0:n-1}xy
          update-line "$new" "$((n-1))" "${#new}" "$((n+${#suffix}))" "$cols" "$opts"
          printf '%s\0' "$ret"
          declare -p _ble_textmap_pos _ble_textmap_glyph _ble_textmap_ichg
          declare -p _ble_highlight_layer_plain_buff
          update-line "$old" "$((n-1))" "$n" "${#new}" "$cols" "$opts"
          printf '%s\0' "$ret"
          declare -p _ble_textmap_pos _ble_textmap_glyph _ble_textmap_ichg
          declare -p _ble_highlight_layer_plain_buff
        done
      ); done
    done
    exit 0
  fi

  TIMEFORMAT='%3R'
  if [[ $4 == live ]]; then
    for kind in literal words unique files; do (
      printf -v payload '%5000s' ''; payload=${payload// /x}
      case $kind in
        literal) text="echo '$payload'" ;;
        words) text="echo ${payload//xxxxx/word }" ;;
        files) text="echo ${payload//xxxxx/file }" ;;
        unique) text=echo; for ((j=0;j<1000;j++)); do text="$text w$j"; done ;;
      esac
      printf 'paste-%s\t%s\t0\t' "$kind" "${#text}"
      { time update-line "$text" 0 "${#text}" 0; } 2>&1
      for pos in "$(( ${#text}/2 ))" "${#text}"; do
        changed=${text:0:pos}X${text:pos}
        for ((sample=0;sample<3;sample++)); do
          printf 'edit-%s-at-%s\t%s\t%s\t' "$kind" "$pos" "${#text}" "$sample"
          { time update-line "$changed" "$pos" "$((pos+1))" "$pos"; } 2>&1
          update-line "$text" "$pos" "$pos" "$((pos+1))"
        done
      done
    ); done
    exit 0
  fi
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
      if [[ $kind == words ]]; then
        for ((sample=0;sample<3;sample++)); do
          ble/syntax/initialize-vars
          printf 'parse-words\t%s\t%s\t' "${#text}" "$sample"
          { time ble/syntax/parse "$text" ''; } 2>&1
        done
      fi
    done
  done
  exit 0
fi

if (($# < 2 || $# > 3)) || [[ $# == 3 && $3 != --check-only ]]; then
  printf 'Usage: %s BASELINE_BLE_SH CANDIDATE_BLE_SH [--check-only]\n' "$0" >&2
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
printf 'PASS: identical highlight, AST, command extraction and layout\n'
[[ ${3-} == --check-only ]] && exit 0
for version in baseline candidate; do
  case $version in baseline) build=$baseline;; candidate) build=$candidate;; esac
  printf '\n%s\ncase\tchars\tsample\tseconds\n' "$version"
  run "$version" "$build" bench
  run "$version" "$build" live
done
