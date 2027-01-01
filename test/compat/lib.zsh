# Sessions with real frameworks, prompts and plugins (test/compat/manifest),
# on top of the harness in test/zsh/lib.zsh. Everything a session writes goes
# to its temporary directory; the frameworks are read from _build/compat, except
# Powerlevel10k and zsh-vi-mode: they write compiled files next to their code,
# so each test gets a copy of them.

# Once only: the unfunction below would remove tests defined since.
(( ${+functions[c_session]} )) && return 0

typeset -g C_ROOT=$T_REPO/_build/compat
$T_REPO/scripts/fetch-compat.sh --check || exit 1

source $T_ROOT/vt.zsh

# The helpers for a live runtime, without the tests in that file.
source $T_ROOT/runtime.test.zsh
unfunction -m 'test_*'

# The configurations. `_full` adds autosuggestions and syntax highlighting.
typeset -ga C_CONFIGS=(plain omz p10k starship as sh vi omz_vi
                       omz_full p10k_full starship_full vi_full omz_vi_full)
typeset -ga C_EXTRA=(fsh zvm)     # further plugins, beyond the common ones
# Plugin managers that load autosuggestions and a highlighter after the first prompt
# (`kind:defer`, turbo mode). With `_all` they load expipe in this way, too: then
# `before` and `after` say where it is in their list.
typeset -ga C_MANAGERS=(antidote antidote_all zinit zinit_all)
# Tools and plugins that search the history. `atuin` leaves the Up key alone, `atuin_up`
# has its default bindings.
typeset -ga C_SEARCH=(fzf atuin atuin_up hss zac)

c_has() { [[ $C_CONF == ${~1} ]] }     # is the configuration one of a|b|c?
c_vi()  { c_has 'vi*|omz_vi*|zvm' }
c_as()  { c_has 'as|*_full|antidote*|zinit*' }      # autosuggestions
c_sh()  { c_has 'sh|*_full|antidote*' }             # zsh-syntax-highlighting

# Does Ctrl+R start Zsh's own incremental search? (vi mode has no key for it, except in
# Oh My Zsh.)
c_isearch() { { ! c_vi || c_has 'omz*' } && ! c_has 'fzf|atuin*|zac' }

# The directories of the shell's own fpath that compaudit calls insecure, for example
# because others can write to them. For these, compinit asks a question and waits for a key:
# zsh-autocomplete runs it, and so does zinit when it sets up its directory, before any
# option for it in the startup file counts. So c_session takes them out of fpath. On most
# machines there are none, and then the startup file has no line for it. The directory with
# Zsh's own functions stays in any case: nothing works without it.
typeset -ga C_INSECURE=(${(f)"$(env -i PATH=$PATH HOME=$HOME $T_ZSH -dfc '
  autoload -Uz +X compaudit
  for d in $fpath; do
    [[ -e $d/compinit ]] || ( fpath=($d); compaudit ) >/dev/null 2>&1 || print -r -- $d
  done')"})
(( ! $#C_INSECURE )) || print -r -- "# not in the fpath of the sessions, because insecure: $C_INSECURE"

# Startup file lines of a configuration -> C_TOP (must be first in the file),
# C_BODY (the frameworks).
typeset -g C_CONF C_ORDER
typeset -ga C_TOP C_BODY
_c_lines() {
  local c=$C_ROOT w
  for w in powerlevel10k zsh-vi-mode; do
    [[ -d $T/$w ]] || ! c_has "${${w/powerlevel10k/p10k*}/zsh-vi-mode/zvm}" || cp -R $c/$w $T/$w
  done
  local as="source $c/zsh-autosuggestions/zsh-autosuggestions.zsh"
  local sh="source $c/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh"
  C_TOP=() C_BODY=()
  if c_has 'p10k*'; then
    # As `p10k configure` writes it. The dump exists from the second start on.
    # The lines `if`, `source` and `fi` are quoted from the README of Powerlevel10k
    # v1.21.0 (https://github.com/romkatv/powerlevel10k), MIT license, Copyright (c)
    # 2019 Roman Perepelitsa and contributors; C_INSTANT is an addition of this test.
    # The complete notice is in THIRD_PARTY_NOTICES.md.
    C_TOP=('if [[ -r "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh" ]]; then
  source "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh"
  typeset -g C_INSTANT=1
fi')
  fi
  case $C_CONF in
    (omz*|p10k_full)
      local plugins=git theme=robbyrussell
      c_has 'omz_vi*' && plugins+=' vi-mode'
      c_as && plugins+=' zsh-autosuggestions zsh-syntax-highlighting'
      mkdir -p $T/custom/plugins $T/custom/themes
      ln -sfn $c/zsh-autosuggestions $T/custom/plugins/zsh-autosuggestions
      ln -sfn $c/zsh-syntax-highlighting $T/custom/plugins/zsh-syntax-highlighting
      ln -sfn $T/powerlevel10k $T/custom/themes/powerlevel10k
      c_has p10k_full && theme=powerlevel10k/powerlevel10k
      # Not the defaults: no update check, no check of the owner of the
      # completion directories, caches in the temporary directory.
      C_BODY=("export ZSH=$c/ohmyzsh ZSH_CUSTOM=\$T/custom ZSH_CACHE_DIR=\$T/home/.cache/omz"
              'ZSH_COMPDUMP=$T/home/.zcompdump ZSH_DISABLE_COMPFIX=true'
              "zstyle ':omz:update' mode disabled"
              "ZSH_THEME=$theme plugins=($plugins)"
              'source $ZSH/oh-my-zsh.sh') ;;
    (p10k) C_BODY=("source $T/powerlevel10k/powerlevel10k.zsh-theme") ;;
    (starship*) C_BODY=("eval \"\$($c/starship/starship init zsh)\"") ;;
    (vi*) C_BODY=('bindkey -v') ;;
    (antidote*) _c_antidote ;;
    (zinit*) _c_zinit ;;
    (fzf) C_BODY=("$C_FZF") ;;
    (atuin) C_BODY=("$C_ATUIN") ;;
    (atuin_up) C_BODY=("$C_ATUIN_UP") ;;
    (hss) C_BODY=("source $c/zsh-history-substring-search/zsh-history-substring-search.zsh"
                  "bindkey '^[[A' history-substring-search-up; bindkey '^[[B' history-substring-search-down") ;;
    (zac) C_BODY=("source $c/zsh-autocomplete/zsh-autocomplete.plugin.zsh") ;;
    (as|sh|fsh|zvm|plain) ;;
    (*) t_fail "unknown configuration $C_CONF" ;;
  esac
  if c_has 'p10k*'; then
    # gitstatus would download a binary; the other two are off in this file.
    C_BODY+=("source $T/powerlevel10k/config/p10k-lean.zsh"
             'POWERLEVEL9K_DISABLE_GITSTATUS=true POWERLEVEL9K_TRANSIENT_PROMPT=always POWERLEVEL9K_INSTANT_PROMPT=verbose')
  fi
  case $C_CONF in
    (as) C_BODY+=($as) ;;
    (sh) C_BODY+=($sh) ;;
    (starship_full|vi_full) C_BODY+=($as $sh) ;;
    (fsh) C_BODY+=("source $c/fast-syntax-highlighting/fast-syntax-highlighting.plugin.zsh") ;;
    (zvm) C_BODY+=("source $T/zsh-vi-mode/zsh-vi-mode.plugin.zsh") ;;
  esac
}

# fzf and Atuin are the real programs. Atuin differs from its defaults in two settings
# that could use the network.
typeset -g C_FZF="path+=($C_ROOT/fzf); source <(fzf --zsh)"
typeset -g C_ATUIN="path+=($C_ROOT/atuin)
mkdir -p \$HOME/.atuin
print -r -- \$'auto_sync = false\nupdate_check = false\nenter_accept = true' > \$HOME/.atuin/config.toml"
typeset -g C_ATUIN_UP="$C_ATUIN
eval \"\$(atuin init zsh)\""
C_ATUIN+="
print -r -- 'bind_up_arrow = false' >> \$HOME/.atuin/config.toml
eval \"\$(atuin init zsh)\""

# The plugins as the managers would have cloned them, so that they clone nothing. The
# last item of each list is a plugin of this test that says that all have been loaded.
_c_cloned() {  # directory-of-the-clone source
  mkdir -p ${1:h}
  if [[ $2 == expipe ]]; then mkdir -p $1; ln -sfn $T_PLUGIN $1/expipe.plugin.zsh
  elif [[ ! -d $1 ]]; then cp -R $2 $1; fi
}
_c_marker() {
  mkdir -p $1
  print -r -- 'print -r -- "$EXPIPE_SOCKET" > $T/ctl/socket; print >> $T/ctl/deferred' > $1/marker.plugin.zsh
}
_c_antidote() {
  local c=$C_ROOT d=$T/home/antidote/github.com p
  for p in zsh-users/zsh-autosuggestions zsh-users/zsh-syntax-highlighting romkatv/zsh-defer; do
    _c_cloned $d/$p $c/${p:t}
  done
  _c_cloned $d/patsch1/expipe expipe
  _c_marker $T/marker
  local -a list=(zsh-users/zsh-autosuggestions zsh-users/zsh-syntax-highlighting)
  if [[ $C_CONF == *_all ]]; then
    if [[ $C_ORDER == before ]]; then list=(patsch1/expipe $list); else list+=(patsch1/expipe); fi
  fi
  print -rl -- "${(@)^list} kind:defer" "$T/marker kind:defer" > $T/home/.zsh_plugins.txt
  C_BODY=("zstyle ':antidote:home' dir \$T/home/antidote"
          "source $c/antidote/antidote.zsh" 'antidote load')
}
_c_zinit() {
  local c=$C_ROOT d=$T/home/zinit/plugins p
  for p in zsh-users/zsh-autosuggestions zdharma-continuum/fast-syntax-highlighting; do
    _c_cloned $d/${p/\//---} $c/${p:t}
    mkdir -p $d/${p/\//---}/._zinit
  done
  _c_cloned $d/patsch1---expipe expipe; mkdir -p $d/patsch1---expipe/._zinit
  _c_marker $d/test---marker; mkdir -p $d/test---marker/._zinit
  # The turbo example of zinit's README, without the completions.
  local -a list=('atinit"ZINIT[COMPINIT_OPTS]=-C; zicompinit; zicdreplay" zdharma-continuum/fast-syntax-highlighting'
                 'atload"!_zsh_autosuggest_start" zsh-users/zsh-autosuggestions')
  if [[ $C_CONF == *_all ]]; then
    if [[ $C_ORDER == before ]]; then list=(patsch1/expipe $list); else list+=(patsch1/expipe); fi
  fi
  C_BODY=('typeset -gA ZINIT; ZINIT[HOME_DIR]=$T/home/zinit'
          "source $c/zinit/zinit.zsh" "zinit wait lucid for $list test/marker")
}
_c_deferred() { [[ -s $T/ctl/deferred ]] }

# Side channels that survive the frameworks: Oh My Zsh replaces zle-line-init.
#   ctl/line     one line per preexec: the text as Zsh put it into history
#   ctl/post.N   POSTDISPLAY and region_highlight, at the same time as buf.N
typeset -g C_CHANNELS='autoload -Uz add-zle-hook-widget
zle -D zle-line-init 2>/dev/null; (( ${+functions[zle-line-init]} )) && zle -N zle-line-init
add-zle-hook-widget line-init _t_init
_c_preexec() { print -r -- "$1" >> $T/ctl/line }
(( ${preexec_functions[(I)_c_preexec]} )) || preexec_functions+=(_c_preexec)
_c_dump() {
  local n=$(( _t_n + 1 ))      # _t_dump, last, says that dump n is complete
  print -rn -- "$POSTDISPLAY" > $T/ctl/post.$n
  print -rl -- $region_highlight > $T/ctl/hl.$n
  _t_dump
}
zle -N _t_dump _c_dump
print -r -- "${C_INSTANT:-0}" > $T/ctl/instant'

# c_session CONFIG [before|after] [t_session option...]
# expipe is loaded before or after everything else (default: after). Options
# -r come before both, -a after both. With `none` expipe is not loaded.
c_session() {
  C_CONF=$1 C_ORDER=after
  shift
  if [[ $1 == (before|after|none) ]]; then C_ORDER=$1; shift; fi
  [[ -n $T ]] || t_tmp
  mkdir -p $T/home/.cache
  _c_lines
  local -a args=(-e TERM=xterm-256color -e STARSHIP_CONFIG=$T/home/starship.toml -e STARSHIP_CACHE=$T/home/.cache/starship)
  local l
  for l in $C_TOP; do args+=(-r "$l"); done
  (( ! $#C_INSECURE )) || args+=(-r "fpath=(\${fpath:#(${(j:|:)${(@b)C_INSECURE}})})")
  case $C_ORDER in
    (before) for l in $C_BODY; do args+=(-a "$l"); done ;;
    (*)      for l in $C_BODY; do args+=(-r "$l"); done ;;
  esac
  [[ $C_ORDER != none ]] && ! c_has '*_all' || args+=(-n)
  # Starship resolves the user's configuration from these two only.
  : > $T/home/starship.toml
  C_ARGS=($args "$@" -a "$C_CHANNELS")
  _c_first_of "$C_CONF, expipe $C_ORDER"
  if (( ${C_MANAGERS[(Ie)$C_CONF]} )); then
    _w_until $T_TIMEOUT "the deferred plugins are loaded" _c_deferred
    c_settle
    [[ -z $C_REAL ]] || W_SOCKET=$(<$T/ctl/socket)
  fi
  if c_has 'p10k*' && [[ -z $C_FIRST ]]; then
    # The first start writes the instant prompt that the next ones use.
    c_restart
    t_eq "$(<$T/ctl/instant)" 1 "the instant prompt is used"
  fi
}
# The first start of a configuration in a test. If one of them has reached its limit, the
# tests that follow with the same configuration and load order fail at once: if every start
# hung and every test waited for it, the run would not end within the time limit of a CI job.
_c_first_of() {  # what the start is of
  [[ -z ${T_HUNG[$1]} ]] ||
    t_fail "not started: the first start of $1 has reached its limit in this run, in the test \"${T_HUNG[$1]}\""
  local T_START_OF=$1 T_START_LIMIT=
  # Oh My Zsh and Powerlevel10k write their caches in the first start.
  c_has 'omz*|p10k*' && T_START_LIMIT=$C_START_TIMEOUT
  _c_start
}
typeset -ga C_ARGS
# With C_FIRST=1 the session stays in the first start of Powerlevel10k.
typeset -g C_FIRST=
# Seconds for the first start of a framework in a test. On a CI runner the first start of
# Powerlevel10k has taken more than the 10 seconds of T_TIMEOUT; see "The first start of
# Powerlevel10k" in docs/ACCEPTANCE.md. All other waits have the usual limit, also the
# second start.
typeset -g C_START_TIMEOUT=${EXPIPE_TEST_START_TIMEOUT:-30}
typeset -g C_REAL=
_c_start() {
  rm -f $T/ctl/*(N)
  if [[ -n $C_REAL ]]; then _w_session $C_ARGS; else t_session $C_ARGS; fi
  c_settle
}
# The same with the real CLI and its runtime.
c_real() { C_REAL=1; c_session "$@" }

# Leave with `exit` (Ctrl+D is something else in vi mode) and wait.
c_exit() {
  t_type $'exit\r'
  _t_wait_exit "exit"
}
c_restart() { c_exit; _c_start }

# Prompts that are drawn asynchronously, suggestions, deferred hooks. The
# plugins skip their work while more keys are waiting, so settle before a dump.
c_settle() { t_settle 0.4 }

# Clear the line, also in vi mode, whatever the cursor position. Wait before:
# the terminal drops the keys not read yet, and a signal while a widget runs
# ends that widget, not the line.
c_clear() {
  c_settle
  t_ready_count; local -i n=$REPLY
  t_type $'\C-C'
  t_wait_ready $(( n + 1 ))
}

# Last line that Zsh executed, as it is in history.
c_line() { REPLY=$(tail -n 1 $T/ctl/line) }

# Run a line; result $2 must be on the screen (not in the line itself), and
# the statuses must be $3.
c_run() {  # line visible-result [statuses]
  _t_drain 1; T_OUT=
  t_run "$1"
  [[ -z $2 ]] || c_result "$2" "$1"
  t_last_status; t_eq "$REPLY" "${3:-0|0 0}" "statuses of: $1"
}
c_result() {  # result line
  t_screen
  [[ $'\n'$REPLY == *$'\n'"$1"* ]] || t_fail "no result line ${(qq)1} of: $2"
}

# Press a key that starts fzf or Atuin, and wait until $2 is on the screen. fzf asks the
# terminal for the position of the cursor (ESC [ 6 n) and waits for the answer; this
# answer, always the first row, is an imitation of a terminal.
c_tool() {  # key text
  local q=$'\e[6n'
  local -i answered=0 n
  local -F deadline=$(( EPOCHREALTIME + T_TIMEOUT ))
  c_settle; T_OUT=
  t_type "$1"
  while :; do
    n=$(( ($#T_OUT - ${#${T_OUT//"$q"/}}) / $#q ))
    for (( ; answered < n; answered++ )); do t_type $'\e[1;1R'; done
    t_screen; [[ $REPLY == *"$2"* ]] && break
    (( EPOCHREALTIME < deadline )) || t_fail "not shown by the tool: $2"
    _t_drain 2
  done
  t_settle 0.3
}
# Press a key that ends it, and wait until it has gone: it would take the next keys.
c_tool_end() {  # key
  t_type "$1"
  _w_until $T_TIMEOUT "the tool ends after ${(qqqq)1}" _c_no_tool
  c_settle
}
_c_no_tool() {
  _t_shells; _t_procs ${T_SHELLS[$T_NAME]}
  (( ! ${#${(M)T_PROCS:#*\|*(fzf|atuin)*}} ))
}

# The generated command was not drawn since T_OUT was emptied, not even for a moment.
c_not_drawn() {  # when
  t_screen; [[ $REPLY != *"'|>'"* ]] || t_fail "the generated command was drawn, $1"
}

# POSTDISPLAY of a new dump -> REPLY
c_post() { t_buffer; REPLY=$(<$T/ctl/post.$T_DUMPS) }
c_wait_post() {  # expected: suggestions arrive asynchronously
  local -F deadline=$(( EPOCHREALTIME + T_TIMEOUT ))
  while :; do
    c_post; [[ $REPLY == "$1" ]] && return 0
    (( EPOCHREALTIME > deadline )) && t_fail "suggestion: expected ${(qqqq)1}, got ${(qqqq)REPLY}"
    _t_drain 5
  done
}
