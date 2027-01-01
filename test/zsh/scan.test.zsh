# Table-driven tests of the boundary scanner, without a pty. The scanner is
# called directly in `zsh -f -i -c` (interactive, so the plugin loads).
#
# Columns: expected classification, comment setting (on/off/both), input.
# ⟪|>⟫ marks the boundary or the refused marker; <TAB> and <NL> stand for those bytes.

_scan_table() {
  cat <<'TABLE'
ok      both  printf abc ⟪|>⟫ String.upcase()
ok      both  printf '%s' 'left |> right' ⟪|>⟫ String.upcase()
ok      both  printf '%s' "$(printf 'x |> y')" ⟪|>⟫ String.length()
ok      both  echo "a |> b" ⟪|>⟫ x |> y
ok      both  echo x ⟪|>⟫ y |> z
ok      both  a<TAB>⟪|>⟫<TAB>b
ok      both  a | b ⟪|>⟫ x
ok      both  a |& b ⟪|>⟫ x
ok      both  a 2>&1 ⟪|>⟫ x
ok      both  a > out ⟪|>⟫ x
ok      both  a <<< hi ⟪|>⟫ x
ok      both  time a ⟪|>⟫ x
ok      both  ! a ⟪|>⟫ x
ok      both  FOO=1 a ⟪|>⟫ x
ok      both  noglob echo * ⟪|>⟫ x
ok      both  echo {a,b} ⟪|>⟫ x
ok      both  echo $((1+2)) ${x:-y} `id` $'a\'' ⟪|>⟫ x
ok      both  echo a\ ⟪|>⟫ x
ok      both  echo *(N) ⟪|>⟫ x
ok      both  echo a#b ⟪|>⟫ x
ok      both  echo $'a\n' ⟪|>⟫ x
ok      both  printf x ⟪|>⟫ String.replace("x", "a |> b")
ok      both  printf x ⟪|>⟫ a ||> b >|> c
ok      both  printf '{}' ⟪|>⟫ then(fn _ -> "$USER $(touch X) 'q' ! &1" end)
ok      off   echo ok # ⟪|>⟫ ignored
none    on    echo ok # |> ignored
none    on    echo ok #|> ignored
none    both  echo hi
none    both  echo hi | wc -c
none    both  echo 'x |> y'
none    both  echo "x |> y"
none    both  echo 'x § y'
none    both  echo x \|> y
none    both  echo ${x:-|> y}
none    both  echo $[1 |> 2]
none    both  echo $'a |> b'
none    both  echo $'a\' |> b'
none    both  echo "a\" |> b"
none    both  echo 'a'\'' |> b'
none    both  echo x '|'> y
none    both  echo x "|"> y
none    both  echo x $'|'> y
none    both  echo "a ||> b" 'a >|> b'
none    on    echo ok # a ||> b
none    both  echo 'unterminated |> x
none    both  echo "unterminated |> x
error   both  ⟪|>⟫ x
error   both    ⟪|>⟫ x
error   both  a ⟪|>⟫
error   both  a ⟪|>⟫<TAB>
error   both  a⟪|>⟫ b
error   both  a ⟪|>⟫b
error   both  a ⟪|>⟫> b
error   off   echo ok #⟪|>⟫ ignored
error   both  a | ⟪|>⟫ x
error   both  a > ⟪|>⟫ x
error   both  a 2>& ⟪|>⟫ x
error   both  a |⟪|>⟫ b
error   both  a >⟪|>⟫ b
error   both  a >>⟪|>⟫ b
error   both  a 2>⟪|>⟫ b
error   both  a &⟪|>⟫ b
error   both  a >&⟪|>⟫ b
error   both  a 2>&⟪|>⟫ b
error   both  a ;⟪|>⟫ b
error   both  a |⟪|>⟫b
error   both  a | >⟪|>⟫ b
error   both  printf x |⟪|>⟫ victim
error   both  printf '|>' |⟪|>⟫ victim
error   both  a |⟪|>⟫ b |> c
error   off   echo ok # a |⟪|>⟫ b
refuse  both  a && b ⟪|>⟫ x
refuse  both  a || b ⟪|>⟫ x
refuse  both  a; b ⟪|>⟫ x
refuse  both  a & b ⟪|>⟫ x
refuse  both  a &! b ⟪|>⟫ x
refuse  both  printf x && printf y ⟪|>⟫ victim
refuse  both  f() { a } ⟪|>⟫ x
refuse  both  function f { a } ⟪|>⟫ x
refuse  both  if true; then a; fi ⟪|>⟫ x
refuse  both  for i in 1 2; do a; done ⟪|>⟫ x
refuse  both  while a ⟪|>⟫ x
refuse  both  repeat 3 a ⟪|>⟫ x
refuse  both  case x in x) a;; esac ⟪|>⟫ x
refuse  both  select x ⟪|>⟫ y
refuse  both  coproc a ⟪|>⟫ x
refuse  both  a | if true ⟪|>⟫ x
refuse  both  [[ -n a ]] ⟪|>⟫ x
refuse  both  (( 1 )) ⟪|>⟫ x
refuse  both  a <<EOF ⟪|>⟫ x
refuse  both  a <<-EOF ⟪|>⟫ x
refuse  both  a=(x y) ⟪|>⟫ z
refuse  both  echo a<NL>printf b ⟪|>⟫ x
refuse  both  printf b ⟪|>⟫ x<NL>y
ok      both  printf b ⟪|>⟫ x<NL>
ok      both  printf b ⟪|>⟫ x<NL><NL>
error   both  printf b ⟪|>⟫ <NL>
error   both  printf b⟪|>⟫ x<NL>
refuse  both  <NL>printf b ⟪|>⟫ x
refuse  both  printf b ⟪|>⟫ x<NL> <NL>
refuse  both  printf b<NL>⟪|>⟫ x<NL>|> y
none    both  echo "$(printf 'x |> y')"
none    both  echo $(printf "x |> y")
none    both  echo $(echo x \|> y)
none    both  echo '$(a |> b)' '`a |> b`' '<(a |> b)'
none    both  echo "\$(a |> b)" "\`a |> b\`"
none    both  echo $'$(a |> b)' $'\'$(a |> b)'
none    both  echo "<(a |> b) =(a |> b)"
none    both  echo "$(date) |> x"
none    both  echo "$(echo ')') |> x"
none    both  echo "$(echo "$(date)") |> x"
none    both  echo "$(case x in x) echo y;; esac) |> x"
none    both  echo "`date` |> x"
none    both  echo "${x:-y} |> z" "$((1+2)) |> z" "$[1+2] |> z"
none    both  echo "${x:-'} |> y"
none    both  echo `echo 'x |> y'`
none    both  echo "`echo "x |> y"`"
none    both  echo "`echo \"x |> y\"`"
none    both  echo <(echo 'x |> y') =(echo "x |> y")
none    both  echo ${x:-$(echo 'a |> b')}
none    both  echo $((1 + $(echo 'a |> b' | wc -c)))
none    both  echo $((echo "a |> b") )
none    both  (( $(echo 'a |> b' | wc -c) ))
none    both  $(echo 'unterminated |> x
none    on    echo $(echo ok # |> x
none    on    echo ok # $(a |> b)
refuse  off   echo $(echo ok # ⟪|>⟫ x
refuse  off   echo ok # $(a ⟪|>⟫ b)
ok      both  echo "$(printf 'x |> y') |> z" ⟪|>⟫ x $(a |> b)
refuse  both  x=$(printf abc ⟪|>⟫ String.upcase)
refuse  both  x=$(printf abc ⟪|>⟫ String.upcase())
refuse  both  echo $(echo a ⟪|>⟫ b)
refuse  both  echo $(echo a⟪|>⟫b)
refuse  both  x="$(printf abc ⟪|>⟫ String.upcase)"
refuse  both  echo "a $(a ⟪|>⟫ b)"
refuse  both  echo $(printf abc ⟪|>⟫ f) |> String.upcase()
refuse  both  echo 'x |> y' "$(date) |> $(a ⟪|>⟫ b)" |> z
refuse  both  echo `a ⟪|>⟫ b`
refuse  both  echo "`a ⟪|>⟫ b`"
refuse  both  echo `echo \`a ⟪|>⟫ b\``
refuse  both  echo <(a ⟪|>⟫ b)
refuse  both  echo x<(a ⟪|>⟫ b)
refuse  both  a > >(b ⟪|>⟫ c)
refuse  both  echo =(a ⟪|>⟫ b)
refuse  both  x==(a ⟪|>⟫ b)
refuse  both  echo $(echo $(a ⟪|>⟫ b))
refuse  both  echo "$(echo "$(a ⟪|>⟫ b)")"
refuse  both  echo $(echo `a ⟪|>⟫ b`)
refuse  both  echo $(echo ')' ⟪|>⟫ b)
refuse  both  echo $(case x in x) a ⟪|>⟫ b;; esac)
refuse  both  echo $( (a) ⟪|>⟫ b)
refuse  both  echo $(a; b ⟪|>⟫ c)
refuse  both  echo ${x:-$(a ⟪|>⟫ b)}
refuse  both  echo "${x:-$(a ⟪|>⟫ b)}"
refuse  both  echo "${x:-"$(a ⟪|>⟫ b)"}"
refuse  both  echo "${x:-'$(a ⟪|>⟫ b)'}"
refuse  both  echo a{1,$(a ⟪|>⟫ b)}
refuse  both  echo $(unterminated ⟪|>⟫ x
refuse  both  echo $(a |⟪|>⟫ b)
refuse  both  echo $(a >⟪|>⟫ b)
refuse  both  echo $((1 ⟪|>⟫ 2))
refuse  both  echo $((a ⟪|>⟫ b) )
refuse  both  echo $(( '$(a ⟪|>⟫ b)' ))
refuse  both  echo $(( #$(a ⟪|>⟫ b) ))
refuse  both  echo `echo "$((1+2)\\"$(echo a)" ⟪|>⟫ b`
refuse  both  echo "\"$(echo $((1 "x\"")) ⟪|>⟫ b)"
refuse  both  echo "$($(echo $(($(echo a))) ⟪|>⟫ b))"
refuse  both  echo $[1 + $(a ⟪|>⟫ b)]
refuse  both  echo $[ '$(a ⟪|>⟫ b)' ]
refuse  both  (( 1 ⟪|>⟫ 2 ))
refuse  both  ((a ⟪|>⟫ b) ; c)
refuse  both  (( '$(a ⟪|>⟫ b)' ))
refuse  both  echo ${a['$(a ⟪|>⟫ b)']}
refuse  both  echo $a['$(a ⟪|>⟫ b)']
refuse  both  a['$(a ⟪|>⟫ b)']=2
refuse  both  echo ${x[${x}}+'$(a ⟪|>⟫ b)']}
refuse  both  echo "${x[1}"'$(a ⟪|>⟫ b)]'
refuse  both  echo ${(e)x:-'$(a ⟪|>⟫ b)'}
refuse  both  echo *( ⟪|>⟫ x
refuse  both  echo x=(echo a # $(a ⟪|>⟫ b))
refuse  both  echo ${x:-<(echo a # $(a ⟪|>⟫ b))}
refuse  both  cat <<E<NL>it's $(a ⟪|>⟫ b)
refuse  both  echo "${x:-$(echo $(echo "$[)}" ⟪|>⟫ b
refuse  both  "$($("$[)" ⟪|>⟫ b
refuse  both  echo $[`echo \"a ⟪|>⟫ b`]
refuse  both  echo "$[`echo \"a ⟪|>⟫ b`]"
refuse  both  echo "$a[`echo \"a ⟪|>⟫ b`]"
refuse  both  echo "${a[`echo \"a ⟪|>⟫ b`]}"
refuse  both  echo "${x:`echo \"a ⟪|>⟫ b`}"
refuse  both  echo ${x:-=(echo 'a ⟪|>⟫ b')}
refuse  both  echo ${x:-${y:-=(echo "a ⟪|>⟫ b")}}
refuse  both  echo ${x/a/=(echo 'a ⟪|>⟫ b')}
refuse  both  echo "${(j:):e)x:-\$(a ⟪|>⟫ b)}"
refuse  both  echo "${(%%):-\$(a ⟪|>⟫ b)}"
refuse  both  echo "$$(echo #(\`$(echo $(a ⟪|>⟫ b))\`)"
refuse  both  echo $a[a$'\\$(echo ${y[$'\"\"']} ⟪|>⟫ b)]'
refuse  both  echo ${y:$'"`echo $$(echo $'')# ⟪|>⟫ b `"'}
refuse  both  echo `"$((\`\`)" ⟪|>⟫ b`
refuse  both  echo ${ a ⟪|>⟫ b }
refuse  both  echo "${|a ⟪|>⟫ b }"
refuse  both  echo ${y#${y#$'\`#⟪|>⟫ b\`'}}
refuse  both  echo "${y/${y#$'\x24(a ⟪|>⟫ b)'}/z}"
refuse  both  echo "${y%$y[$'\x60a ⟪|>⟫ b\`']}"
none    both  echo ${y#$'\`a |> b\`'} ${x:-${y:-$'a\n |> b'}}
none    both  echo "$[1 + $(echo 'a |> b' | wc -c)]"
none    both  echo "$(echo $[1+2]) |> x" "$((1+2))\n |> x"
none    both  echo "${x:-=(echo 'a |> b')}"
none    both  echo "${(j: |> :)path}" ${(%):-'%F{red} |> %f'}
none    both  echo "a [`echo \"x |> y\"`]"
ok      both  (a) ⟪|>⟫ x
ok      both  ( a ) ⟪|>⟫ x
ok      both  { a; } ⟪|>⟫ x
ok      both  { a } ⟪|>⟫ x
ok      both  (a; b) ⟪|>⟫ x
ok      both  (a; b;) ⟪|>⟫ x
ok      both  { a; b; } ⟪|>⟫ x
ok      both  { a && b || c; } ⟪|>⟫ x
ok      both  (a | b; c |& d) ⟪|>⟫ x
ok      both  (a; { b; (c); }) ⟪|>⟫ x
ok      both  ((a); b) ⟪|>⟫ x
ok      both  (a) | b ⟪|>⟫ x
ok      both  a | (b; c) | { d; } ⟪|>⟫ x
ok      both  (a) 2>&1 ⟪|>⟫ x
ok      both  { a; } < in 2> err ⟪|>⟫ x
ok      both  (a > out; b) ⟪|>⟫ x
ok      both  time (a) ⟪|>⟫ x
ok      both  ! { a; } ⟪|>⟫ x
ok      both  { x=1; a $x; } ⟪|>⟫ x
ok      both  (x=1) ⟪|>⟫ x
ok      both  (echo '|> )' "}") ⟪|>⟫ f(1) |> g() && (h)
refuse  both  (echo a}) ⟪|>⟫ x
none    both  (echo 'a |> b')
none    on    (a) # |> x
error   both  ( ) ⟪|>⟫ x
error   both  (;a) ⟪|>⟫ x
error   both  (a &&) ⟪|>⟫ x
error   both  (a |) ⟪|>⟫ x
error   both  { a; | b; } ⟪|>⟫ x
error   both  (a >) ⟪|>⟫ x
error   both  (a) > ⟪|>⟫ x
error   both  (a) | ⟪|>⟫ x
error   both  (a)⟪|>⟫ x
refuse  both  () ⟪|>⟫ x
refuse  both  (a ⟪|>⟫ x)
refuse  both  { a ⟪|>⟫ x; }
refuse  both  (a ⟪|>⟫ x) |> y
refuse  both  (a; (b) ⟪|>⟫ x
refuse  both  { a; ) ⟪|>⟫ x
refuse  both  (a; } ⟪|>⟫ x
refuse  both  a) ⟪|>⟫ x
refuse  both  a } ⟪|>⟫ x
refuse  both  { a; }b ⟪|>⟫ x
refuse  both  (a)b ⟪|>⟫ x
refuse  both  (a) (b) ⟪|>⟫ x
refuse  both  echo { a } ⟪|>⟫ x
refuse  both  noglob { a; } ⟪|>⟫ x
refuse  both  x=1 { a; } ⟪|>⟫ x
refuse  both  (a) && b ⟪|>⟫ x
refuse  both  (a); (b) ⟪|>⟫ x
refuse  both  { a; } always { b; } ⟪|>⟫ x
refuse  both  { a; } { b; } ⟪|>⟫ x
refuse  both  (a & b) ⟪|>⟫ x
refuse  both  (a &) ⟪|>⟫ x
refuse  both  (if a; then b; fi) ⟪|>⟫ x
refuse  both  { for i in 1; do a; done; } ⟪|>⟫ x
refuse  both  (case x in a) ⟪|>⟫ x
refuse  both  (f() { a; }) ⟪|>⟫ x
refuse  both  () { a; } ⟪|>⟫ x
refuse  both  { x=(a); b; } ⟪|>⟫ x
refuse  both  ([[ -n a ]] && b) ⟪|>⟫ x
refuse  both  (a <<E) ⟪|>⟫ x
refuse  both  (a<NL>b) ⟪|>⟫ x
ok      both  a ⟪|>⟫<NL>x
ok      both  a ⟪|>⟫<NL>  x |><NL>  y
ok      both  a ⟪|>⟫ x<NL>|> y
ok      both  a ⟪|>⟫ x<NL><NL>  |> y<NL>
ok      both  a ⟪|>⟫ f(<NL>  1,<NL>  2<NL>)
ok      both  a ⟪|>⟫ f(fn x -><NL>  y = x<NL>  y<NL>end)
ok      both  a ⟪|>⟫ f("b<NL>c")
ok      both  (a; b) ⟪|>⟫ x<NL>|> y
refuse  both  a ⟪|>⟫ f()<NL>b |> g()
refuse  both  a ⟪|>⟫ f()<NL>rm b
refuse  both  a ⟪|>⟫ f()<NL>&& b
refuse  both  a ⟪|>⟫ f();<NL>b
refuse  both  a ⟪|>⟫ f() & <NL>b
ok      both  a ⟪|>⟫ f() &&<NL>b
refuse  both  a ⟪|>⟫ f()<NL>|| b
refuse  both  a ⟪|>⟫ f()<NL>||> b
refuse  both  a ⟪|>⟫ x |><NL>  y |>
refuse  both  a ⟪|>⟫ f(<NL>  1
refuse  both  a ⟪|>⟫ f("b<NL>c
refuse  both  a ⟪|>⟫ f() # c<NL>|> g()
refuse  both  a ⟪|>⟫ f("""<NL>b<NL>""")
refuse  both  a ⟪|>⟫ f(?<NL>b)
error   both  a⟪|>⟫<NL>x
TABLE
}

# Run the table through the scanner in a child shell; print mismatches.
_scan_check() {
  t_tmp
  _scan_table > $T/table
  HOME=$T/home $T_ZSH -f -i -c 'source $1' scan \
    $T_ROOT/fixtures/scan-driver.zsh $T_PLUGIN $T/table </dev/null
}

test_SCAN_boundary_table() {
  _scan_check >&2; t_eq $? 0 "status of the scanner table"
}

# The lexer runs with the user's lexing options: with SH_GLOB `*(` is not a
# glob qualifier, so the marker after it is top level
# (refused as a subshell); otherwise its `|` is part of an open pattern.
test_SCAN_lexer_follows_user_options() {
  t_tmp
  local out
  out=$(HOME=$T/home $T_ZSH -f -i -c '
    source $1
    local -a _expipe_on=()
    k() { [[ $_expipe_msg == *ambiguous* ]] && print -rn ambiguous || print -rn top-level }
    _expipe_scan "echo *( |> x"; k; print -n " "
    _expipe_on=(shglob)
    _expipe_scan "echo *( |> x"; k
  ' scan $T_PLUGIN </dev/null)
  t_eq "$out" "ambiguous top-level" "SH_GLOB changes how *( lexes"
}

# With these options `}` closes a group only where a command may begin.
test_SCAN_braces_follow_user_options() {
  t_tmp
  local out
  out=$(HOME=$T/home $T_ZSH -f -i -c '
    source $1
    local -a _expipe_on
    local o l
    for o in none ignorebraces ignoreclosebraces; do
      _expipe_on=($o)
      for l in "{ a } |> x" "{ a; } |> x" "(a }) |> x"; do _expipe_scan "$l"; print -rn -- "$REPLY "; done
    done
  ' scan $T_PLUGIN </dev/null)
  t_eq "$out" "ok ok refuse refuse ok refuse refuse ok refuse " "groups and brace options"
}

# U08: where the key may insert another stage. The text stands between the
# boundary and the cursor; + is an operator, - the literal key.
_term_table() {
  cat <<'TABLE'
+ String.trim()
+ String.trim() 
+ json
+ f(1)["a"]
+ Map.fetch!("a")
+ Enum.empty?
+ then(& &1
+ then(&(&1 <> "a"
+ Enum.map(fn {a, n} -> {-n, a} end
+ f("a \" § # b")
+ f('a"b')
+ f("#{month} #{String.duplicate("#", n)}"
+ f("#{%{a: "}"}.a}")
+ f(~r/[^a-z"]+/i
+ f(~r/a\/b/
+ f(~s(a(b))
+ f(~s(#{g(")")})
+ f(~S(#{)
+ f(~D[2026-12-28]
+ x =~ "a"
+ a ==~s(a)
+ f(a =~r
+ f(?a
+ f(?"
+ f(?\n
+ f(:do
+ f(x.in
+ f(:"a b"
+ f(a, b: 1
+ [1, 2]
+ {1, 2.5}
+ äö
- 
- String.
- f(
- f(a,
- f(a: 
- f("b":
- f(fn
- f(fn a ->
- f(a when
- f(1 + 
- f(a and
- if a, do
- &
- a |
- a |>
- a ..
- :+
- <<1>>
- "a
- "a\"
- "#{a}
- "#{a
- "#{f("a")
- "#{%{a: 1}
- 'a
- ~r/a
- ~s
- ~s(#{a
- ~S"a\"
- ~s|a
- ~s<a
- ~w[a
- ~s{a
- f("""a
- f() # a
- f() # "a")
- ?
- ?\
- ?\x
- f)
- f(]
- f()§
- a <<~s(b)
- a \
TABLE
}

test_U08_complete_term_table() {
  t_tmp
  _term_table > $T/table
  HOME=$T/home LC_ALL=$T_LOCALE $T_ZSH -f -i -c '
    source $1
    integer n=0 bad=0
    while IFS= read -r l; do
      (( ++n ))
      _expipe_term "${l[3,-1]}" && got=+ || got=-
      [[ $got == $l[1] ]] || { (( ++bad )); print -r -- "got $got: $l" }
    done < $2
    _expipe_term "f(\"${(pl:1900::a:)}\")" || { (( ++bad )); print "a long text" }
    _expipe_term "f(\"${(pl:2000::a:)}\")" && { (( ++bad )); print "a text over the limit" }
    # Blank lines are passed over together: one by one, this takes minutes.
    SECONDS=0
    _expipe_term "f()${(pl:9000::\n:)}|> g()" whole || { (( ++bad )); print "blank lines" }
    _expipe_term "f()${(pl:10000::\n:)}|> g()" whole && { (( ++bad )); print "lines over the limit" }
    (( SECONDS < 5 )) || { (( ++bad )); print "blank lines took $SECONDS s" }
    unsetopt multibyte
    _expipe_term "é()" || { (( ++bad )); print "NO_MULTIBYTE" }
    [[ -o multibyte ]] && { (( ++bad )); print "an option changed" }
    (( n > 70 && ! bad ))' scan $T_PLUGIN $T/table </dev/null >&2
  t_eq $? 0 "status of the table of terms"
}
