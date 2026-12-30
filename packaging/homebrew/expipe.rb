# Homebrew formula of expipe, built from source.
#
# This file is a TEMPLATE. The values between @ signs depend on the release.
# fill-formula.sh writes the usable formula for one, and
# local-formula.sh does so for a commit of this repository. make-tap.sh calls
# them and writes the whole tap, see README.md.
class Expipe < Formula
  # BEGIN TEMPLATE ONLY
  raise "packaging/homebrew/expipe.rb is a template without a release; " \
        "see packaging/homebrew/README.md"
  # END TEMPLATE ONLY
  desc "Pipe the output of shell commands into Elixir expressions"
  homepage "https://github.com/patsch1/expipe"
  url "@URL@"
  version "@VERSION@"
  sha256 "@SHA256@"
  license "MIT"
  revision "@REVISION@"
  head "https://github.com/patsch1/expipe.git", branch: "main"

  depends_on "elixir"
  depends_on "erlang"

  # The CLI works without Zsh. Whoever uses the plugin has a Zsh already, and a
  # second one from Homebrew would only get in its way.
  uses_from_macos "zsh" => :test

  deny_network_access!

  def install
    # Mix locks its build directory through a local TCP port, which the build
    # sandbox may deny. Nothing else uses this directory.
    ENV["MIX_OS_CONCURRENCY_LOCK"] = "0"

    system "make", "build"
    # Without a working C compiler the build falls back to a script that starts
    # a VM for every call. Never ship that by accident.
    raise "the native client was not built" if File.symlink?("bin/expipe")

    # The compiled code belongs to these two; a version manager may put others
    # first on PATH.
    elixir_path = %w[elixir erlang].map { |name| formula_opt_bin(name) }.join(":")
    system "make", "install", "PREFIX=#{prefix}", "ELIXIR_PATH=#{elixir_path}"
  end

  def caveats
    <<~EOS
      To enable the Zsh integration, add this line to your ~/.zshrc:
        source "#{HOMEBREW_PREFIX}/share/expipe/expipe.plugin.zsh"

      Then open a new shell, type a command, press § and continue in Elixir.
      Without a § key type |> by hand, with a space on both sides, or choose another
      key, for example Ctrl+X p, by a line above the one with source:
        EXPIPE_KEY='^Xp'

      Open new shells after an upgrade of expipe, too: open ones keep the old plugin.
    EOS
  end

  test do
    # One-shot: no resident VM is left behind.
    expression = 'lines() |> Enum.uniq() |> Enum.join(",")'
    assert_equal "web,db\n", pipe_output("#{bin}/expipe --one-shot '#{expression}'", "web\ndb\nweb\n", 0)

    # The version of a HEAD build is a commit, which the CLI does not know.
    assert_equal "expipe #{version}\n", shell_output("#{bin}/expipe --version") unless head?

    # The plugin does nothing in a shell that is not interactive.
    plugin = "#{HOMEBREW_PREFIX}/share/expipe/expipe.plugin.zsh"
    assert_empty shell_output("zsh -f -c 'source #{plugin}' 2>&1")

    # In an interactive one it finds its CLI, by a path that the next upgrade
    # does not remove. This starts no VM.
    status = shell_output("zsh -f -i -c 'source #{plugin}; expipe-zsh status' </dev/null")
    assert_match %r{^cli: /.*/bin/expipe$}, status
    refute_match %r{^cli: .*/Cellar/}, status
  end
end
