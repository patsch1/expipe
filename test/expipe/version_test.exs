defmodule Expipe.VersionTest do
  # The version is defined once, as @version in mix.exs. The CLI and the runtime
  # take it from there when they are compiled; documents repeat it by hand.
  use ExUnit.Case, async: true

  @root Path.expand("../..", __DIR__)
  @version Mix.Project.config()[:version]

  defp read(path), do: File.read!(Path.join(@root, path))

  defp clones(path), do: List.flatten(Regex.scan(~r{git clone --branch \S+ https://}, read(path)))

  test "mix.exs, the application file and the CLI have the same version" do
    assert {:ok, _} = Version.parse(@version)
    # packaging/homebrew/local-formula.sh and docs/RELEASING.md read this line.
    assert read("mix.exs") =~ ~r/^  @version "#{Regex.escape(@version)}"$/m
    assert Expipe.CLI.version() == @version

    app = Path.join(Path.dirname(:code.which(Expipe.CLI)), "expipe.app")
    assert {:ok, [{:application, :expipe, properties}]} = :file.consult(app)
    assert properties[:vsn] == String.to_charlist(@version)
  end

  # Between releases the version ends in `dev` and the documents name the last
  # release.
  test "the documents of a release name its version" do
    unless @version =~ ~r/[-.]dev$/ do
      for {path, text} <- [
            # Without a date: the date of a release is the date of its tag.
            {"CHANGELOG.md", "\n## [#{@version}]\n"},
            {"README.md", @version},
            {"docs/releases/#{@version}.md", "expipe #{@version}"}
          ] do
        assert String.contains?(read(path), text), "#{path} does not contain #{inspect(text)}"
      end

      # The tag to install, in the commands, the text and the links.
      for path <- ["README.md", "docs/INSTALL.md", "docs/releases/#{@version}.md"] do
        tags = Regex.scan(~r{(?:--branch |/blob/|`)v(\d+\.\d+\.\d[\w.-]*)}, read(path))
        assert "git clone --branch v#{@version} https://" in clones(path), "#{path}: git clone"
        assert Enum.uniq(for [_, version] <- tags, do: version) == [@version], path
      end
    end
  end
end
