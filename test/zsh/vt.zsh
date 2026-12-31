# A small terminal: what a session's output leaves on the screen. t_screen only
# removes the escape sequences, so it cannot tell a line that is drawn twice from
# one that is drawn over. This one follows the cursor.
#
#   t_vt [columns]   T_OUT -> VT, one element per row, without blanks at the end;
#                    everything that has scrolled off is still there
#
# It knows what Zsh and the tested prompts send for TERM=xterm and xterm-256color.
# Any other sequence fails the test: an unknown one would make the result a guess.
# The size must be the one of the pty when the output was written.

typeset -ga VT
t_vt() {
  emulate -L zsh
  setopt extendedglob multibyte
  _t_drain 0
  local s=$T_OUT c a
  local -i w=${1:-200} x=0 y=1 n k wrap=0 i
  local -A cell                      # "row,column" -> character; '' right of a wide one
  local -i last=1
  while [[ -n $s ]]; do
    case $s in
      ($'\e['*)
        [[ $s == (#b)($'\e['([0-9\;\?\>=]#[ ]#)([a-zA-Z@]))* ]] ||
          t_fail "vt: incomplete sequence ${(qqqq)s[1,12]}"
        s=${s[$#match[1]+1,-1]} a=$match[2]
        [[ $match[3] == [mhlqtun] ]] && continue      # colors, modes, cursor shape
        wrap=0 n=${${a%%;*}:-1}
        case $match[3] in
          (A) y=$(( y > n ? y - n : 1 )) ;;
          (B) y+=n ;;
          (C) x=$(( x + n < w ? x + n : w - 1 )) ;;
          (D) x=$(( x > n ? x - n : 0 )) ;;
          (G) x=n-1 ;;
          (H) (( ${#a} == 0 )) || t_fail "vt: absolute position $a"
              # After a clear: a new screen below everything so far.
              y=last+1 x=0 ;;
          (J) case ${a:-0} in
                (0) for (( i = x; i < w; i++ )); do unset "cell[$y,$i]"; done
                    for (( k = y + 1; k <= last; k++ )); do for (( i = 0; i < w; i++ )); do unset "cell[$k,$i]"; done; done ;;
                (2|3) ;;
                (*) t_fail "vt: J $a" ;;
              esac ;;
          (K) case ${a:-0} in
                (0) for (( i = x; i < w; i++ )); do unset "cell[$y,$i]"; done ;;
                (1) for (( i = 0; i <= x; i++ )); do unset "cell[$y,$i]"; done ;;
                (2) for (( i = 0; i < w; i++ )); do unset "cell[$y,$i]"; done ;;
              esac ;;
          (P) for (( i = x; i < w; i++ )); do
                if (( ${+cell[$y,$(( i + n ))]} )); then cell[$y,$i]=${cell[$y,$(( i + n ))]}
                else unset "cell[$y,$i]"; fi
              done ;;
          (@) for (( i = w - 1; i >= x + n; i-- )); do
                if (( ${+cell[$y,$(( i - n ))]} )); then cell[$y,$i]=${cell[$y,$(( i - n ))]}
                else unset "cell[$y,$i]"; fi
              done
              for (( i = x; i < x + n && i < w; i++ )); do unset "cell[$y,$i]"; done ;;
          (*) t_fail "vt: unknown sequence CSI $a $match[3]" ;;
        esac ;;
      ($'\e]'*)                                       # title and the like
        [[ $s == (#b)($'\e]'[^$'\a\e']#($'\a'|$'\e\\'))* ]] || t_fail "vt: incomplete OSC"
        s=${s[$#match[1]+1,-1]} ;;
      ($'\e'[\(\)]?*) s=${s[4,-1]} ;;
      ($'\e'[=\>78]*) s=${s[3,-1]} ;;
      ($'\e'*) t_fail "vt: unknown sequence ${(qqqq)s[1,8]}" ;;
      ($'\r'*) x=0 wrap=0 s=${s[2,-1]} ;;
      ($'\n'*) y+=1 wrap=0 s=${s[2,-1]} ;;
      ($'\b'*) (( x > 0 )) && x+=-1; wrap=0; s=${s[2,-1]} ;;
      ([$'\a\x0e\x0f\0']*) s=${s[2,-1]} ;;
      ($'\t'*) x=$(( (x / 8 + 1) * 8 )); (( x < w )) || x=w-1; s=${s[2,-1]} ;;
      (*) c=${s[1]} s=${s[2,-1]}
          n=${(m)#c}
          if (( n == 0 )); then                       # combining: joins the last one
            (( wrap )) && k=x || k=x-1
            while (( k > 0 )) && [[ -z ${cell[$y,$k]- } ]]; do k+=-1; done
            cell[$y,$k]+=$c
            continue
          fi
          (( wrap || x + n > w )) && { x=0 wrap=0; y+=1 }
          cell[$y,$x]=$c
          (( n == 2 )) && cell[$y,$(( x + 1 ))]=
          x+=n
          (( x < w )) || { x=w-1 wrap=1 } ;;
    esac
    (( y > last )) && last=y
  done
  VT=()
  local row
  for (( k = 1; k <= last; k++ )); do
    row=
    for (( i = 0; i < w; i++ )); do row+=${cell[$k,$i]- }; done
    VT+=("${row%%[[:blank:]]#}")
  done
  return 0
}

# These rows, one directly below the other, are on the screen, and only once.
t_rows() {  # columns row...
  (( ++T_CHECKS ))
  t_vt $1; shift
  local all=$'\n'${(F)VT}$'\n' want=$'\n'${(F)@}$'\n'
  local rest=${all#*"$want"}
  [[ $rest != "$all" ]] || t_fail "rows not on the screen:"$'\n'"${(F)@}"$'\n'"# the screen:"$'\n'"${(F)VT}"
  [[ $'\n'$rest != *"$want"* ]] || t_fail "rows twice on the screen:"$'\n'"${(F)VT}"
}
