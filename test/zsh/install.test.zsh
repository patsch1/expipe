# Installed layouts beyond the plain prefix: which CLI the plugin uses and what
# it writes into the history. Uses the layout helpers of editor.test.zsh.

# Homebrew keeps the files in $prefix/Cellar/expipe/VERSION and links them into
# $prefix. The plugin knows nothing about that: it takes the CLI of the prefix
# through which it was sourced.
_t_brew_version() {  # VERSION
  _t_plugin_at hb/Cellar/expipe/$1/share/expipe; _t_cli_at hb/Cellar/expipe/$1/bin
  mkdir -p $T/hb/{bin,share,opt}
  ln -sfn ../Cellar/expipe/$1 $T/hb/opt/expipe
  ln -sfn ../Cellar/expipe/$1/share/expipe $T/hb/share/expipe
  ln -sfn ../Cellar/expipe/$1/bin/expipe $T/hb/bin/expipe
}

test_X_install_homebrew_history_survives_upgrade() {
  t_tmp; t_install_spy
  local plugin=$T_PLUGIN
  _t_brew_version 0.1.0
  # Without $prefix/bin on PATH the history must not name the version.
  _t_layout_cli $T/hb/share/expipe/expipe.plugin.zsh
  t_eq "$REPLY" "cli: $T/hb/bin/expipe" "status names no version"
  t_run 'printf abc |> String.upcase()'
  t_spy_calls; t_eq $REPLY 1 "the linked CLI ran"
  t_exec_lines
  t_eq "$reply[-1]" "printf abc | '$T/hb/bin/expipe' '|>' 'String.upcase()'" "generated line"
  # The upgrade removes the old version while this shell is open.
  T_PLUGIN=$plugin; _t_brew_version 0.1.0_1
  rm -rf $T/hb/Cellar/expipe/0.1.0
  t_type $'\e[A'; t_expect_buffer 'printf abc |> String.upcase()'
  t_run ''
  t_spy_calls; t_eq $REPLY 2 "the recalled line ran the new version"
  t_run 'r printf'
  t_spy_calls; t_eq $REPLY 3 "the replayed entry ran the new version"
  t_exit
}

test_X_install_homebrew_on_path() {
  t_tmp; t_install_spy
  _t_brew_version 0.1.0
  _t_layout_cli $T/hb/share/expipe/expipe.plugin.zsh -p "$T/hb/bin:$T/stub:/usr/bin:/bin"
  t_eq "$REPLY" "cli: $T/hb/bin/expipe" "status"
  t_run 'printf abc |> String.upcase()'
  t_exec_lines
  t_eq "$reply[-1]" "printf abc | expipe '|>' 'String.upcase()'" "generated line"
  t_exit
}

# Two prefixes: `expipe` on PATH decides, whichever plugin was sourced; without
# one on PATH every plugin uses the CLI of its own prefix.
test_X_install_two_prefixes() {
  t_tmp; t_install_spy
  local plugin=$T_PLUGIN n
  for n in one two; do
    T_PLUGIN=$plugin
    _t_plugin_at $n/share/expipe; _t_cli_at $n/bin
  done
  local dir=$T
  _t_layout_cli $dir/two/share/expipe/expipe.plugin.zsh -p "$T/one/bin:$T/stub:/usr/bin:/bin"
  t_eq "$REPLY" "cli: $dir/one/bin/expipe" "PATH decides"
  t_exit
  _t_layout_cli $dir/two/share/expipe/expipe.plugin.zsh
  t_eq "$REPLY" "cli: $dir/two/bin/expipe" "own prefix without PATH"
  # The CLI goes away while the plugin is loaded, then comes back.
  mv $dir/two/bin $dir/two/gone
  t_refused 'printf abc |> String.upcase()' "CLI not found or not executable: $dir/two/bin/expipe"
  t_type $'\C-U'
  mv $dir/two/gone $dir/two/bin
  t_run 'printf abc |> String.upcase()'
  t_spy_calls; t_eq $REPLY 1 "found again"
  t_exit
}

# The same with other names and places of the real files.
_t_farm() {  # REAL LINKED: directories below $T with the files and the links
  _t_plugin_at $1/share/expipe; _t_cli_at $1/bin
  mkdir -p $T/$2/{bin,share}
  ln -s $T/$1/share/expipe $T/$2/share/expipe
  ln -s $T/$1/bin/expipe $T/$2/bin/expipe
}

test_X_install_homebrew_cellar_on_another_volume() {
  t_tmp; t_install_spy
  mkdir -p $T/vol/Cellar $T/hb
  ln -s $T/vol/Cellar $T/hb/Cellar
  _t_brew_version 0.1.0
  _t_layout_cli $T/hb/share/expipe/expipe.plugin.zsh
  t_eq "$REPLY" "cli: $T/hb/bin/expipe" "status"
  t_run 'printf abc |> String.upcase()'
  t_spy_calls; t_eq $REPLY 1 "the CLI ran"
  t_exit
}

# A prefix that only looks like one of Homebrew.
test_X_install_directory_named_cellar() {
  t_tmp; t_install_spy
  _t_plugin_at src/Cellar/expipe/stage/usr/share/expipe; _t_cli_at src/Cellar/expipe/stage/usr/bin
  _t_layout_cli $T/src/Cellar/expipe/stage/usr/share/expipe/expipe.plugin.zsh
  t_eq "$REPLY" "cli: $T/src/Cellar/expipe/stage/usr/bin/expipe" "status"
  t_exit
}

# GNU stow links from the prefix into a package directory; so do Nix profiles.
test_X_install_stow_layout() {
  t_tmp; t_install_spy
  _t_farm stow/expipe-0.1.0 local
  _t_layout_cli $T/local/share/expipe/expipe.plugin.zsh
  t_eq "$REPLY" "cli: $T/local/bin/expipe" "status"
  t_exit
  # The real CLI counts if the prefix has a link to the plugin only.
  rm $T/local/bin/expipe
  T_PLUGIN=$T/local/share/expipe/expipe.plugin.zsh
  _t_layout_cli $T_PLUGIN
  t_eq "$REPLY" "cli: $T/stow/expipe-0.1.0/bin/expipe" "fallback to the resolved path"
  t_exit
}

# Whoever sources the versioned path gets a CLI with the version in its path.
test_X_install_homebrew_versioned_source() {
  t_tmp; t_install_spy
  _t_brew_version 0.1.0
  _t_layout_cli $T/hb/Cellar/expipe/0.1.0/share/expipe/expipe.plugin.zsh
  t_eq "$REPLY" "cli: $T/hb/Cellar/expipe/0.1.0/bin/expipe" "status"
  t_exit
}
